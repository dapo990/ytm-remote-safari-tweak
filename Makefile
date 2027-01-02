THEOS_PACKAGE_SCHEME = rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = MobileSafari Preferences SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YTMRemoteSafari

YTMRemoteSafari_FILES = Tweak.x
YTMRemoteSafari_CFLAGS = -fobjc-arc
YTMRemoteSafari_FRAMEWORKS = UIKit WebKit AVFoundation Foundation LocalAuthentication

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += ytmremote-ctl
SUBPROJECTS += ytm-volume
SUBPROJECTS += ytmremotesafariprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
