TARGET := iphone:clang:latest:14.0
ARCHS = arm64e
INSTALL_TARGET_PROCESSES = Preferences

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SenriCN
SenriCN_FILES = Tweak.x SenriCNStrings.m
SenriCN_CFLAGS = -fobjc-arc -Wno-unused-function
SenriCN_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
