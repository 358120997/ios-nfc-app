#!/usr/bin/env bash
# 通用 iOS App 真机构建脚本（必须在 macOS + Xcode 上跑）。
#
# 前置：
#   brew install xcodegen ldid
#   Xcode Command Line Tools / 完整 Xcode，且 xcode-select 指向它
#
# 用法：
#   bash tools/build_ios.sh                 # 生成工程 + Release 构建 + 打 TrollStore IPA
#   bash tools/build_ios.sh --generate-only # 只生成 .xcodeproj 供 Xcode 打开
#   APP_NAME=MyApp bash tools/build_ios.sh  # 覆盖 App 名（默认从 ios/project.yml 的 name 读）
#
# 说明：TrollStore 走 CoreTrust 绕过，不需要开发者证书；IPA 里放的是未签名/ad-hoc
# 签名的 .app，安装时由 TrollStore 处理。entitlements 按项目需要配置
# （常见 platform-application + no-sandbox 用于脱沙盒）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT/ios"
# App 名优先取环境变量，其次取 ios/project.yml 的 name 字段，最后回退 App。
APP_NAME="${APP_NAME:-$(sed -n 's/^name:[[:space:]]*//p' "$IOS_DIR/project.yml" 2>/dev/null | head -1)}"
APP_NAME="${APP_NAME:-App}"
BUILD_DIR="$ROOT/build/ios"
ARCHIVE="$BUILD_DIR/${APP_NAME}.xcarchive"
APP="$ARCHIVE/Products/Applications/${APP_NAME}.app"
IPA="$BUILD_DIR/${APP_NAME}.trollstore.ipa"

command -v xcodegen >/dev/null 2>&1 || { echo "缺少 xcodegen: brew install xcodegen" >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "缺少 xcodebuild，请先安装 Xcode" >&2; exit 1; }

mkdir -p "$BUILD_DIR"
cd "$IOS_DIR"
echo "==> xcodegen generate"
# --project 期望的是「生成到哪个目录」，不是 .xcodeproj 文件名；spec 在 ios/ 下，
# 默认就会生成 ios/${APP_NAME}.xcodeproj（名字来自 project.yml 的 name）。
xcodegen generate --spec project.yml
test -d ${APP_NAME}.xcodeproj || { echo "xcodegen 未生成工程（检查 ios/project.yml 的 name）" >&2; exit 1; }

if [[ "${1:-}" == "--generate-only" ]]; then
  echo "已生成: $IOS_DIR/${APP_NAME}.xcodeproj"
  exit 0
fi

echo "==> xcodebuild archive (Release / iphoneos / 不签名)"
xcodebuild \
  -project ${APP_NAME}.xcodeproj \
  -scheme ${APP_NAME} \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  archive

test -d "$APP" || { echo "构建产物缺失: $APP" >&2; exit 1; }

echo "==> entitlements / ad-hoc 预签（codesign 优先）"
# 根因教训（2026-12-16）：ldid 的 ad-hoc entitlement blob 在 TrollStore+RootHide
# 链路下运行时读不到（NFCError code=2 Missing required entitlement，会话秒死）。
# codesign 官方 ad-hoc 签名的 entitlements 通道最可靠：优先 codesign，ldid 兜底。
MAIN_BIN="$APP/NFCApp"
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - \
    --entitlements "$IOS_DIR/Resources/entitlements.plist" \
    --identifier com.wangfei.iosnfc.nfcapp \
    "$MAIN_BIN"
else
  echo "  未找到 codesign，回退 ldid"
  ldid -S"$IOS_DIR/Resources/entitlements.plist" "$MAIN_BIN"
fi

echo "==> 校验 entitlements 已进签名"
if command -v codesign >/dev/null 2>&1; then
  ENT_XML="$(codesign -d --entitlements - "$MAIN_BIN" 2>/dev/null || true)"
  printf '%s' "$ENT_XML" | python3 -c '
import plistlib, sys
raw = sys.stdin.read()
try:
    d = plistlib.loads(raw.encode())
except Exception as e:
    print("entitlement 读回解析失败:", e, file=sys.stderr)
    print(raw[:800], file=sys.stderr)
    sys.exit(1)
fmt = d.get("com.apple.developer.nfc.readersession.formats")
if not fmt or "TAG" not in fmt or "NDEF" not in fmt:
    print("entitlement 校验失败: formats =", fmt, file=sys.stderr)
    sys.exit(1)
print("  entitlement 校验 OK:", fmt)
' || { echo "entitlement 校验失败（详见上方读回内容）" >&2; exit 1; }
fi

echo "==> 写入最终 Info.plist"
# Xcode 15+ / XcodeGen 可能把自定义 plist 换成自动生成的版本，导致
# UIFileSharingEnabled（拖资源进 Documents）和 ATS 例外丢失。这里无条件用
# 项目内自包含的 plist 覆盖，并删掉指向旧 plist 哈希的资源签名目录；
# Mach-O 的 ad-hoc 签名不受影响，TrollStore 安装时会重新处理 bundle 签名。
cp "$IOS_DIR/Resources/Info.plist" "$APP/Info.plist"
rm -rf "$APP/_CodeSignature"

echo "==> 打包 IPA"
rm -rf "$BUILD_DIR/Payload" "$IPA"
mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP" "$BUILD_DIR/Payload/"
(cd "$BUILD_DIR" && zip -qry "$(basename "$IPA")" Payload)

echo "==> 校验 IPA 内 Info.plist 关键键"
python3 - "$IPA" <<'PY'
import plistlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    names = z.namelist()
    name = next(n for n in names if n.endswith(".app/Info.plist"))
    info = plistlib.loads(z.read(name))
    has_icon = any(n.endswith("Assets.car") or "AppIcon" in n for n in names)
missing = [k for k in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace")
           if info.get(k) is not True]
if "NSAppTransportSecurity" not in info:
    missing.append("NSAppTransportSecurity")
if info.get("CFBundleIconName") != "AppIcon":
    missing.append("CFBundleIconName")
if not has_icon:
    missing.append("Assets.car/AppIcon（图标资源未编进包）")
if missing:
    print("IPA 关键内容缺失:", missing, file=sys.stderr)
    sys.exit(1)
print("IPA 校验 OK: 文件共享 / ATS / 图标 / plist:", name)
PY

echo "==> 完成"
echo "IPA: $IPA"
shasum -a 256 "$IPA"
echo
echo "下一步：把 IPA 传到 TrollStore 支持的 iOS 设备，用 TrollStore 打开安装。"
