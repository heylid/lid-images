#!/usr/bin/env bash
# Tests of the shims, run on the host (needs bash, curl's stand-in is a fake, jq). Usage: test.sh
# Each test copies the shims to a temporary directory, points them at a fake "real" CLI/plugin
# and a fake `curl` (first in PATH) that records the request and answers from files.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fails=0

fail() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }
check() { # <name> <got> <want>
  [ "$2" = "$3" ] || fail "$1: got '$2', want '$3'"
}

# Layout: $work/lib/shim-common.sh, $work/bin/{aws,gke-gcloud-auth-plugin,curl},
# $work/real-aws, $work/real-plugin, $work/home.
mkdir -p "$work/lib" "$work/bin" "$work/home/.aws"
cp "$here/shim-common.sh" "$work/lib/shim-common.sh"
for s in aws gke-gcloud-auth-plugin; do
  sed -e "s|^REAL_AWS=.*|REAL_AWS=$work/real-aws|" \
    -e "s|^REAL_PLUGIN=.*|REAL_PLUGIN=$work/real-plugin|" \
    -e "s|^LID_PATH=.*|LID_PATH=$work/bin:/usr/bin:/bin|" \
    -e "s|^LID_SHIM_COMMON=.*|LID_SHIM_COMMON=$work/lib/shim-common.sh|" "$here/$s" >"$work/bin/$s"
  chmod +x "$work/bin/$s"
done

# The fake real binaries: record argv (one per line), stdin and the environment's marker, echo
# stdin to stdout, print on stderr, exit with $FAKE_EXIT.
for r in real-aws real-plugin; do
  cat >"$work/$r" <<'FAKE'
#!/usr/bin/env bash
{ printf 'argc=%s\n' "$#"; for a in "$@"; do printf 'arg=%s\n' "$a"; done; } >"$FAKE_ARGS_OUT"
cat >"$FAKE_STDIN_OUT"
printf 'real-says-out\n'
printf 'real-says-err\n' >&2
exit "${FAKE_EXIT:-0}"
FAKE
  chmod +x "$work/$r"
done

# The fake curl: records its arguments and stdin, writes $FAKE_CURL_BODY to the -o file, prints
# $FAKE_CURL_STATUS (the -w output), exits $FAKE_CURL_EXIT.
cat >"$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
out=""
printf '%s\n' "$@" >"$FAKE_CURL_ARGS"
[ "$1" = "-q" ] || { echo "curl: first argument is not -q" >&2; exit 99; }
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift ;; esac
  shift
done
cat >"$FAKE_CURL_STDIN"
[ -z "$out" ] || printf '%s' "${FAKE_CURL_BODY:-}" >"$out"
printf '%s' "${FAKE_CURL_STATUS:-200}"
exit "${FAKE_CURL_EXIT:-0}"
FAKE
chmod +x "$work/bin/curl"

export HOME="$work/home"
export PATH="$work/bin:$PATH"
export FAKE_ARGS_OUT="$work/args.out" FAKE_STDIN_OUT="$work/stdin.out"
export FAKE_CURL_ARGS="$work/curl.args" FAKE_CURL_STDIN="$work/curl.stdin"
unset AWS_ACCESS_KEY_ID CLOUDSDK_CORE_ACCOUNT CLOUDSDK_CONFIG AWS_PROFILE AWS_REGION AWS_DEFAULT_REGION GOOGLE_APPLICATION_CREDENTIALS KUBERNETES_EXEC_INFO

cat >"$HOME/.aws/credentials" <<'INI'
[default]
aws_access_key_id = LIDADEFAULTHANDLE
aws_secret_access_key = placeholder

[work]
aws_access_key_id=LIDAWORKHANDLE
INI
cat >"$HOME/.aws/config" <<'INI'
[default]
region = eu-west-1
[profile work]
region = us-west-2
INI

