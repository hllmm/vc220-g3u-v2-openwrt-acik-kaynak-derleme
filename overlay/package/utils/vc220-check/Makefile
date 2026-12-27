include $(TOPDIR)/rules.mk

PKG_NAME:=vc220-check
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

define Package/vc220-check
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=TP-Link VC220-G3u v2 sysupgrade image checker
  DEPENDS:=@TARGET_econet_en751221
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) \
		-o $(PKG_BUILD_DIR)/vc220-check $(PKG_BUILD_DIR)/vc220-check.c $(TARGET_LDFLAGS)
endef

define Package/vc220-check/install
	$(INSTALL_DIR) $(1)/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vc220-check $(1)/sbin/
endef

$(eval $(call BuildPackage,vc220-check))
