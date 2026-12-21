#!/usr/bin/env bash
set -euo pipefail
apk=$(realpath "${1:?path to SDK host apk}")
site=$(realpath site)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
key=$work/sign.pem
mkdir "$work/keys"
if [[ ${2:-} == publish ]]; then
  : "${FEED_PRIVATE_KEY:?Configure the repository secret first}"
  (umask 077; printf '%s\n' "$FEED_PRIVATE_KEY" > "$key")
  unset FEED_PRIVATE_KEY
  openssl pkey -in "$key" -pubout -out "$work/keys/doorman.pem"
  cmp -s packaging/doorman.pem "$work/keys/doorman.pem"
elif [[ ${2:-} == test ]]; then
  openssl genrsa -out "$key" 3072
  openssl pkey -in "$key" -pubout -out "$work/keys/doorman.pem"
else
  exit 2
fi
cp "$work/keys/doorman.pem" "$site/"
cd "$site/25.12"
files=(*.apk)
[[ ${#files[@]} == 2 && -f ${files[0]} && -f ${files[1]} ]]
# Replace the disposable SDK signatures only on our two local build outputs.
for file in "${files[@]}"; do
  "$apk" adbsign --allow-untrusted --reset-signatures --sign-key "$key" "$file"
done
"$apk" verify --keys-dir "$work/keys" "${files[@]}"
"$apk" mkndx --keys-dir "$work/keys" --sign-key "$key" --output packages.adb "${files[@]}"
test -s packages.adb
# Read the local repository with the same public key a router will install.
mkdir -p "$work/root/etc/apk/keys" "$work/root/lib/apk/db" "$work/root/var/cache/apk"
touch "$work/root/etc/apk/world" "$work/root/lib/apk/db/installed"
cp "$site/doorman.pem" "$work/root/etc/apk/keys/"
printf "%s/25.12/packages.adb\n" "$site" > "$work/root/etc/apk/repositories"
"$apk" --root "$work/root" --arch aarch64_cortex-a53 list --available > "$work/list"
grep -E '^doorman-[0-9]' "$work/list"
grep -E '^doorman-web-[0-9]' "$work/list"
cd "$site"
sha256sum doorman.pem 25.12/* > SHA256SUMS
cat SHA256SUMS
