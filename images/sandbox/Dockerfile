# syntax=docker/dockerfile:1
FROM ubuntu:24.04@sha256:9c7f200c07e3d4a03e7249d2c16bf66a51120fb876aa2242cf31451412543289

ARG NODE_VERSION=26.13.1
ARG NODE_SHA256=5c063e46bab0fbc1c17cc445d7ff129cbdcd0471be6ed83b6ab864f8143bc864
ARG GH_VERSION=2.105.0
ARG GH_SHA256=79e7ab5db738c48777b696e374f8b428f0647debfb424f44d2f426370407fe2f
ARG AWSCLI_VERSION=2.43.5
ARG AWSCLI_SHA256=79708dd15abac523dbc878ee4354169651b35c3b7590794402ce9bfe01117606
ARG SSM_PLUGIN_VERSION=1.2.896.0
ARG SSM_PLUGIN_SHA256=53f51fcc67314a4bf85888a38a3967cd41f8d0f28a60a9469a63acf935ba713e
ARG KUBECTL_VERSION=1.37.4
ARG KUBECTL_SHA256=dbb78632a3ce9f64c5dbe98bf4200d3063ef67f806745cdf95caf0e1497f4ca8
ARG UV_VERSION=0.13.13
ARG UV_SHA256=f5721ccf97321af0b405ca7d615a830a332848e3dfb293bcd93e95c829ab37a9
ARG GCLOUD_VERSION=595.0.0
ARG GKE_PLUGIN_SHA256=85c5a20ed2e017f332e83c18fed9856e3e47e3cd4fe57147963378498cae13d0
ARG GCLOUD_SHA256=74261a128caf8741c2b6aefff463cc452d2d39c0ece612b8d105a50526853134
# Version of the gcloud MCP server: the gcloud integration's manifest (lid-gcp) names the same one.
ARG GCLOUD_MCP_VERSION=0.5.3

# Build-time only: not kept in the image's environment.
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl fd-find git jq less nano \
      openssh-client procps python3 python3-pip python3-venv ripgrep \
      sudo unzip xz-utils zip \
 && ln -s /usr/bin/fdfind /usr/local/bin/fd \
 && rm -rf /var/lib/apt/lists/*

# Node.js LTS (npm and npx included), from the official release tarball.
RUN curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
 && echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c - \
 && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
      --exclude='*/CHANGELOG.md' --exclude='*/README.md' \
      --exclude='*/share/doc' --exclude='*/share/man' --exclude='*/share/systemtap' \
 && rm /tmp/node.tar.xz

# GitHub CLI, from the official release tarball.
RUN curl -fsSL -o /tmp/gh.tar.gz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_amd64.tar.gz" \
 && echo "${GH_SHA256}  /tmp/gh.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/gh.tar.gz -C /usr/local --strip-components=1 \
      "gh_${GH_VERSION}_linux_amd64/bin/gh" \
 && rm /tmp/gh.tar.gz

# AWS CLI v2, from the official installer bundle, under /usr/local/aws-cli (the real binary is
# /usr/local/aws-cli/v2/current/bin/aws). The installer's /usr/local/bin/aws symlink is removed:
# that name is Lid's shim (below), which runs the real CLI for everything but `eks get-token`.
RUN curl -fsSL -o /tmp/awscli.zip "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-${AWSCLI_VERSION}.zip" \
 && echo "${AWSCLI_SHA256}  /tmp/awscli.zip" | sha256sum -c - \
 && unzip -q -d /tmp /tmp/awscli.zip \
 && /tmp/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin \
 && rm -f /usr/local/bin/aws /usr/local/bin/aws_completer \
 && rm -rf /tmp/aws /tmp/awscli.zip /usr/local/aws-cli/v2/current/dist/awscli/examples \
 && /usr/local/aws-cli/v2/current/bin/aws --version

# Session Manager plugin (for `aws ssm start-session`), from the official package.
RUN curl -fsSL -o /tmp/ssm.deb "https://s3.amazonaws.com/session-manager-downloads/plugin/${SSM_PLUGIN_VERSION}/ubuntu_64bit/session-manager-plugin.deb" \
 && echo "${SSM_PLUGIN_SHA256}  /tmp/ssm.deb" | sha256sum -c - \
 && dpkg -i /tmp/ssm.deb \
 && rm /tmp/ssm.deb

# kubectl, from the official release.
RUN curl -fsSL -o /tmp/kubectl "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
 && echo "${KUBECTL_SHA256}  /tmp/kubectl" | sha256sum -c - \
 && install -m 0755 /tmp/kubectl /usr/local/bin/kubectl \
 && rm /tmp/kubectl

# uv and uvx (they run Python tools, such as the AWS MCP proxy, without installing them).
RUN curl -fsSL -o /tmp/uv.tar.gz "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz" \
 && echo "${UV_SHA256}  /tmp/uv.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/uv.tar.gz -C /usr/local/bin --strip-components=1 \
      uv-x86_64-unknown-linux-gnu/uv uv-x86_64-unknown-linux-gnu/uvx \
 && rm /tmp/uv.tar.gz