run() { # runs a command, captures stdout, stderr and the exit code
  set +e
  "$@" >"$work/stdout" 2>"$work/stderr" <"${STDIN_FILE:-/dev/null}"
  code=$?
  set -e
}

# --- pass-through of the aws shim ------------------------------------------------------------
printf 'line one\nline two\n' >"$work/stdin.in"
for argv in \
  "s3 ls s3://bucket --recursive" \
  "--version" \
  "eks list-clusters" \
  "eks describe-cluster --name c" \
  "--region us-east-1 eks update-kubeconfig --name c" \
  "sts get-caller-identity --output json" \
  "eks" \
  "--profile"; do
  # shellcheck disable=SC2086
  FAKE_EXIT=7 STDIN_FILE="$work/stdin.in" run aws $argv
  check "passthrough[$argv] exit" "$code" 7
  check "passthrough[$argv] stdout" "$(cat "$work/stdout")" "real-says-out"
  check "passthrough[$argv] stderr" "$(cat "$work/stderr")" "real-says-err"
  check "passthrough[$argv] stdin" "$(cat "$work/stdin.out")" "$(cat "$work/stdin.in")"
  want="argc=$(set -- $argv; echo $#)"$'\n'"$(for a in $argv; do echo "arg=$a"; done)"
  check "passthrough[$argv] args" "$(cat "$work/args.out")" "$want"
  [ ! -e "$work/curl.args" ] || fail "passthrough[$argv] called curl"
done
# Arguments with spaces and empty strings survive.
FAKE_EXIT=0 run aws s3 cp "a file" "" "--x=y z"
check "args with spaces" "$(cat "$work/args.out")" $'argc=5\narg=s3\narg=cp\narg=a file\narg=\narg=--x=y z'
# A failure of the real CLI keeps its exit code (255 is what the CLI uses for errors).
FAKE_EXIT=255 run aws s3 ls
check "exit 255" "$code" 255

# help and a hand-typed (non-Lid) key run the real CLI.
for argv in "help" "eks get-token --help" "eks help" "eks get-token --cluster-name c --region r1 help"; do
  # shellcheck disable=SC2086
  FAKE_EXIT=0 run aws $argv
  check "help[$argv]" "$(head -n1 "$work/args.out")" "argc=$(set -- $argv; echo $#)"
  [ ! -e "$work/curl.args" ] || fail "help[$argv] called curl"
done
mkdir -p "$work/home2/.aws"
printf '[default]\naws_access_key_id = AKIAREALLOOKING\n' >"$work/home2/.aws/credentials"
HOME="$work/home2" run aws eks get-token --cluster-name c --region us-east-1 --output json
check "non-Lid key runs the real CLI" "$(cat "$work/args.out")" $'argc=8\narg=eks\narg=get-token\narg=--cluster-name\narg=c\narg=--region\narg=us-east-1\narg=--output\narg=json'
check "non-Lid key stdout" "$(cat "$work/stdout")" "real-says-out"
[ ! -e "$work/curl.args" ] || fail "non-Lid key called curl"

# --- eks get-token ---------------------------------------------------------------------------
ANSWER='{"values":{"token":"k8s-aws-v1.aHR0cHM6Ly9zdHM","extra":"ignored"},"expires_at":1800000840}'
export FAKE_CURL_BODY="$ANSWER" FAKE_CURL_STATUS=200

run aws eks get-token --cluster-name my-cluster --region us-east-1
check "get-token exit" "$code" 0
check "get-token stdout" "$(cat "$work/stdout")" \
  "$(jq -cn '{kind:"ExecCredential",apiVersion:"client.authentication.k8s.io/v1beta1",spec:{},status:{expirationTimestamp:"2027-01-15T08:14:00Z",token:"k8s-aws-v1.aHR0cHM6Ly9zdHM"}}')"
