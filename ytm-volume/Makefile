THEOS_PACKAGE_SCHEME = rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TOOL_NAME = ytm-volume

ytm-volume_FILES = main.m
ytm-volume_CFLAGS = -fobjc-arc
ytm-volume_FRAMEWORKS = Foundation AVFoundation
ytm-volume_CODESIGN_FLAGS = -Sentitlements.plist
ytm-volume_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tool.mk
