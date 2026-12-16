# Theos deb 打包（rootless）：与云构建 App 共享同一份源码（ios/Sources）。
# 前置：Theos 已安装（Linux 服务器 192.168.0.164 或 Windows 原生）。
# 安装：make package install THEOS_DEVICE_IP=<iPhone IP> THEOS_DEVICE_PORT=22
ARCHS := arm64
TARGET := iphone:clang:14.0:14.0

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME := NFCApp
NFCApp_FILES := ../../ios/Sources/main.m \
                ../../ios/Sources/AppDelegate.m \
                ../../ios/Sources/NFCReaderViewController.m
NFCApp_FRAMEWORKS := UIKit CoreNFC
NFCApp_INFOPLIST_FILES := NFCApp-Info.plist

include $(THEOS)/makefiles/application.mk