#!/usr/bin/env bash
# 静态分析门禁（NFR-5.3.6）：swiftlint 读取仓库根目录的 .swiftlint.yml。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v swiftlint >/dev/null 2>&1; then
    echo "缺少 swiftlint，请先安装：brew install swiftlint" >&2
    exit 127
fi

# 门禁只按 .swiftlint.yml 里的 error 阈值阻断；warning 仅提示、不阻断合并。
# 不用 --strict：那会把 warning 也当 error，与配置的两级阈值口径冲突。
swiftlint lint --quiet
echo "swiftlint 通过（无 error）"
