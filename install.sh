#!/bin/sh
# Doorman one-line installer for OpenWrt. Run on the router:
#
#   wget -qO- https://raw.githubusercontent.com/darsaliq00/doorman/main/install.sh | sh
#
# Downloads the latest Doorman router package from GitHub releases
# (.apk on OpenWrt 25.x, .ipk on 23.05 / 24.10), installs it, and tells you
# how to connect the app. Read it first if you like: it only downloads from
# github.com/darsaliq00/doorman and installs that one package.

set -e
REPO="darsaliq00/doorman"
API="https://api.github.com/repos/$REPO/releases/latest"
TMP="/tmp/doorman-install.$$"

say() { printf '%s\n' "$*"; }
die() { say "Error: $*" >&2; rm -rf "$TMP"; exit 1; }

# Download $1 to $2 (curl if installed: uclient-fetch sometimes times out on GitHub).
fetch() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --retry 3 -m 120 -o "$2" "$1"
	else
		uclient-fetch -q -T 60 -O "$2" "$1" || uclient-fetch -q -T 60 -O "$2" "$1"
	fi
}

[ "$(id -u)" = 0 ] || die "run this as root on the router"
[ -f /etc/openwrt_release ] || die "this doesn't look like OpenWrt"

if command -v apk >/dev/null 2>&1; then
	MGR=apk; PATTERN='doorman-[0-9][^"]*\.apk'
elif command -v opkg >/dev/null 2>&1; then
	MGR=opkg; PATTERN='doorman_[0-9][^"]*_all\.ipk'
else
	die "no package manager found (apk or opkg)"
fi

mkdir -p "$TMP"
say "Looking up the latest Doorman release..."
fetch "$API" "$TMP/release.json" || die "can't reach GitHub (is the router online?)"
URL=$(grep -o "\"browser_download_url\": *\"[^\"]*$PATTERN\"" "$TMP/release.json" | head -1 | sed 's/.*"\(https[^"]*\)"$/\1/')
[ -n "$URL" ] || die "no $MGR package found in the latest release"
FILE="$TMP/$(basename "$URL")"

say "Downloading $(basename "$URL")..."
fetch "$URL" "$FILE" || die "download failed"

say "Installing..."
if [ "$MGR" = apk ]; then
	apk add --allow-untrusted "$FILE"
else
	opkg update >/dev/null 2>&1 || true
	opkg install "$FILE"
fi
rm -rf "$TMP"

say ""
say "Doorman is installed."
say "Next: run   doorman pair   and scan the QR code with the Doorman app"
say "(app download: https://github.com/$REPO/releases/latest)."
say "Protection starts off: check your devices in the app, then turn it on."
