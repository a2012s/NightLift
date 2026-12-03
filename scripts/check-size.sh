#!/usr/bin/env bash
# 安装包体积检查（NFR-5.4.6）：Release 设备构建，首次安装包 < 80MB。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DESTINATION="${SIZE_DESTINATION:-generic/platform=iOS}"
DERIVED="${SIZE_DERIVED_DATA:-$ROOT/.build/size-check}"
BUDGET_MB="${SIZE_BUDGET_MB:-80}"

echo "==> Release 构建设备产物（不签名）"
rm -rf "$DERIVED"
xcodebuild -project NightLift.xcodeproj -scheme NightLift \
    -configuration Release -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build

APP="$DERIVED/Build/Products/Release-iphoneos/NightLift.app"
if [[ ! -d "$APP" ]]; then
    echo "未找到构建产物：$APP" >&2
    exit 1
fi

SIZE_KB="$(du -sk "$APP" | awk '{print $1}')"
SIZE_MB="$(awk -v kb="$SIZE_KB" 'BEGIN { printf "%.2f", kb / 1024 }')"

echo "安装包体积：${SIZE_MB} MB（预算 ${BUDGET_MB} MB）"
echo "占用最大的 5 项："
du -sk "$APP"/* 2>/dev/null | sort -rn | head -5

if (( SIZE_KB > BUDGET_MB * 1024 )); then
    echo "安装包体积超出预算：${SIZE_MB} MB > ${BUDGET_MB} MB" >&2
    exit 1
fi

echo "体积检查通过"
