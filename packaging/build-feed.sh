#!/usr/bin/env bash
# Run from the Doorman checkout on x86_64 Linux with a fresh OpenWrt SDK.
set -euo pipefail
root=$(pwd)
sdk=$(realpath "${1:?expected SDK directory}")
web=$(realpath "${2:?expected doorman-console/www}")
out=$root/site
test -s "$web/index.html"
test -f "$sdk/feeds.conf.default"
[[ ! -e "$out" && ! -e "$sdk/package/doorman" ]]
makefile=openwrt/doorman/Makefile
version=$(sed -n 's/^PKG_VERSION:=//p' "$makefile")
release=$(sed -n 's/^PKG_RELEASE:=//p' "$makefile")
[[ $version =~ ^[0-9]+(\.[0-9]+){2}$ && $release =~ ^[0-9]+$ ]]
cp -R openwrt/doorman "$sdk/package/"
(
  cd "$sdk"
  ./scripts/feeds update base
  ./scripts/feeds install -p base ucode uhttpd firewall4
  printf '%s\n' 'CONFIG_PACKAGE_doorman=m' 'CONFIG_PACKAGE_doorman-web=m' > .config
  make defconfig
  grep -Eq '^CONFIG_PACKAGE_doorman-web=[ym]$' .config
  make -j2 package/doorman/compile V=s DOORMAN_DIR="$root/openwrt/doorman" WEB="$web"
)
mkdir -p "$out/25.12"
for name in doorman doorman-web; do
  pkg="$name-$version-r$release.apk"
  mapfile -t found < <(find "$sdk/bin" -type f -name "$pkg")
  [[ ${#found[@]} == 1 ]] || { echo "Expected one $pkg" >&2; exit 1; }
  cp "${found[0]}" "$out/25.12/"
done
