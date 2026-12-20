TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TOOL_NAME = carairctl
carairctl_FILES = carairctl.m
carairctl_CFLAGS = -fobjc-arc -I../src/Common
carairctl_INSTALL_PATH = /usr/bin
carairctl_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk
