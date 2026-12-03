#!/usr/bin/env bash
# 依赖登记校验（NFR-5.4.6）：禁止未登记的远程 SPM 依赖，校验本地包路径，
# 并确认 docs/DEPENDENCIES.md 覆盖全部内部包与许可红线。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

REGISTRY="docs/DEPENDENCIES.md"
status=0

echo "==> 检查远程 SPM 依赖"
REMOTE="$(grep -RInE '\.package\(\s*(url|name)\s*:' --include='Package.swift' NightLift/Packages || true)"
if [[ -n "$REMOTE" ]]; then
    echo "$REMOTE" >&2
    echo "发现远程 SPM 依赖：请先在 $REGISTRY 登记 License / 隐私清单 / 体积，再更新本脚本。" >&2
    status=1
fi

echo "==> 校验本地包路径"
while IFS= read -r file; do
    dir="$(dirname "$file")"
    while IFS= read -r path; do
        if [[ ! -d "$dir/$path" ]]; then
            echo "依赖路径不存在：$file -> $path" >&2
            status=1
        fi
    done < <(grep -oE '\.package\(path: "[^"]+"' "$file" | sed -E 's/.*"([^"]+)".*/\1/')
done < <(find NightLift/Packages -name Package.swift)

echo "==> 检查依赖锁文件"
while IFS= read -r resolved; do
    if grep -qE 'https?://' "$resolved"; then
        echo "发现远程依赖锁文件：$resolved" >&2
        status=1
    fi
done < <(find . -name Package.resolved -not -path '*/.build/*' -not -path '*/.swiftpm/*')

echo "==> 校验依赖登记表"
if [[ ! -f "$REGISTRY" ]]; then
    echo "缺少依赖登记表：$REGISTRY" >&2
    status=1
else
    for package in Core Capture Render App; do
        if ! grep -q "^| $package |" "$REGISTRY"; then
            echo "依赖登记表缺少本地包：$package" >&2
            status=1
        fi
    done
    if ! grep -q 'GPL-3.0' "$REGISTRY"; then
        echo "依赖登记表缺少许可红线（GPL-3.0）说明" >&2
        status=1
    fi
fi

if [[ $status -ne 0 ]]; then
    exit 1
fi
echo "依赖校验通过：仅本地 SPM 包，无远程依赖"
