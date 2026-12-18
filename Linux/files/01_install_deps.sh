#!/bin/bash
set -euo pipefail

if   command -v apt-get >/dev/null; then PM=apt
elif command -v dnf     >/dev/null; then PM=dnf
elif command -v yum     >/dev/null; then PM=yum
elif command -v zypper  >/dev/null; then PM=zypper
else echo "Unsupported package manager"; exit 1
fi
echo "Package manager: $PM"

PKGS=(jq unzip fontconfig)
command -v curl >/dev/null || PKGS+=(curl)
command -v tar  >/dev/null || PKGS+=(tar)
command -v od   >/dev/null || PKGS+=(coreutils)

case "$PM" in
  apt)
    export DEBIAN_FRONTEND=noninteractive
    APT="apt-get -y -o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
    for i in 1 2 3 4 5; do
      if $APT update && $APT full-upgrade && $APT install ca-certificates "${PKGS[@]}"; then break; fi
      if [ "$i" -eq 5 ]; then echo "apt failed 5 times"; exit 1; fi
      echo "apt failed (mirror sync?), retry $i/5 in 60s"
      sleep 60
    done
    ;;
  dnf|yum)
    $PM -y upgrade
    $PM -y install ca-certificates "${PKGS[@]}"
    ;;
  zypper)
    for i in $(seq 1 60); do
      zypper --non-interactive lr >/dev/null 2>&1 && break
      echo "Waiting for SUSE repositories... ($i/60)"
      sleep 10
    done
    zypper --non-interactive --gpg-auto-import-keys refresh
    zypper --non-interactive update
    zypper --non-interactive install ca-certificates "${PKGS[@]}"
    ;;
esac

jq --version
unzip -v | head -n 1 || true
