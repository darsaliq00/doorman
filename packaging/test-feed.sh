#!/usr/bin/env bash
# Exercise the actual install macros without installing or starting any service.
set -euo pipefail
root=$PWD
apk=$(realpath "${1:?host apk}")
web=$(realpath "${2:?console www}")
test -s "$web/index.html"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/site/25.12" "$tmp/include"
touch "$tmp/rules.mk" "$tmp/include/package.mk"
cat > "$tmp/test.mk" <<'MAKE'
include Makefile
include $(TOPDIR)/macros
.PHONY: stage
stage:
	$(Build/Prepare)
	$(call Package/doorman/install,$(TOPDIR)/core)
	$(call Package/doorman-web/install,$(TOPDIR)/web)
	@echo $(PKG_VERSION)-r$(PKG_RELEASE) > $(TOPDIR)/version
MAKE
cat > "$tmp/macros" <<'MAKE'
INSTALL_DIR=install -d
INSTALL_BIN=install -m0755
INSTALL_DATA=install -m0644
CP=cp -a
MAKE
make -s -C openwrt/doorman -f "$tmp/test.mk" stage TOPDIR="$tmp" INCLUDE_DIR="$tmp/include" PKG_BUILD_DIR="$tmp/src" WEB="$web"
test -x "$tmp/core/usr/bin/doorman"
test -x "$tmp/core/etc/uci-defaults/90-doorman"
diff -r "$web" "$tmp/web/www/doorman"
test ! -e "$tmp/core/www/doorman"
cd "$tmp"
version=$(cat version)
for name in doorman doorman-web; do
  files=core
  if [[ $name == doorman-web ]]; then files=web; fi
  "$apk" mkpkg --info "name:$name" --info "version:$version" --info arch:noarch \
    --files "$files" --output "site/25.12/$name-$version.apk"
done
bash "$root/packaging/sign-feed.sh" "$apk" test
# Production path with a throwaway key. Never install these test fixtures.
mkdir packaging
openssl genrsa -out test.key 3072
openssl pkey -in test.key -pubout -out packaging/doorman.pem
FEED_PRIVATE_KEY=$(cat test.key) bash "$root/packaging/sign-feed.sh" "$apk" publish
(cd site && sha256sum -c SHA256SUMS)
openssl genrsa 2048 2>/dev/null | openssl pkey -pubout > packaging/doorman.pem
if FEED_PRIVATE_KEY=$(cat test.key) bash "$root/packaging/sign-feed.sh" "$apk" publish >/dev/null 2>&1; then exit 1; fi
echo 'Packaging and signing checks passed'
