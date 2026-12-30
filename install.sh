#!/bin/sh
# Doorman one-line installer for OpenWrt. Run on the router:
#
#   uclient-fetch -qO- https://raw.githubusercontent.com/darsaliq00/doorman/main/install.sh | sh
#   (or: curl -fsSL ... | sh, or wget -qO- ... | sh)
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

# Download $1 to $2, optional Accept header $3.
# Uses the API asset URL for releases so uclient-fetch goes straight to
# release-assets.githubusercontent.com (uclient-fetch can time out on github.com).
fetch() {
	hdr="${3:-}"
	if command -v curl >/dev/null 2>&1; then
		if [ -n "$hdr" ]; then
			curl -fsSL --retry 3 -m 120 -H "Accept: $hdr" -o "$2" "$1"
		else
			curl -fsSL --retry 3 -m 120 -o "$2" "$1"
		fi
	else
		if [ -n "$hdr" ]; then
			uclient-fetch -q -T 60 --header="Accept: $hdr" -O "$2" "$1" ||
				uclient-fetch -q -T 60 --header="Accept: $hdr" -O "$2" "$1"
		else
			uclient-fetch -q -T 60 -O "$2" "$1" ||
				uclient-fetch -q -T 60 -O "$2" "$1"
		fi
	fi
}

find_asset() {
	pat="$1"
	i=0
	while name=$(jsonfilter -i "$TMP/release.json" -e "@.assets[$i].name" 2>/dev/null); do
		case "$name" in
			$pat)
				url=$(jsonfilter -i "$TMP/release.json" -e "@.assets[$i].url" 2>/dev/null)
				printf '%s|%s\n' "$name" "$url"
				return 0
				;;
		esac
		i=$((i + 1))
	done
	return 1
}

[ "$(id -u)" = 0 ] || die "run this as root on the router"
[ -f /etc/openwrt_release ] || die "this doesn't look like OpenWrt"

if command -v apk >/dev/null 2>&1; then
	MGR=apk; PATTERN='doorman-[0-9]*.apk'
elif command -v opkg >/dev/null 2>&1; then
	MGR=opkg; PATTERN='doorman_[0-9]*_all.ipk'
else
	die "no package manager found (apk or opkg)"
fi

mkdir -p "$TMP"
say "Looking up the latest Doorman release..."
fetch "$API" "$TMP/release.json" || die "can't reach GitHub (is the router online?)"
PAIR=$(find_asset "$PATTERN" || true)
[ -n "$PAIR" ] || die "no $MGR package found in the latest release"
NAME=${PAIR%%|*}
URL=${PAIR#*|}
FILE="$TMP/$NAME"

say "Downloading $NAME..."
fetch "$URL" "$FILE" "application/octet-stream" || die "download failed"

say "Installing..."
if [ "$MGR" = apk ]; then
	# Firmware that runs from RAM but keeps /etc and /usr (some switches): apk
	# has to be told that the package stays.
	ram=
	if grep -q '^[^ ]* / tmpfs ' /proc/mounts; then
		grep -q ' /usr overlay ' /proc/mounts && grep -q ' /etc overlay ' /proc/mounts ||
			die "this firmware runs from memory and keeps nothing after a restart; flash the full OpenWrt image first"
		ram=--force-non-repository
	fi
	apk add --allow-untrusted $ram "$FILE"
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
