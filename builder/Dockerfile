# EmuStation Builder
# Copyright (C) 2026  Marcel Joachim Kloubert
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# Builder image for EmuStation Builder. Runs privileged (loop devices) and
# cross-compiles the web UI. Pins: Go, Tailwind standalone CLI, actionlint (each with SHA256).
FROM debian:trixie

ARG TARGETARCH
ARG GO_VERSION=1.26.10
ARG GO_SHA256_AMD64=ccfe7ae822d2c2f41f4fe7c956199967a4dac22d0ee0d2b2bfdb440aab3b20c5
ARG GO_SHA256_ARM64=3f4227ce7b206a513e794f1393adb473a07b46e94d18bd15d1c684bbb7319797
ARG TAILWIND_VERSION=v4.3.3
ARG TAILWIND_SHA256_X64=dc61b3ac6b8c9ca874c0cc4c57b2409791a64c5540404ca5f5367360babc313a
ARG TAILWIND_SHA256_ARM64=55fd0b241214eff3de1e8ee4f22796662f2d2e7a49bcfca7477cfd0bac398195

ARG ACTIONLINT_VERSION=1.7.12
ARG ACTIONLINT_SHA256_AMD64=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
ARG ACTIONLINT_SHA256_ARM64=325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      qemu-user-static binfmt-support \
      fdisk parted e2fsprogs zerofree dosfstools xz-utils qemu-utils rsync \
      openssl ca-certificates curl git file jq \
      libxml2-utils xmlstarlet nftables fail2ban \
      gcc libc6-dev \
      bats shellcheck lintian sudo openssh-client \
 && rm -rf /var/lib/apt/lists/*

# bats runs as this user (builder/run.sh run_bats): our root scripts ignore test overrides as root.
RUN useradd -m -u 1000 -s /bin/bash tester

RUN set -eu; \
    case "${TARGETARCH:-$(dpkg --print-architecture)}" in \
      amd64) go_arch=amd64; go_sha="$GO_SHA256_AMD64"; tw_arch=x64;   tw_sha="$TAILWIND_SHA256_X64"; al_sha="$ACTIONLINT_SHA256_AMD64" ;; \
      arm64) go_arch=arm64; go_sha="$GO_SHA256_ARM64"; tw_arch=arm64; tw_sha="$TAILWIND_SHA256_ARM64"; al_sha="$ACTIONLINT_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: ${TARGETARCH:-?}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GO_VERSION}.linux-${go_arch}.tar.gz"; \
    echo "${go_sha}  /tmp/go.tgz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tgz; \
    rm /tmp/go.tgz; \
    curl -fsSL -o /usr/local/bin/tailwindcss \
      "https://github.com/tailwindlabs/tailwindcss/releases/download/${TAILWIND_VERSION}/tailwindcss-linux-${tw_arch}"; \
    echo "${tw_sha}  /usr/local/bin/tailwindcss" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/tailwindcss; \
    curl -fsSL -o /tmp/actionlint.tgz \
      "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_${go_arch}.tar.gz"; \
    echo "${al_sha}  /tmp/actionlint.tgz" | sha256sum -c -; \
    tar -C /usr/local/bin -xzf /tmp/actionlint.tgz actionlint; \
    rm /tmp/actionlint.tgz

ENV PATH=/usr/local/go/bin:$PATH \
    GOMODCACHE=/cache/go/mod \
    GOCACHE=/cache/go/build \
    GOFLAGS=-buildvcs=false \
    TAILWINDCSS=/usr/local/bin/tailwindcss

WORKDIR /work
