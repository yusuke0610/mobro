# 全工程で使う 1 つのイメージ。対象が決める道具は入れない（ADR 0003）。

# Claude Code は npm の配布物に入っているネイティブバイナリだけを使う。
FROM node:22-slim AS claude
ARG CLAUDE_CODE_VERSION=2.1.354
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
    && cp -L "$(command -v claude)" /claude \
    && /claude --version

FROM ubuntu:24.04
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl gh git jq make nix-bin openssh-client patch ripgrep unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*

# デーモンも build user も使わない単独利用の Nix。Nix の sandbox は名前空間を作る
# 権限が要り、--cap-drop ALL と両立しないので切る。隔離はコンテナが受け持つ。
# store を明示するのは、自動だと空の /nix を見てホームの下の chroot store に
# 切り替わり、/nix/store を指すビルドが失敗するため。
RUN mkdir -p /etc/nix \
    && printf '%s\n' \
        'experimental-features = nix-command flakes' \
        'sandbox = false' \
        'build-users-group =' \
        'store = local' \
        > /etc/nix/nix.conf \
    && git config --system --add safe.directory '*'

COPY --from=claude /claude /usr/local/bin/claude
# 開発機や CI には node があるので、`#!/usr/bin/env node` の道具はそれを前提にする。
# 無いと bun が node の代わりに動き、対象の画面のテストが落ちた。
COPY --from=claude /usr/local/bin/node /usr/local/bin/node

# Linux の bind mount はホストの uid がそのまま見えるので、ビルドした人に合わせる。
ARG MOBRO_UID=1000
RUN (userdel -r ubuntu 2>/dev/null || true) \
    && useradd --create-home --uid "${MOBRO_UID}" --shell /bin/bash mobro \
    && rm -rf /nix && mkdir /nix && chown mobro /nix

ENV DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
USER mobro
WORKDIR /home/mobro
