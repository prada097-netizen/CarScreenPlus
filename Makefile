TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard CarPlay

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CarScreenPlus
CarScreenPlus_FILES = src/Fixups.c $(filter-out src/Tweak.m,$(wildcard src/*.m)) src/Tweak.m
CarScreenPlus_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function -Wno-unguarded-availability-new
CarScreenPlus_LDFLAGS = -Wl,-no_data_const
CarScreenPlus_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

before-package::
	$(ECHO_NOTHING)for f in $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/CarScreenPlus.dylib $(THEOS_STAGING_DIR)/Library/PreferenceBundles/CarScreenPlusPrefs.bundle/CarScreenPlusPrefs; do python3 tools/fix_arm64e.py $$f && $(TARGET_CODESIGN) -S $$f; done$(ECHO_END)
