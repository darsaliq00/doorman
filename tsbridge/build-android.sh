#!/bin/sh
# Build the app's Tailscale library (android/app/libs/tsbridge.aar) from this
# folder's Go source. Used by F-Droid's build and for local builds.
#
# Needs: Go (any version >= 1.21; it fetches the exact version go.mod asks
# for), and the Android NDK in ANDROID_NDK_HOME (or ANDROID_HOME/ndk/<ver>).
# gomobile and gobind are pinned in go.mod (tool lines) and built from source.
set -e
cd "$(dirname "$0")"

export GOTOOLCHAIN="${GOTOOLCHAIN:-auto}"
export GOFLAGS="${GOFLAGS:--trimpath}"

if [ -z "$ANDROID_NDK_HOME" ] && [ -n "$ANDROID_HOME" ] && [ -d "$ANDROID_HOME/ndk" ]; then
	ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$(ls "$ANDROID_HOME/ndk" | sort -V | tail -1)"
	export ANDROID_NDK_HOME
fi
[ -d "$ANDROID_NDK_HOME" ] || { echo "Set ANDROID_NDK_HOME to the Android NDK" >&2; exit 1; }

# gomobile and gobind at the versions in go.mod, into ./.bin
BIN="$PWD/.bin"
mkdir -p "$BIN"
# The tools themselves are plain Go (no C compiler needed for them).
CGO_ENABLED=0 GOBIN="$BIN" go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
PATH="$BIN:$PATH"

mkdir -p ../android/app/libs
gomobile bind -target=android/arm64 -androidapi 26 -ldflags="-s -w -buildid=" \
	-o ../android/app/libs/tsbridge.aar .
rm -f ../android/app/libs/tsbridge-sources.jar
echo "Built ../android/app/libs/tsbridge.aar"
