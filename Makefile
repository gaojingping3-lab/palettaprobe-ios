THEOS_PACKAGE_SCHEME ?= rootless
TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PalettaProbe

PalettaProbe_FILES = \
	Sources/PPStrokeEngine.m \
	Sources/PPAIGenerator.m \
	Sources/PPProbeManager.m \
	Sources/Tweak.m

PalettaProbe_CFLAGS = -fobjc-arc -ISources -Wno-deprecated-declarations -Wno-nullability-completeness
PTRAUTH_FLAG := $(shell clang --target=arm64e-apple-ios15.0 -fno-ptrauth-objc-class-ro -x objective-c -c /dev/null -o /dev/null 2>/dev/null && echo -fno-ptrauth-objc-class-ro)
PalettaProbe_CFLAGS += $(PTRAUTH_FLAG)

PalettaProbe_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics PhotosUI

include $(THEOS_MAKE_PATH)/tweak.mk
