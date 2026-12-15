# lid-images

The container images that [Lid](https://heylid.dev)'s sandboxes run. Lid is a remote coding
agent: it runs commands and edits code in isolated machines, and a user can open a shell in
them. See [heylid.dev](https://heylid.dev) for Lid and its documentation.

There is one image for now, `sandbox`.

## The `sandbox` image

`ghcr.io/heylid/lid-sandbox`, **linux/amd64 only**, built from
[`images/sandbox/Dockerfile`](./images/sandbox/Dockerfile).

- **OS:** Ubuntu 24.04.
- **User:** `lid` (uid 1000, home `/home/lid`) with passwordless `sudo`, so you can install
  system packages (run `sudo apt-get update` before the first install: the package lists are
  not kept in the image). The image runs as `lid`.
- **Working directory:** `/workspace`, owned by `lid`.
- **Tools:** `git`, `gh`, `curl`, `ca-certificates`, `openssh-client`, `build-essential`,
  `ripgrep`, `fd` (`fdfind` on Ubuntu, linked as `fd`), `jq`, `unzip`, `zip`, `less`, `procps`,
  `nano`, `sudo`, Ubuntu's Python 3 with `pip` and `venv`, and Node.js LTS with `npm` and
  `npx`. No other runtimes (Rust, Go, Java...): they are installed when needed.
- **Cloud tools** (for [AWS and Google Cloud in sandboxes](https://github.com/heylid/lid-system-docs/issues/117)):
  the AWS CLI v2 (`aws`, installed under `/usr/local/aws-cli`), `session-manager-plugin`,
  `kubectl`, `uv` and `uvx`, and the Google Cloud CLI (`gcloud` in `/usr/local/google-cloud-sdk`)
  with `gke-gcloud-auth-plugin` and no other component. Every download is pinned to a version
  and a SHA256 checksum.
- **The gcloud MCP server** (`@google-cloud/gcloud-mcp`, for the gcloud integration's MCP option),
  installed with `npm install --global --prefix /opt/lid/gcloud-mcp --ignore-scripts` at the
  version of the build argument `GCLOUD_MCP_VERSION` (about 26 MB). It is **not on `PATH`**: the
  binary is `/opt/lid/gcloud-mcp/bin/gcloud-mcp`, and `/opt/lid/gcloud-mcp/.version` holds the
  version, so a client that pins a version runs the binary only when the two agree and falls back
  to `npx` otherwise. Installed ahead of time because a cold `npx -y` through the egress proxy is
  slower than a session's handshake allows. npm pins the version but not a checksum (the tree
  below it is resolved at build time).
- **PATH:** includes `~/.local/bin` (`/home/lid/.local/bin`, appended: it never shadows a system tool) in the image's environment, login
  shells and non-login interactive shells, so tools installed there (such as
  `docker-credential-ecr-login`, which needs `jq`, `curl` and `sha256sum`, all present) are found.
- **Trust store:** every tool reads the system bundle, `/etc/ssl/certs/ca-certificates.crt`.
  `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, `NODE_EXTRA_CA_CERTS`, `CURL_CA_BUNDLE`,
  `GIT_SSL_CAINFO` and `PIP_CERT` point at it, and `sudo` keeps them.
- **Entrypoint:** none; the default command is `bash`.

### The cloud shims

A sandbox holds no real AWS or Google secret, only placeholders that Lid's egress proxy swaps
for the real thing on the way out. Two tools need a token minted rather than a request signed,
so two shims in `/usr/local/bin` (sources in [`images/sandbox/shims/`](./images/sandbox/shims))
stand in front of the real tools:

- **`aws`** answers `aws [global options] eks get-token --cluster-name <c> [--region <r>]`
  and runs the real CLI (`/usr/local/aws-cli/v2/current/bin/aws`) for everything else, including
  `eks get-token` with the user's own keys (a key id not starting `LIDA`, from the environment or
  the profile, or none; `--profile` wins over environment keys, and `AWS_SHARED_CREDENTIALS_FILE`
  and `AWS_CONFIG_FILE` are honored), with its
  arguments, stdin, stdout and exit code untouched. It sends the access key id of the profile
  (`AWS_PROFILE`, else `default`, in `~/.aws/credentials`: a placeholder) to the proxy's
  reserved host and prints a Kubernetes `ExecCredential` with the token it gets back
  (`apiVersion` from `KUBERNETES_EXEC_INFO`, else `v1beta1`). `--role-arn` and `--endpoint-url`
  are refused with a message. The region is `--region`, `AWS_REGION`, `AWS_DEFAULT_REGION`
  or the profile's in `~/.aws/config`.
- **`gke-gcloud-auth-plugin`** runs the real plugin (`/usr/local/google-cloud-sdk/bin`) when
  `KUBERNETES_EXEC_INFO` names a `.gke.goog` cluster endpoint (the proxy swaps the placeholder
  token), names no cluster, or the credential in use is not Lid's own key file
  (`~/.config/lid/gcp-key.json`). Like the real plugin, it decides by
  `GOOGLE_APPLICATION_CREDENTIALS` (which must be that file) only with
  `--use_application_default_credentials`, and otherwise by gcloud's active account (which must be
  the key's `client_email`). For any other endpoint (an IP address) it asks the proxy's
  reserved host for an access token (at most an hour) and prints the `ExecCredential`. The
  handle is the `private_key_id` of Lid's key file.

Both call `POST https://credentials.lid.internal/v1/operation` (through `HTTPS_PROXY`, with
`curl`) with `{"handle": <placeholder>, "name": <operation>, "input": {...}}` and read
`{"values": {"token": ...}, "expires_at": <unix seconds>}`:

| shim | `name` | `input` |
| ---- | ------ | ------- |
| `aws` | `eks-token` | `{"cluster": ..., "region": ...}` |
| `gke-gcloud-auth-plugin` | `access-token` | `{}` |

What a shim prints is built from `values.token` and `expires_at` alone; on an error it prints
the HTTP status and a short filtered error code, never the answer. The shims have tests
([`shims/test.sh`](./images/sandbox/shims/test.sh), run by CI) for the pass-through and the
`ExecCredential` output.

### Design

- **One image,** small on purpose: what is not needed by everyone is installed on demand.
- **Pinned by digest:** Lid refers to a released image by its digest, not by its tag.
- **Boots with no network:** nothing in the image needs to reach the network to start.
- **No CA baked in:** whoever runs the image may add a CA to the system bundle at start;
  because every tool reads that bundle, it is trusted everywhere.

## Using it locally

```sh
docker run --rm -it ghcr.io/heylid/lid-sandbox:<version>
```

To build it yourself:

```sh
docker build -t lid-sandbox:dev images/sandbox
images/sandbox/smoke-test.sh lid-sandbox:dev
images/sandbox/shims/test.sh   # the shims' tests: need bash and jq, no Docker
```

## Versions and releases

- Pushing the tag `sandbox-vX.Y.Z` publishes `ghcr.io/heylid/lid-sandbox:X.Y.Z` and creates a
  GitHub release for the tag.
- **Versions are immutable:** a published version is never re-pushed, and the workflow refuses
  to overwrite one.
- **Digests** are in each [release's notes](https://github.com/heylid/lid-images/releases). Pin by digest: `ghcr.io/heylid/lid-sandbox@sha256:...`.
- Layers are gzip-compressed (checked in CI), for registries and runtimes that do not accept zstd.
- Images are not signed yet.
- **To cut a release** (maintainers): merge to `main`, then
  `git tag sandbox-vX.Y.Z && git push origin sandbox-vX.Y.Z`. The tag must be on `main`. The
  first time, make the package public in the organization's package settings. If a run fails
  after the push, run the release workflow by hand from `main` with the version: it looks up
  the existing image's digest and creates the release without pushing, after re-checking the image. If that check or the
  smoke test of the pushed image fails, cut a new version: the failed one is immutable.

Pull requests build the image without pushing it and run the smoke test.

## Layout

```
images/<name>/Dockerfile   one directory per image
images/<name>/smoke-test.sh
images/sandbox/shims/      the cloud shims and their tests
.github/workflows/         <name>-pr.yml and <name>-release.yml
```

A new image gets its own directory, workflows and tag prefix (`<name>-vX.Y.Z`).

## Security

Report vulnerabilities privately to **security@heylid.dev**, not in a public issue. See
[`SECURITY.md`](./SECURITY.md). The repository holds no secrets.

## Contributing

Outside pull requests are welcome; see [`CONTRIBUTING.md`](./CONTRIBUTING.md).

## Licence

[Apache-2.0](./LICENSE).
