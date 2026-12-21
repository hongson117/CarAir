ifdef CARAIR_BUILD_ROOTFUL
unexport THEOS_PACKAGE_SCHEME
else
export THEOS_PACKAGE_SCHEME ?= roothide
endif
export TARGET := iphone:clang:16.5:15.0
export ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CarAirSB CarAirCarPlay CarAirClient

CarAirSB_FILES = \
	src/SpringBoard/CarAirSB.x \
	src/SpringBoard/CAAppLauncher.m \
	src/SpringBoard/CAIPCBridge.m \
	src/SpringBoard/CAWazeBubbleView.m \
	src/SpringBoard/CARightMenuView.m \
	src/SpringBoard/CACinemaControlBarView.m \
	src/SpringBoard/CAOnCarKeyboardView.m \
	src/SpringBoard/CASceneHostView.m \
	src/SpringBoard/CASplitWorkspaceViewController.m \
	src/SpringBoard/CADeskSimulatorManager.m \
	src/SpringBoard/CACarPlayManager.m \
	src/SpringBoard/CAHeadUnitServer.m \
	src/SpringBoard/CARuntimeDumper.m \
	src/Common/CALogger.m \
	src/Common/CAPrefs.m
CarAirSB_CFLAGS = -fobjc-arc -Isrc/Common -Isrc/SpringBoard -Wno-deprecated-declarations
CarAirSB_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore CoreLocation

CarAirCarPlay_FILES = \
	src/CarPlay/CarAirCarPlay.x \
	src/Common/CALogger.m \
	src/Common/CAPrefs.m
CarAirCarPlay_CFLAGS = -fobjc-arc -Isrc/Common -Isrc/SpringBoard -Wno-deprecated-declarations
CarAirCarPlay_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore

CarAirClient_FILES = \
	src/Client/CarAirClient.x \
	src/Common/CALogger.m \
	src/Common/CAPrefs.m
CarAirClient_CFLAGS = -fobjc-arc -Isrc/Common -Wno-deprecated-declarations
CarAirClient_FRAMEWORKS = UIKit Foundation AVFoundation CoreMedia MediaPlayer CoreGraphics CoreLocation

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs tools
include $(THEOS_MAKE_PATH)/aggregate.mk
