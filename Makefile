export THEOS_PACKAGE_SCHEME = roothide
export TARGET := iphone:clang:16.5:15.0
export ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CarAirSB CarAirClient

CarAirSB_FILES = src/SpringBoard/CarAirSB.x src/SpringBoard/CARuntimeDumper.m src/Common/CALogger.m src/Common/CAPrefs.m
CarAirSB_CFLAGS = -fobjc-arc -Isrc/Common -Wno-deprecated-declarations
CarAirSB_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore

CarAirClient_FILES = src/Client/CarAirClient.x src/Common/CALogger.m src/Common/CAPrefs.m
CarAirClient_CFLAGS = -fobjc-arc -Isrc/Common -Wno-deprecated-declarations
CarAirClient_FRAMEWORKS = UIKit Foundation AVFoundation CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs tools
include $(THEOS_MAKE_PATH)/aggregate.mk
