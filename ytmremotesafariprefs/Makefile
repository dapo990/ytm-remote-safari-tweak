THEOS_PACKAGE_SCHEME = rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = YTMRemoteSafariPrefs

YTMRemoteSafariPrefs_FILES = YTMRootListController.m
YTMRemoteSafariPrefs_FRAMEWORKS = UIKit Foundation
YTMRemoteSafariPrefs_PRIVATE_FRAMEWORKS = Preferences
YTMRemoteSafariPrefs_INSTALL_PATH = /Library/PreferenceBundles
YTMRemoteSafariPrefs_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk
