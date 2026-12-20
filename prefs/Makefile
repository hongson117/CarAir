TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CarAirPrefs

CarAirPrefs_FILES = CARootListController.m CAAppPickerViewController.m CALogViewerViewController.m ../src/Common/CAPrefs.m ../src/Common/CALogger.m
CarAirPrefs_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
CarAirPrefs_PRIVATE_FRAMEWORKS = Preferences
CarAirPrefs_INSTALL_PATH = /Library/PreferenceBundles
CarAirPrefs_CFLAGS = -fobjc-arc -I../src/Common -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences/CarAirPrefs.plist$(ECHO_END)
