#!/bin/sh
# Run on OpenWrt after checking the public-key hash against the reviewed commit.
set -eu
. /etc/openwrt_release
case "$DISTRIB_RELEASE" in 25.12.*) ;; *) echo "Expected OpenWrt 25.12.x"; exit 1;; esac
hash=${1:?supply the reviewed SHA256 fingerprint of packaging/doorman.pem}
case "$hash" in *[!a-f0-9]*) exit 2;; esac
[ "${#hash}" -eq 64 ] || exit 2
base=https://darsaliq00.github.io/doorman
key=/etc/apk/keys/doorman.pem
repo=/etc/apk/repositories.d/doorman.list
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
wget -O "$tmp/key" "$base/doorman.pem"
[ "$(sha256sum "$tmp/key" | cut -d' ' -f1)" = "$hash" ] || { echo 'Key mismatch'; exit 1; }
printf '%s\n' "$base/25.12/packages.adb" > "$tmp/repo"
mkdir -p /etc/apk/keys /etc/apk/repositories.d
[ ! -e "$key" ] || cmp "$key" "$tmp/key"
[ ! -e "$repo" ] || cmp "$repo" "$tmp/repo"
cp "$tmp/key" "$key"
cp "$tmp/repo" "$repo"
apk update
apk add --simulate doorman doorman-web
