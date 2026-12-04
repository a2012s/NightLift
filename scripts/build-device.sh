#!/usr/bin/env bash
# 真机打包 + 补签 + 校验一条龙。
#
# 背景：Debug 构建带出的两个桩动态库（NightLift.debug.dylib、__preview.dylib）
# 不参与 Xcode 自动 provisioning 签名，留在包里是「code object is not signed at all」，
# 真机 dyld 加载即拒，表现为点开闪退。本脚本在自动签名构建之后，按同一开发证书
# 把内嵌 dylib / framework 补齐签名，再重签主 App 并做深校验。
#
# 用法：
#   scripts/build-device.sh                  # 构建到 generic iOS，不安装
#   DEVICE_UDID=<DEVICE_UDID> scripts/build-device.sh --install
#
# 可选环境变量：
#   CONFIGURATION   Debug（默认）/ Release
#   DERIVED         自定义 DerivedData 路径
#   GENERATE=1      构建前先 xcodegen generate
#   INSTALL=1       构建校验后用 devicectl 安装到 DEVICE_UDID 指定的真机
#   CERT_HASH       覆盖自动选取的开发证书哈希
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="NightLift.xcodeproj"
SCHEME="NightLift"
BUNDLE_ID="com.nightlift.app"

CONFIGURATION="${CONFIGURATION:-Debug}"
DERIVED="${DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/NightLift-device}"
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        *) echo "未知参数：$arg" >&2; exit 2 ;;
    esac
done

cd "$ROOT"

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "缺少 xcodebuild，请安装 Xcode Command Line Tools" >&2
    exit 127
fi

if [[ "${GENERATE:-0}" == "1" ]]; then
    if ! command -v xcodegen >/dev/null 2>&1; then
        echo "缺少 xcodegen（GENERATE=1 需要）：brew install xcodegen" >&2
        exit 127
    fi
    echo "==> 生成工程"
    xcodegen generate
fi

# 目标设备：给了 udid 就按真机 destination，否则用 generic/platform=iOS 出 iphoneos 产物。
if [[ -n "${DEVICE_UDID:-}" ]]; then
    DESTINATION="id=${DEVICE_UDID}"
else
    DESTINATION="generic/platform=iOS"
fi

echo "==> 构建（${CONFIGURATION} / ${DESTINATION}）"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -destination "$DESTINATION" \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates \
    build

# 定位产物 App 与 entitlements（.xcent）。
PRODUCTS="$DERIVED/Build/Products/${CONFIGURATION}-iphoneos"
APP="$(find "$PRODUCTS" -maxdepth 2 -name "*.app" -type d | head -1)"
if [[ -z "${APP:-}" || ! -d "$APP" ]]; then
    echo "未找到 ${CONFIGURATION}-iphoneos 下的 .app 产物" >&2
    exit 1
fi

XCENT="$(find "$DERIVED/Build/Intermediates.noindex" -name "*.xcent" -type f | head -1)"
if [[ -z "${XCENT:-}" || ! -f "$XCENT" ]]; then
    echo "未找到 .xcent entitlements 文件，主 App 无法带权限重签" >&2
    exit 1
fi

# 选取开发证书：优先覆盖值，其次第一个 Apple Development 身份，最后任意有效身份。
if [[ -z "${CERT_HASH:-}" ]]; then
    CERT_HASH="$(security find-identity -v -p codesigning \
        | awk '/Apple Development/{print $2; exit}')"
    if [[ -z "$CERT_HASH" ]]; then
        CERT_HASH="$(security find-identity -v -p codesigning \
            | awk 'NR==2{print $2; exit}')"
    fi
fi
if [[ -z "${CERT_HASH:-}" ]]; then
    echo "钥匙串中没有可用的 codesigning 身份，请先在 Xcode 登录 Apple ID 生成开发证书" >&2
    exit 1
fi
echo "==> 签名证书：$CERT_HASH"

# 1) 先签所有内嵌动态库（dylib 与 framework 二进制），它们不参与自动签名。
while IFS= read -r dylib; do
    echo "==> 补签动态库：$(basename "$dylib")"
    codesign --force --sign "$CERT_HASH" \
        --timestamp=none --generate-entitlement-der --strip-disallowed-xattrs \
        "$dylib"
done < <(find "$APP" -type f -name "*.dylib")

while IFS= read -r fw; do
    fw_name="$(basename "$fw" .framework)"
    binary="$fw/$fw_name"
    if [[ -x "$binary" ]]; then
        echo "==> 补签 framework：$fw_name"
        codesign --force --sign "$CERT_HASH" \
            --timestamp=none --generate-entitlement-der --strip-disallowed-xattrs \
            "$binary"
    fi
done < <(find "$APP" -type d -name "*.framework")

# 2) 再重签主 App，带上 entitlements，更新嵌套签名链。
echo "==> 重签主 App"
codesign --force --sign "$CERT_HASH" \
    --entitlements "$XCENT" \
    --timestamp=none --generate-entitlement-der --strip-disallowed-xattrs \
    "$APP"

# 3) 深校验：主 App 与所有嵌套签名必须通过 Designated Requirement。
echo "==> 签名深校验"
codesign --verify --deep --strict --verbose=2 "$APP"

echo
echo "打包完成：$APP"
echo "Bundle：$BUNDLE_ID"

if [[ "$INSTALL" == "1" ]]; then
    if [[ -z "${DEVICE_UDID:-}" ]]; then
        echo "INSTALL=1 需要设置 DEVICE_UDID" >&2
        exit 1
    fi
    echo "==> 安装到 $DEVICE_UDID"
    xcrun devicectl device install app --device "$DEVICE_UDID" "$APP"
fi