check "get-token request" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDADEFAULTHANDLE","name":"eks-token","input":{"cluster":"my-cluster","region":"us-east-1"}}'
grep -qx 'https://credentials.lid.internal/v1/operation' "$work/curl.args" || fail "get-token url"
grep -qx 'POST' "$work/curl.args" || fail "get-token method"
check "curl first argument" "$(head -n1 "$work/curl.args")" "-q"
grep -qx -- '--proto' "$work/curl.args" || fail "curl --proto"
grep -qx -- '--max-filesize' "$work/curl.args" || fail "curl --max-filesize"

# Global options before eks, = forms, --cluster-id, profile and region fallbacks.
rm -f "$work/args.out"
run aws --region=us-east-2 --profile work eks get-token --cluster-id=c2 --output json
check "global options exit" "$code" 0
check "global options request" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDAWORKHANDLE","name":"eks-token","input":{"cluster":"c2","region":"us-east-2"}}'
[ ! -e "$work/args.out" ] || fail "real CLI ran for eks get-token"

AWS_PROFILE=work run aws eks get-token --cluster-name c3
check "AWS_PROFILE and config region" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDAWORKHANDLE","name":"eks-token","input":{"cluster":"c3","region":"us-west-2"}}'
run aws eks get-token --cluster-name c4
check "default profile, config region" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDADEFAULTHANDLE","name":"eks-token","input":{"cluster":"c4","region":"eu-west-1"}}'
AWS_REGION=ap-south-1 run aws eks get-token --cluster-name c5
check "AWS_REGION" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDADEFAULTHANDLE","name":"eks-token","input":{"cluster":"c5","region":"ap-south-1"}}'

# apiVersion from KUBERNETES_EXEC_INFO.
KUBERNETES_EXEC_INFO='{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential"}' \
  run aws eks get-token --cluster-name c --region r1
check "exec info v1" "$(jq -r .apiVersion "$work/stdout")" "client.authentication.k8s.io/v1"
KUBERNETES_EXEC_INFO='{"apiVersion":"evil\"; rm -rf /"}' run aws eks get-token --cluster-name c --region r1
check "exec info unknown apiVersion" "$(jq -r .apiVersion "$work/stdout")" "client.authentication.k8s.io/v1beta1"
KUBERNETES_EXEC_INFO='not json' run aws eks get-token --cluster-name c --region r1
check "exec info garbage" "$(jq -r .apiVersion "$work/stdout")" "client.authentication.k8s.io/v1beta1"

# Refusals and errors: exit non-zero, print nothing on stdout, never run the real CLI.
rm -f "$work/args.out" "$work/curl.args"
for argv in \
  "eks get-token --cluster-name c --region r1 --role-arn arn:aws:iam::1:role/x" \
  "eks get-token --cluster-name c --region r1 --role x" \
  "eks get-token --cluster-name c --region r1 --endpoint-url http://x" \
  "eks get-token --region r1" \
  "eks get-token --cluster-name bad/name --region r1" \
  "eks get-token --cluster-name c --region R1!" \
  "eks get-token --cluster-name c --region r1 --surprise" \
  "eks get-token --cluster-name c --region r1 extra"; do
  # shellcheck disable=SC2086
  run aws $argv
  [ "$code" != 0 ] || fail "refusal[$argv] exited 0"
  check "refusal[$argv] stdout" "$(cat "$work/stdout")" ""
done
run aws eks get-token --cluster-name c --region r1 --role-arn arn:aws:iam::1:role/x
grep -q -- '--role-arn is not supported' "$work/stderr" || fail "role-arn message"
[ ! -e "$work/args.out" ] || fail "real CLI ran on a refusal"
[ ! -e "$work/curl.args" ] || fail "curl ran on a refusal"