# Google Cloud CLI: the versioned release with gke-gcloud-auth-plugin and no other component.
# Its directory is not on PATH: `gcloud` is linked into /usr/local/bin, and the plugin there is
# Lid's shim (below), which runs the real one at /usr/local/google-cloud-sdk/bin.
RUN curl -fsSL -o /tmp/gcloud.tar.gz "https://storage.googleapis.com/cloud-sdk-release/google-cloud-cli-${GCLOUD_VERSION}-linux-x86_64.tar.gz" \
 && echo "${GCLOUD_SHA256}  /tmp/gcloud.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/gcloud.tar.gz -C /usr/local \
 && rm /tmp/gcloud.tar.gz \
 && /usr/local/google-cloud-sdk/install.sh --quiet --usage-reporting=false --command-completion=false \
      --path-update=false --rc-path=/dev/null \
 && /usr/local/google-cloud-sdk/bin/gcloud components remove bq gsutil gcloud-crc32c --quiet \
 && /usr/local/google-cloud-sdk/bin/gcloud components install gke-gcloud-auth-plugin --quiet \
 && echo "${GKE_PLUGIN_SHA256}  /usr/local/google-cloud-sdk/bin/gke-gcloud-auth-plugin" | sha256sum -c - \
 && /usr/local/google-cloud-sdk/bin/gcloud config set --installation component_manager/disable_update_check true \
 && ln -s /usr/local/google-cloud-sdk/bin/gcloud /usr/local/bin/gcloud \
 && rm -rf /usr/local/google-cloud-sdk/.install/.backup /root/.config/gcloud

# The gcloud MCP server (the gcloud integration's), installed ahead of time: started cold,
# `npx -y` fetches about a hundred packages through the egress proxy, slower than a session
# allows a local server's handshake. Not on PATH: the integration runs
# /opt/lid/gcloud-mcp/bin/gcloud-mcp when the marker file names the version it pins, and `npx`
# otherwise. `--ignore-scripts`: the registry package ships its built bundle.
RUN npm install --global --prefix /opt/lid/gcloud-mcp --ignore-scripts --no-audit --no-fund \
      "@google-cloud/gcloud-mcp@${GCLOUD_MCP_VERSION}" \
 && echo "${GCLOUD_MCP_VERSION}" > /opt/lid/gcloud-mcp/.version \
 && chmod -R a+rX,go-w /opt/lid \
 && rm -rf /root/.npm \
 && /opt/lid/gcloud-mcp/bin/gcloud-mcp --help >/dev/null

# Lid's shims (see shims/): `aws eks get-token` and gke-gcloud-auth-plugin without a real
# credential in the sandbox. Everything else runs the real tools untouched.
RUN mkdir -p -m 0755 /usr/local/lib/lid
COPY --chmod=0755 shims/aws shims/gke-gcloud-auth-plugin /usr/local/bin/
COPY --chmod=0644 shims/shim-common.sh /usr/local/lib/lid/shim-common.sh

# User "lid" (uid 1000) with passwordless sudo. The base image ships a user
# with uid 1000 already; it is replaced.
RUN userdel -r ubuntu \
 && useradd --uid 1000 --create-home --shell /bin/bash lid \
 && echo 'lid ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/lid \
 && echo 'Defaults env_keep += "SSL_CERT_FILE REQUESTS_CA_BUNDLE NODE_EXTRA_CA_CERTS CURL_CA_BUNDLE GIT_SSL_CAINFO PIP_CERT"' > /etc/sudoers.d/ca-env \
 && chmod 0440 /etc/sudoers.d/lid /etc/sudoers.d/ca-env \
 && mkdir /workspace \
 && chown lid:lid /workspace

# ~/.local/bin (where tools such as docker-credential-ecr-login are installed for the user) is on
# PATH for every kind of shell: the image's environment (what commands run through the image's
# config see), login shells (/etc/profile.d) and non-login interactive ones (/etc/bash.bashrc).
# /etc/environment is for PAM sessions. Each is idempotent.
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/home/lid/.local/bin
RUN printf '%s\n' 'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$PATH:$HOME/.local/bin" ;; esac' 'export PATH' > /etc/profile.d/lid-path.sh \
 && cp /etc/profile.d/lid-path.sh /tmp/lid-path.sh \
 && printf '\n%s\n' "$(cat /tmp/lid-path.sh)" >> /etc/bash.bashrc && rm /tmp/lid-path.sh \
 && echo 'PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/home/lid/.local/bin"' >> /etc/environment

# Every tool reads the system CA bundle, so a CA added to it at start is
# trusted everywhere. No CA is baked into the image.
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt \
    NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt \
    CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt \
    GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt \
    PIP_CERT=/etc/ssl/certs/ca-certificates.crt

USER lid
WORKDIR /workspace
CMD ["/bin/bash"]
