# Shared by the `aws` and `gke-gcloud-auth-plugin` shims (sourced, not run).
#
# The shims never see a real credential: the sandbox holds only placeholders. A token that has
# to be minted is asked of the egress proxy's reserved host, which answers it on behalf of the
# sandbox (identified by the proxy). What the shims print is built here, by jq, from the
# `token` and `expires_at` of the answer and nothing else.

LID_OPERATION_URL="https://credentials.lid.internal/v1/operation"

lid_die() {
  echo "lid: $*" >&2
  exit 1
}

# The ExecCredential apiVersion: the one the client asked for in KUBERNETES_EXEC_INFO, if it is
# a known one (the value is printed, so it is checked, not trusted), else v1beta1.
lid_exec_api_version() {
  local v=""
  if [ -n "${KUBERNETES_EXEC_INFO:-}" ]; then
    v="$(printf '%s' "$KUBERNETES_EXEC_INFO" | jq -r '.apiVersion // empty | strings' 2>/dev/null || true)"
  fi
  case "$v" in
    client.authentication.k8s.io/v1 | client.authentication.k8s.io/v1beta1) printf '%s' "$v" ;;
    *) printf '%s' "client.authentication.k8s.io/v1beta1" ;;
  esac
}

# lid_operation <handle> <name> <input-json>
# Calls the reserved host and prints the answer's JSON on stdout, or dies. Nothing from the
# answer is printed on failure except the status and a short error code.
lid_operation() {
  local handle="$1" name="$2" input="$3" request body status errmsg
  request="$(jq -cn --arg handle "$handle" --arg name "$name" --argjson input "$input" \
    '{handle: $handle, name: $name, input: $input}')" || lid_die "could not build the request"
  body="$(mktemp)" || lid_die "could not create a temporary file"
  # shellcheck disable=SC2064
  trap "rm -f '$body'" EXIT
  status="$(printf '%s' "$request" | curl -q -sS --proto '=https' --max-filesize 65536 --max-time 30 -o "$body" -w '%{http_code}' \
    -X POST -H 'content-type: application/json' --data-binary @- "$LID_OPERATION_URL")" ||
    lid_die "could not reach the credentials service"
  if [ "$status" != "200" ]; then
    errmsg="$(jq -r '(.reason // (.error | if type == "object" then (.code // .type) else . end) // empty) | strings | .[0:100]' "$body" 2>/dev/null | tr -cd 'A-Za-z0-9_ .:-' || true)"
    lid_die "the credentials service answered HTTP ${status}${errmsg:+: $errmsg}"
  fi
  cat "$body"
}

# lid_exec_credential <answer-json> <token-prefix>
# Prints the ExecCredential for an answer {values: {token}, expires_at}, or dies when the
# answer is not of that shape (the token must be a string starting with the prefix).
lid_exec_credential() {
  printf '%s' "$1" | jq -ce --arg api "$(lid_exec_api_version)" --arg prefix "$2" '
    select((.values.token | type) == "string"
           and (.values.token | startswith($prefix))
           and (.values.token | length) > ($prefix | length)
           and (.expires_at | type) == "number")
    | {kind: "ExecCredential", apiVersion: $api, spec: {},
       status: {expirationTimestamp: (.expires_at | floor | todate), token: .values.token}}' 2>/dev/null ||
    lid_die "the credentials service answered something unexpected"
}

# The section of an ini file (`[name]` or, in config, `[profile name]`) and a key in it.
ini_get() { # <file> <section-regex-body> <key>
  [ -r "$1" ] || return 0
  awk -v want="$2" -v key="$3" '
    /^[ \t]*\[/ { s = $0; gsub(/^[ \t]*\[[ \t]*|[ \t]*\][ \t]*$/, "", s); insec = (s == want); next }
    insec {
      line = $0; sub(/[ \t]*[#;].*$/, "", line)
      i = index(line, "=")
      if (i > 0) {
        k = substr(line, 1, i - 1); v = substr(line, i + 1)
        gsub(/^[ \t]+|[ \t]+$/, "", k); gsub(/^[ \t]+|[ \t]+$/, "", v)
        if (k == key) { print v; exit }
      }
    }' "$1"
}

