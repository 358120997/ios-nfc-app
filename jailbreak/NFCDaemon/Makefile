# Theos tool（rootless）：NFC 引擎 daemon，第二阶段脚手架。
# launchd plist 的 rootless 安装路径（/var/jb 前缀）在第二阶段用
# Theos launchd 集成或手动 deb 布局确定。
ARCHS := arm64
TARGET := iphone:clang:14.0:14.0

include $(THEOS)/makefiles/common.mk

TOOL_NAME := nfcd
nfcd_FILES := main.c
nfcd_FRAMEWORKS := Foundation

include $(THEOS)/makefiles/tool.mk