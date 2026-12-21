#!/usr/bin/env bash
set -euo pipefail
url=https://downloads.openwrt.org/releases/25.12.7/targets/mediatek/filogic
mkdir sdk
cd sdk
curl -fsS --retry 3 "$url/sha256sums" -o sums
awk '$2 ~ /^\*?openwrt-sdk-25\.12\.7-mediatek-filogic[-_].*Linux-x86_64\.tar\.zst$/ {print}' sums > selected
test "$(wc -l < selected)" -eq 1
archive=$(awk '{sub(/^\*/,"",$2); print $2}' selected)
[[ $archive != */* ]]
curl -fsS --retry 3 "$url/$archive" -o "$archive"
sha256sum -c selected
tar --zstd -xf "$archive" --strip-components=1