# Not Lid's credential: the user's own keys (environment, a profile, none at all) run the real
# CLI with the original arguments, before any parsing or refusal, and never call the service.
real_ok() { # <name> <expected argv words...>: the real CLI ran with exactly these arguments
  local name="$1"
  shift
  check "$name exit" "$code" 0
  check "$name stdout" "$(cat "$work/stdout")" "real-says-out"
  check "$name args" "$(cat "$work/args.out")" "argc=$#"$'\n'"$(for a in "$@"; do echo "arg=$a"; done)"
  [ ! -e "$work/curl.args" ] || fail "$name called curl"
  rm -f "$work/args.out"
}
rm -f "$work/curl.args" "$work/args.out"
AWS_PROFILE=nosuch run aws eks get-token --cluster-name c --region r1
real_ok "missing profile" eks get-token --cluster-name c --region r1
AWS_ACCESS_KEY_ID=AKIAREALKEY run aws eks get-token --cluster-name c --region r1
real_ok "keys in the environment" eks get-token --cluster-name c --region r1
HOME="$work/nohome" run aws eks get-token --cluster-name c --region r1
real_ok "no credentials file" eks get-token --cluster-name c --region r1
HOME="$work/home2" run aws eks get-token --cluster-name c --region r1 --role-arn arn:aws:iam::1:role/x
real_ok "real key with --role-arn" eks get-token --cluster-name c --region r1 --role-arn arn:aws:iam::1:role/x
HOME="$work/home2" run aws eks get-token --cluster-name c
real_ok "real key with no region" eks get-token --cluster-name c
HOME="$work/home2" run aws eks get-token --cluster-name c --region r1 --surprise
real_ok "real key with an unknown flag" eks get-token --cluster-name c --region r1 --surprise
HOME="$work/home2" run aws eks get-token --cluster-name 'bad/name' --region r1 --endpoint-url http://x
real_ok "real key with a bad name and --endpoint-url" eks get-token --cluster-name bad/name --region r1 --endpoint-url http://x
# --profile on the command line wins over keys in the environment, as in the CLI.
AWS_ACCESS_KEY_ID=AKIAREALKEY run aws eks get-token --cluster-name c --region r1 --profile work
check "--profile skips the environment key" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDAWORKHANDLE","name":"eks-token","input":{"cluster":"c","region":"r1"}}'
rm -f "$work/curl.args"
AWS_ACCESS_KEY_ID=LIDAENVHANDLE run aws --profile=nosuch eks get-token --cluster-name c --region r1
real_ok "--profile of a profile without keys, even with a Lid key in the environment" --profile=nosuch eks get-token --cluster-name c --region r1
# AWS_SHARED_CREDENTIALS_FILE and AWS_CONFIG_FILE are honored.
printf '[default]\naws_access_key_id = LIDACUSTOMFILE\n' >"$work/custom-credentials"
printf '[default]\nregion = sa-east-1\n' >"$work/custom-config"
HOME="$work/nohome" AWS_SHARED_CREDENTIALS_FILE="$work/custom-credentials" AWS_CONFIG_FILE="$work/custom-config" \
  run aws eks get-token --cluster-name c
check "custom credentials and config files" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDACUSTOMFILE","name":"eks-token","input":{"cluster":"c","region":"sa-east-1"}}'
rm -f "$work/curl.args"
AWS_SHARED_CREDENTIALS_FILE="$work/home2/.aws/credentials" run aws eks get-token --cluster-name c --region r1
real_ok "custom credentials file with a real key (the default file has Lid's)" eks get-token --cluster-name c --region r1
# A placeholder in the environment is Lid's.
AWS_ACCESS_KEY_ID=LIDAENVHANDLE run aws eks get-token --cluster-name c --region r1
check "placeholder in the environment" "$(cat "$work/curl.stdin")" \
  '{"handle":"LIDAENVHANDLE","name":"eks-token","input":{"cluster":"c","region":"r1"}}'
rm -f "$work/curl.args"

# The service's failures: HTTP error, unreachable, malformed answers. Nothing on stdout, and
# an error body is shown only as a short, filtered error code.
FAKE_CURL_STATUS=403 FAKE_CURL_BODY='{"error":"lid_refused","reason":"secret-looking: AKIA123/xyz"}' \
  run aws eks get-token --cluster-name c --region r1
[ "$code" != 0 ] || fail "403 exited 0"
check "403 stdout" "$(cat "$work/stdout")" ""
grep -q 'HTTP 403' "$work/stderr" || fail "403 message"
grep -q '/' "$work/stderr" && fail "unfiltered characters in the error message"
FAKE_CURL_STATUS=502 FAKE_CURL_BODY='{"error":{"type":"lid_refused","code":"credentials_in_response/x"}}' \
  run aws eks get-token --cluster-name c --region r1
grep -q 'HTTP 502: credentials_in_response' "$work/stderr" || fail "nested error code"
FAKE_CURL_STATUS=502 FAKE_CURL_BODY='{"error":{"type":"only_type"}}' run aws eks get-token --cluster-name c --region r1
grep -q 'HTTP 502: only_type' "$work/stderr" || fail "nested error type"
FAKE_CURL_EXIT=7 run aws eks get-token --cluster-name c --region r1
[ "$code" != 0 ] || fail "unreachable exited 0"
check "unreachable stdout" "$(cat "$work/stdout")" ""
for body in 'not json' '{}' '{"values":{"token":"ya29.nope"},"expires_at":1}' \
  '{"values":{"token":"k8s-aws-v1."},"expires_at":1}' '{"values":{"token":"k8s-aws-v1.x"}}' \
  '{"values":{"token":"k8s-aws-v1.x"},"expires_at":"soon"}'; do
  FAKE_CURL_BODY="$body" run aws eks get-token --cluster-name c --region r1
  [ "$code" != 0 ] || fail "malformed answer [$body] exited 0"
  check "malformed answer [$body] stdout" "$(cat "$work/stdout")" ""
done

# --- gke-gcloud-auth-plugin ------------------------------------------------------------------
cat >"$work/key.json" <<'JSON'
{"type":"service_account","private_key_id":"LIDGOOGLEHANDLE","private_key":"placeholder","client_email":"lid@proj.iam.gserviceaccount.com"}
JSON
mkdir -p "$HOME/.config/lid"
cp "$work/key.json" "$HOME/.config/lid/gcp-key.json"
ln -s "$HOME/.config/lid/gcp-key.json" "$work/key-link.json"
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.config/lid/gcp-key.json"
rm -f "$work/curl.args"

# The real plugin runs, untouched, for a .gke.goog cluster and when the cluster is not known.
for info in \
  '{"apiVersion":"client.authentication.k8s.io/v1","spec":{"cluster":{"server":"https://abc123.us-central1.gke.goog"}}}' \
  '{"apiVersion":"client.authentication.k8s.io/v1","spec":{"cluster":{"server":"https://ABC.us-central1.GKE.GOOG:443/x"}}}' \
  '{"apiVersion":"client.authentication.k8s.io/v1","spec":{}}' \
  'not json'; do
  KUBERNETES_EXEC_INFO="$info" FAKE_EXIT=3 STDIN_FILE="$work/stdin.in" run gke-gcloud-auth-plugin --use_application_default_credentials
  check "plugin passthrough[$info] exit" "$code" 3
  check "plugin passthrough[$info] stdout" "$(cat "$work/stdout")" "real-says-out"
  check "plugin passthrough[$info] args" "$(cat "$work/args.out")" $'argc=1\narg=--use_application_default_credentials'
  check "plugin passthrough[$info] stdin" "$(cat "$work/stdin.out")" "$(cat "$work/stdin.in")"
  [ ! -e "$work/curl.args" ] || fail "plugin passthrough[$info] called curl"
done
FAKE_EXIT=0 run gke-gcloud-auth-plugin
check "plugin passthrough, no exec info" "$(cat "$work/args.out")" "argc=0"

# An IP endpoint: the shim asks for an access token and prints the ExecCredential.
rm -f "$work/args.out"
export FAKE_CURL_BODY='{"values":{"token":"ya29.minted"},"expires_at":1800003599}'
KUBERNETES_EXEC_INFO='{"apiVersion":"client.authentication.k8s.io/v1","spec":{"cluster":{"server":"https://34.1.2.3"}}}' \
  run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin token exit" "$code" 0
