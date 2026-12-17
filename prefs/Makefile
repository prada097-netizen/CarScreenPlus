TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CarScreenPlusPrefs
CarScreenPlusPrefs_FILES = ../src/Fixups.c Prefs.m ../src/Preferences.m
CarScreenPlusPrefs_INSTALL_PATH = /Library/PreferenceBundles
CarScreenPlusPrefs_FRAMEWORKS = UIKit
CarScreenPlusPrefs_PRIVATE_FRAMEWORKS = Preferences
CarScreenPlusPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
CarScreenPlusPrefs_LDFLAGS = -Wl,-no_data_const

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/CarScreenPlusPrefs.plist$(ECHO_END)
