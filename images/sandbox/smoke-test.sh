#!/usr/bin/env bash
# Smoke test for the sandbox image. Usage: smoke-test.sh <image>
set -euo pipefail
image="${1:?usage: smoke-test.sh <image>}"
bundle=/etc/ssl/certs/ca-certificates.crt

run() { docker run --rm --network none "$image" "$@"; }

run bash -euc '
  test "$(id -un)" = lid && test "$(id -u)" = 1000
  ! getent passwd ubuntu
  sudo -n true
  git --version
  gh --version
  rg --version
  fd --version
  jq --version
  python3 --version
  python3 -m pip --version
  python3 -m venv --help >/dev/null
  node --version
  npm --version
  npx --version
  gcc --version
  aws --version
  /usr/local/aws-cli/v2/current/bin/aws --version
  session-manager-plugin --version
  kubectl version --client
  uv --version
  uvx --version
  gcloud --version
  /usr/local/google-cloud-sdk/bin/gke-gcloud-auth-plugin --version
  # The gcloud MCP server: installed, versioned by its marker, and not on PATH.
  test "$(cat /opt/lid/gcloud-mcp/.version)" = "$(node -p "require(\"/opt/lid/gcloud-mcp/lib/node_modules/@google-cloud/gcloud-mcp/package.json\").version")"
  /opt/lid/gcloud-mcp/bin/gcloud-mcp --help | grep -q "Run the gcloud mcp server"
  if command -v gcloud-mcp; then exit 1; fi
  test "$(pwd)" = /workspace
  touch /workspace/.probe && rm /workspace/.probe
'

# The shims, in the image. Pass-through: the real CLI runs for everything but `eks get-token`,
# with its exit code (252 is the CLI's for an unknown command) and its stdin and stdout.
run bash -euc '
  head -n1 /usr/local/bin/aws | grep -qx "#!/bin/bash"
  head -n1 /usr/local/bin/gke-gcloud-auth-plugin | grep -qx "#!/bin/bash"
  test ! -L /usr/local/bin/aws
  aws --version | grep -q "^aws-cli/"
  set +e
  aws nosuchcommand >/dev/null 2>&1
  code=$?
  set -e
  test "$code" = 252
  export AWS_EC2_METADATA_DISABLED=true
  # Without a Lid placeholder in ~/.aws/credentials, eks get-token is the real CLI (no creds: it fails).
  out="$(aws eks get-token --cluster-name c --region us-east-1 2>&1)" && exit 1
  echo "$out" | grep -qv "^lid:"
  # With one, the shim answers: the role is refused, and with no network the service is unreachable.
  mkdir -p ~/.aws
  printf "[default]\naws_access_key_id = LIDAEXAMPLE\naws_secret_access_key = x\n" > ~/.aws/credentials
  out="$(aws eks get-token --cluster-name c --region us-east-1 --role-arn arn:aws:iam::1:role/r 2>&1)" && exit 1
  echo "$out" | grep -q "not supported"
  out="$(aws eks get-token --cluster-name c --region us-east-1 2>/dev/null)" && exit 1
  test -z "$out"
  rm -rf ~/.aws
  # The plugin with no cluster known runs the real one.
  gke-gcloud-auth-plugin --version | grep -q "^Kubernetes"
'

# ~/.local/bin is on PATH in every kind of shell (image env, login, non-login interactive).
for sh in 'bash -c' 'bash -lc' 'bash -ic'; do
  got="$(run $sh 'echo "$PATH"' 2>/dev/null)"
  case ":$got:" in *:/home/lid/.local/bin:*) ;; *) echo "'$sh': ~/.local/bin not on PATH ($got)" >&2; exit 1 ;; esac
done
run bash -euc 'command -v jq curl sha256sum >/dev/null'

for var in SSL_CERT_FILE REQUESTS_CA_BUNDLE NODE_EXTRA_CA_CERTS CURL_CA_BUNDLE GIT_SSL_CAINFO PIP_CERT; do
  got="$(run printenv "$var")"
  [ "$got" = "$bundle" ] || { echo "$var is '$got', want $bundle" >&2; exit 1; }
done
# sudo keeps the variables too.
got="$(run sudo -n printenv SSL_CERT_FILE)"
[ "$got" = "$bundle" ] || { echo "SSL_CERT_FILE under sudo is '$got'" >&2; exit 1; }
run test -s "$bundle"
# The shims' output (the ExecCredential) is covered by shims/test.sh, which CI runs before the build.
echo "smoke test passed"