check "plugin token stdout" "$(cat "$work/stdout")" \
  "$(jq -cn '{kind:"ExecCredential",apiVersion:"client.authentication.k8s.io/v1",spec:{},status:{expirationTimestamp:"2027-01-15T08:59:59Z",token:"ya29.minted"}}')"
check "plugin token request" "$(cat "$work/curl.stdin")" '{"handle":"LIDGOOGLEHANDLE","name":"access-token","input":{}}'
[ ! -e "$work/args.out" ] || fail "real plugin ran for an IP endpoint"
KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://x.us.gke.goog?a=b"}}}' FAKE_EXIT=0 run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin host with query" "$(head -n1 "$work/args.out")" "argc=1"
KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://34.1.2.3#.gke.goog"}}}' run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin fragment trick goes to the service" "$(jq -r .status.token "$work/stdout")" "ya29.minted"
# A look-alike host is not a .gke.goog host.
KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://x.gke.goog.evil.example"}}}' run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin lookalike goes to the service" "$(jq -r .status.token "$work/stdout")" "ya29.minted"
KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://[2001:db8::1]:443"}}}' run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin ipv6 host" "$(jq -r .status.token "$work/stdout")" "ya29.minted"

# The symlink to Lid's key file is Lid's too.
KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://34.1.2.3"}}}' GOOGLE_APPLICATION_CREDENTIALS="$work/key-link.json" run gke-gcloud-auth-plugin --use_application_default_credentials
check "plugin via a symlink to Lid's key" "$(jq -r .status.token "$work/stdout")" "ya29.minted"

# Not Lid's credential: the real plugin runs, untouched, and the service is not called.
export KUBERNETES_EXEC_INFO='{"spec":{"cluster":{"server":"https://34.1.2.3"}}}'
rm -f "$work/curl.args" "$work/args.out"
real_plugin_ok() {
  check "$1 exit" "$code" 0
  check "$1 stdout" "$(cat "$work/stdout")" "real-says-out"
  local name="$1"
  shift
  local want="argc=$#" a
  for a in "$@"; do want+=$'\n'"arg=$a"; done
  check "$name args" "$(cat "$work/args.out")" "$want"
  [ ! -e "$work/curl.args" ] || fail "$1 called curl"
  rm -f "$work/args.out"
}
printf '{"type":"service_account","private_key_id":"USERSOWNKEYID0123","client_email":"me@own.iam.gserviceaccount.com"}\n' >"$work/user-key.json"
GOOGLE_APPLICATION_CREDENTIALS="$work/user-key.json" run gke-gcloud-auth-plugin
real_plugin_ok "the user's own key file"
GOOGLE_APPLICATION_CREDENTIALS="$work/missing.json" run gke-gcloud-auth-plugin
real_plugin_ok "a missing key file"
HOME="$work/nohome" run gke-gcloud-auth-plugin
real_plugin_ok "no Lid key file"

# ADC mode (the plugin's --use_application_default_credentials) decides by
# GOOGLE_APPLICATION_CREDENTIALS only; the default mode only by gcloud's active account.
GOOGLE_APPLICATION_CREDENTIALS="$work/user-key.json" run gke-gcloud-auth-plugin --use_application_default_credentials=true
real_plugin_ok "ADC mode, the user's key" --use_application_default_credentials=true
unset GOOGLE_APPLICATION_CREDENTIALS
run gke-gcloud-auth-plugin --use_application_default_credentials
real_plugin_ok "ADC mode, GOOGLE_APPLICATION_CREDENTIALS unset" --use_application_default_credentials
CLOUDSDK_CORE_ACCOUNT=lid@proj.iam.gserviceaccount.com run gke-gcloud-auth-plugin --use_application_default_credentials
real_plugin_ok "ADC mode ignores the active account" --use_application_default_credentials
GOOGLE_APPLICATION_CREDENTIALS="$HOME/.config/lid/gcp-key.json" run gke-gcloud-auth-plugin --use_application_default_credentials=false
real_plugin_ok "default mode ignores GOOGLE_APPLICATION_CREDENTIALS of Lid's key without the account" --use_application_default_credentials=false
GOOGLE_APPLICATION_CREDENTIALS="$work/user-key.json" CLOUDSDK_CORE_ACCOUNT=lid@proj.iam.gserviceaccount.com run gke-gcloud-auth-plugin
check "default mode decides by the account" "$(jq -r .status.token "$work/stdout")" "ya29.minted"
rm -f "$work/curl.args"
unset GOOGLE_APPLICATION_CREDENTIALS

