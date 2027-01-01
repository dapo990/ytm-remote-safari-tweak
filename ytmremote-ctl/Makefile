THEOS_PACKAGE_SCHEME = rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TOOL_NAME = ytmremote-ctl

ytmremote-ctl_FILES = main.c
ytmremote-ctl_CFLAGS = -fobjc-arc
ytmremote-ctl_CODESIGN_FLAGS = -Sentitlements.plist
ytmremote-ctl_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tool.mk
