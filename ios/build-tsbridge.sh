#!/bin/sh
# Build the Tailscale library for iOS (Frameworks/Tsbridge.xcframework) from
# ../tsbridge with gomobile. Runs on macOS with Xcode and Go.
set -e
cd "$(dirname "$0")/../tsbridge"
export GOTOOLCHAIN="${GOTOOLCHAIN:-auto}"
BIN="$PWD/.bin"
mkdir -p "$BIN"
CGO_ENABLED=0 GOBIN="$BIN" go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
PATH="$BIN:$PATH"
mkdir -p ../ios/Frameworks
rm -rf ../ios/Frameworks/Tsbridge.xcframework
gomobile bind -target=ios,iossimulator -iosversion 16.0 -ldflags="-s -w" -trimpath \
	-o ../ios/Frameworks/Tsbridge.xcframework .
echo "Built ios/Frameworks/Tsbridge.xcframework"