# No GOOGLE_APPLICATION_CREDENTIALS: Lid's only if its key file exists and the active account
# is its client_email.
unset GOOGLE_APPLICATION_CREDENTIALS
run gke-gcloud-auth-plugin
real_plugin_ok "no account configured"
mkdir -p "$HOME/.config/gcloud/configurations"
printf '[core]\naccount = me@own.iam.gserviceaccount.com\n' >"$HOME/.config/gcloud/configurations/config_default"
run gke-gcloud-auth-plugin
real_plugin_ok "another active account"
printf '[core]\naccount = lid@proj.iam.gserviceaccount.com\nproject = p\n' >"$HOME/.config/gcloud/configurations/config_default"
run gke-gcloud-auth-plugin
check "active account is Lid's" "$(jq -r .status.token "$work/stdout")" "ya29.minted"
check "active account request" "$(cat "$work/curl.stdin")" '{"handle":"LIDGOOGLEHANDLE","name":"access-token","input":{}}'
rm -f "$work/curl.args"
printf '[core]\naccount = me@own.iam.gserviceaccount.com\n' >"$HOME/.config/gcloud/configurations/config_other"
printf 'other' >"$HOME/.config/gcloud/active_config"
run gke-gcloud-auth-plugin
real_plugin_ok "the active configuration is another one"
printf '[core]\naccount = lid@proj.iam.gserviceaccount.com\n' >"$HOME/.config/gcloud/configurations/config_other"
run gke-gcloud-auth-plugin
check "active configuration with Lid's account" "$(jq -r .status.token "$work/stdout")" "ya29.minted"
rm -f "$HOME/.config/gcloud/active_config" "$work/curl.args"
CLOUDSDK_CORE_ACCOUNT=me@own.iam.gserviceaccount.com run gke-gcloud-auth-plugin
real_plugin_ok "CLOUDSDK_CORE_ACCOUNT of another account"
CLOUDSDK_CORE_ACCOUNT=lid@proj.iam.gserviceaccount.com run gke-gcloud-auth-plugin
check "CLOUDSDK_CORE_ACCOUNT of Lid's account" "$(jq -r .status.token "$work/stdout")" "ya29.minted"

# Errors with Lid's credential: a key file without private_key_id, a failing service.
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.config/lid/gcp-key.json"
rm -f "$work/curl.args"
FAKE_CURL_STATUS=502 FAKE_CURL_BODY='{"error":"upstream"}' run gke-gcloud-auth-plugin
[ "$code" != 0 ] || fail "502 exited 0"
check "502 stdout" "$(cat "$work/stdout")" ""
FAKE_CURL_BODY='{"values":{"token":""},"expires_at":1}' run gke-gcloud-auth-plugin
[ "$code" != 0 ] || fail "empty token exited 0"
printf '{"client_email":"lid@proj.iam.gserviceaccount.com"}' >"$HOME/.config/lid/gcp-key.json"
run gke-gcloud-auth-plugin
[ "$code" != 0 ] || fail "no private_key_id exited 0"
check "no private_key_id stdout" "$(cat "$work/stdout")" ""

if [ "$fails" -ne 0 ]; then
  echo "$fails shim test(s) failed" >&2
  exit 1
fi
echo "shim tests passed"
