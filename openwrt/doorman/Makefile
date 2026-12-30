# OpenWrt package for Doorman (router side).
# Build with the OpenWrt SDK, using the openwrt/ folder of this repo as a feed:
#   echo "src-link doorman /path/to/doorman/openwrt" >> feeds.conf
#   ./scripts/feeds update doorman && ./scripts/feeds install doorman
#   make package/doorman/compile
# Gives doorman-*.apk on OpenWrt 25.x and newer, doorman_*.ipk on 23.05/24.10.

include $(TOPDIR)/rules.mk

PKG_NAME:=doorman
PKG_VERSION:=4.10.0
PKG_RELEASE:=1

PKG_MAINTAINER:=Mohammad Saliq (github.com/darsaliq00)
PKG_LICENSE:=GPL-3.0-or-later

include $(INCLUDE_DIR)/package.mk

define Package/doorman
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Doorman: manage your router from the Doorman app
  URL:=https://github.com/darsaliq00/doorman
  # kmod-nft-bridge is wanted but not required: snapshot firmware often has
  # no kernel modules in its package lists. Setup installs it when it can;
  # without it Doorman still blocks internet access, not LAN-to-LAN traffic.
  DEPENDS:=+ucode +ucode-mod-fs +ucode-mod-uci +ucode-mod-ubus +uhttpd +firewall4
  PKGARCH:=all
endef

define Package/doorman/description
  Router side of Doorman, an Android app that manages an OpenWrt router
  from anywhere over Tailscale, like an ISP's TR-069 remote management:
  approve new devices, pause and schedule devices, WiFi and guest WiFi,
  LAN settings, lights, diagnostics, connection health, bufferbloat test
  and SQM setup. Every risky change is undone automatically unless the app
  confirms it. Needs Tailscale on the router (the app connects over it).
endef

define Package/doorman/conffiles
/etc/config/doorman
endef

# The router files live in router/doorman in the same repository. The web
# app is its own repository, doorman-console: its built files (www/) are
# taken from a checkout next to this one, or from WEB=/path/to/www.
DOORMAN_DIR:=$(realpath $(CURDIR))
SRC:=$(abspath $(DOORMAN_DIR)/../../router/doorman)
WEB?=$(abspath $(DOORMAN_DIR)/../../../doorman-console/www)

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)/www
	$(CP) $(SRC)/* $(PKG_BUILD_DIR)/
	if [ -f $(WEB)/index.html ]; then $(CP) $(WEB)/* $(PKG_BUILD_DIR)/www/; fi
endef

define Build/Compile
endef

define Package/doorman/install
	$(INSTALL_DIR) $(1)/usr/share/ucode/doorman
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/*.uc $(1)/usr/share/ucode/doorman/
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/doorman $(1)/usr/bin/doorman
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/doorman.init $(1)/etc/init.d/doorman
	$(INSTALL_DIR) $(1)/www-doorman/cgi-bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/api $(1)/www-doorman/cgi-bin/api
	$(INSTALL_DIR) $(1)/www-doorman-portal/cgi-bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/portal.cgi $(1)/www-doorman-portal/cgi-bin/portal
	$(INSTALL_DIR) $(1)/www-doorman-ask/cgi-bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/ask.cgi $(1)/www-doorman-ask/cgi-bin/ask
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/90-doorman.hotplug $(1)/etc/hotplug.d/iface/90-doorman
	$(INSTALL_DIR) $(1)/usr/share/doorman
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/setup.sh $(1)/usr/share/doorman/setup.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/extras.sh $(1)/usr/share/doorman/extras.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/mesh.sh $(1)/usr/share/doorman/mesh.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/ts-zone.sh $(1)/usr/share/doorman/ts-zone.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/uninstall.sh $(1)/usr/share/doorman/uninstall.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/web.sh $(1)/usr/share/doorman/web.sh
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/hints.sh $(1)/usr/share/doorman/hints.sh
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/bot.jpg $(1)/usr/share/doorman/bot.jpg
	echo "$(PKG_VERSION)" > $(1)/usr/share/doorman/version
	# Setup runs from uci-defaults: right away when the package is installed,
	# or on the first boot of a firmware image that includes Doorman.
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/doorman.uci-defaults $(1)/etc/uci-defaults/90-doorman
endef

define Package/doorman/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
sh /usr/share/doorman/uninstall.sh --package
exit 0
endef

# The web app (http://doorman.lan), a separate package so routers with little
# flash can leave it out. Its files are built in the doorman-console
# repository and committed there (www/), so building this package needs no
# Node.js.
define Package/doorman-web
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Doorman in the browser, at http://doorman.lan
  URL:=https://github.com/darsaliq00/doorman
  DEPENDS:=+doorman
  PKGARCH:=all
endef

define Package/doorman-web/description
  The Doorman web app, served by the router itself. Open http://doorman.lan
  on any computer or phone on the home network; the router's own address
  still opens LuCI. Sign in with the router password or a Doorman key.
endef

define Package/doorman-web/install
	@[ -f $(PKG_BUILD_DIR)/www/index.html ] || { echo "doorman-web: no web app files; check out doorman-console next to this repository or pass WEB=/path/to/doorman-console/www"; exit 1; }
	$(INSTALL_DIR) $(1)/www/doorman
	$(CP) $(PKG_BUILD_DIR)/www/* $(1)/www/doorman/
endef

define Package/doorman-web/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
sh /usr/share/doorman/web.sh on
exit 0
endef

define Package/doorman-web/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
sh /usr/share/doorman/web.sh off
exit 0
endef

$(eval $(call BuildPackage,doorman))
$(eval $(call BuildPackage,doorman-web))
