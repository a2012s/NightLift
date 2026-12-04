#!/usr/bin/env bash
# 本地可跑的 CI 主流程（NFR-5.3.6）：生成工程 → 构建 → Core/Render 单测
# → 静态分析 → 依赖登记校验 → 安装包体积检查。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# 按机型名指定模拟器：xcodebuild 会自行解析当前可用的实例与 runtime，
# 避免绑定到 simctl 标记可用、但 Xcode 解析不到的僵尸设备 udid（exit 70）。
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
PROJECT="NightLift.xcodeproj"
SCHEME="NightLift"

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "缺少 xcodegen，请先安装：brew install xcodegen" >&2
    exit 127
fi

echo "==> 生成工程"
xcodegen generate

echo "==> 构建（${DESTINATION}）"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -destination "$DESTINATION" CODE_SIGNING_ALLOWED=NO build

for package in Core Render; do
    echo "==> $package 单测"
    (
        cd "NightLift/Packages/$package"
        xcodebuild test -scheme "$package" \
            -destination "$DESTINATION" CODE_SIGNING_ALLOWED=NO
    )
done

echo "==> 静态分析"
"$ROOT/scripts/lint.sh"

echo "==> 依赖登记校验"
"$ROOT/scripts/check-dependencies.sh"

if [[ "${SKIP_SIZE:-0}" == "1" ]]; then
    echo "==> 跳过安装包体积检查（SKIP_SIZE=1）"
else
    echo "==> 安装包体积检查"
    "$ROOT/scripts/check-size.sh"
fi

echo "本地 CI 全部通过"
