#!/usr/bin/env bash
# Run in a trusted private checkout. Requires authenticated GitHub CLI.
set -euo pipefail
umask 077
keydir=${HOME}/.config/doorman-feed
mkdir -p "$keydir"
chmod 700 "$keydir"
key=$keydir/signing.pem
if [[ ! -e $key ]]; then
  test ! -e packaging/doorman.pem || { echo 'Restore the existing private key first.'; exit 1; }
  openssl genrsa -out "$key" 3072
fi
openssl pkey -in "$key" -pubout -out "$keydir/doorman.pem"
if [[ -e packaging/doorman.pem ]]; then cmp packaging/doorman.pem "$keydir/doorman.pem"; fi
install -m644 "$keydir/doorman.pem" packaging/doorman.pem
sha256sum packaging/doorman.pem
gh secret set DOORMAN_APK_KEY --repo darsaliq00/doorman < "$key"
echo "Back up $key privately before deleting this workspace. Commit only packaging/doorman.pem."
