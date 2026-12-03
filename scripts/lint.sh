#!/usr/bin/env bash
# 静态分析门禁（NFR-5.3.6）：swiftlint 读取仓库根目录的 .swiftlint.yml。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v swiftlint >/dev/null 2>&1; then
    echo "缺少 swiftlint，请先安装：brew install swiftlint" >&2
    exit 127
fi

swiftlint lint --quiet --strict
echo "swiftlint 通过"
