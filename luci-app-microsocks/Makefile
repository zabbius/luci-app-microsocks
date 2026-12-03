include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-microsocks
PKG_VERSION:=0.0.1
PKG_LICENSE:=MIT

LUCI_TITLE:=LuCI app for the microsocks SOCKS5 proxy: multiple instances
LUCI_DESCRIPTION:=Run any number of SOCKS5 proxies on one router: each user-named UCI instance section becomes its own procd-supervised microsocks process, configured by argv alone (listen address/port, outgoing bind address, SOCKS5 user/pass auth, auth-once, quiet, idle timeout, IP whitelist), validated in the browser; Save & Apply commits UCI and a procd reload trigger restarts the instances. Depends on the upstream microsocks feed package for the binary and the service user.
LUCI_DEPENDS:=+luci-base +microsocks

# luci.mk does not add conffiles on its own
define Package/$(PKG_NAME)/conffiles
/etc/config/microsocks-app
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
