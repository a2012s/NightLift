#!/usr/bin/env python3
"""三路像素统计（原生相机 / GCam / NightLift），口径严格对齐调研文档 v2 §0.3。

用法：
    # 三路对比（每路可给多张，取中位数）
    python3 scripts/three-way-stats.py \
        --native shot_native_1.jpg shot_native_2.jpg \
        --gcam   gcam_1.jpg \
        --nightlift nl_1.jpg nl_2.jpg

    # 只跑 A8（抖动空间一致性合成判据），不依赖真机素材
    python3 scripts/three-way-stats.py --ramp

口径（改动这里必须同步文档 §0.3，否则与历史基线不可比）：
    1. sRGB 8 位 RGB，先按 EXIF Orientation 摆正
    2. 长边缩放至 1024（LANCZOS）
    3. Y = 0.299R + 0.587G + 0.114B
    4. sat = (max-min)/max，全图均值
    5. 细节 = 水平/垂直一阶差分绝对值均值的平均
    6. 暗部平滑区 = Y∈[8,60] 且 3×3 邻域 std<2（供 A7）
    7. 每路多张取中位数
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

LONG_EDGE = 1024
DARK_LEVEL = 20          # A3 暗部定义
WHITE_LEVEL = 250        # A4 死白定义
SMOOTH_RANGE = (8, 60)   # A7 暗部平滑区亮度区间
SMOOTH_STD = 2.0         # A7 平滑判据（3×3 std 上限）
BAYER4 = np.array([
    [0, 8, 2, 10],
    [12, 4, 14, 6],
    [3, 11, 1, 9],
    [15, 7, 13, 5],
], dtype=np.float32)


# ---------------------------------------------------------------- 读图与基础量

def load_rgb(path: Path) -> np.ndarray:
    """读为 sRGB 8 位 RGB float32 数组，已摆正、已缩放到长边 LONG_EDGE。"""
    with Image.open(path) as im:
        im = ImageOps.exif_transpose(im)
        im = im.convert("RGB")
        w, h = im.size
        scale = LONG_EDGE / max(w, h)
        if scale < 1.0:
            im = im.resize((max(1, round(w * scale)), max(1, round(h * scale))),
                           Image.LANCZOS)
        return np.asarray(im, dtype=np.float32)


def luma(rgb: np.ndarray) -> np.ndarray:
    return 0.299 * rgb[..., 0] + 0.587 * rgb[..., 1] + 0.114 * rgb[..., 2]


def saturation_mean(rgb: np.ndarray) -> float:
    mx = rgb.max(axis=2)
    mn = rgb.min(axis=2)
    sat = np.where(mx > 0, (mx - mn) / np.maximum(mx, 1e-6), 0.0)
    return float(sat.mean())


def detail_mean(y: np.ndarray) -> float:
    dx = np.abs(np.diff(y, axis=1)).mean()
    dy = np.abs(np.diff(y, axis=0)).mean()
    return float((dx + dy) / 2.0)


def box_std(y: np.ndarray, k: int = 3) -> np.ndarray:
    """3×3 邻域标准差（可分离积分实现，边界复制）。"""
    pad = k // 2
    yp = np.pad(y, pad, mode="edge")
    h, w = y.shape

    def win_sum(a: np.ndarray) -> np.ndarray:
        c = np.cumsum(np.cumsum(a, axis=0), axis=1)
        c = np.pad(c, ((1, 0), (1, 0)))
        return (c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k])

    s1 = win_sum(yp)
    s2 = win_sum(yp * yp)
    n = float(k * k)
    var = np.maximum(s2 / n - (s1 / n) ** 2, 0.0)
    return np.sqrt(var)[:h, :w]


def gap_ratio(y: np.ndarray) -> float:
    """A7：暗部平滑区亮度直方图的空洞比例。

    定义：在 [SMOOTH_RANGE] 区间内，处于两个非空 bin 之间的空 bin 数
    除以该区间总 bin 数。量化断层会让相邻码值整段消失，这个数随之升高。
    """
    lo, hi = SMOOTH_RANGE
    mask = (y >= lo) & (y <= hi) & (box_std(y) < SMOOTH_STD)
    if mask.sum() < 500:
        return float("nan")
    hist = np.bincount(y[mask].astype(np.int32).ravel(), minlength=256)
    seg = hist[lo:hi + 1] > 0
    idx = np.flatnonzero(seg)
    if idx.size < 2:
        return 1.0
    first, last = idx[0], idx[-1]
    span = last - first + 1
    filled = idx.size
    return float((span - filled) / span)


# ---------------------------------------------------------------- 单张统计

def stats_of(path: Path) -> dict:
    rgb = load_rgb(path)
    y = luma(rgb)
    return {
        "file": str(path),
        "size_sampled": [int(rgb.shape[1]), int(rgb.shape[0])],
        "mean": float(y.mean()),
        "std": float(y.std()),
        "dark_ratio": float((y < DARK_LEVEL).mean()),
        "white_ratio": float((y >= WHITE_LEVEL).mean()),
        "sat": saturation_mean(rgb),
        "detail": detail_mean(y),
        "gap_ratio": gap_ratio(y),
    }


KEYS = ["mean", "std", "dark_ratio", "white_ratio", "sat", "detail", "gap_ratio"]


def aggregate(paths: list[Path]) -> dict:
    rows = [stats_of(p) for p in paths]
    out = {"files": [r["file"] for r in rows], "per_file": rows}
    for k in KEYS:
        vals = np.array([r[k] for r in rows], dtype=np.float64)
        vals = vals[np.isfinite(vals)]
        out[k] = float(np.median(vals)) if vals.size else float("nan")
    return out


# ---------------------------------------------------------------- A8 合成判据

PX_PER_LEVEL = 32   # 每级码值占 32px：远大于 4×4 窗口，未抖动时窗口应落在单码值内


def ramp_a8(dither: bool) -> tuple[float, np.ndarray]:
    """线性 0→255 斜坡（8 位），可选 Bayer 抖动，返回窗口多样性与图像。

    斜坡必须足够宽：若每级只占 3~4px，未抖动时 4×4 窗口也会跨到相邻码值，
    A8 会把「自然阶梯」误判成「已抖动」，判据失去分辨力。故取 32px/级。
    """
    h, w = 256, 256 * PX_PER_LEVEL
    # 加 0.37 级偏移：斜坡若精确落在整数码值上，±0.5 步长抖动会被 round 全部
    # 吸回原值（窗口内看不到两种码值），判据假阴性。真实图像不会是整数级。
    base = np.linspace(0.0, 255.0, w, dtype=np.float32)[None, :] + 0.37
    base = np.repeat(base, h, axis=0)

    if dither:
        yy, xx = np.mgrid[0:h, 0:w]
        threshold = (BAYER4[yy % 4, xx % 4] + 0.5) / 16.0
        out = np.clip(base / 255.0 + (threshold - 0.5) / 255.0, 0.0, 1.0) * 255.0
    else:
        out = base
    q = np.round(out).astype(np.uint8)

    # 4×4 窗口内不同码值数 ≥2 的窗口占比
    win = q[: (h // 4) * 4, : (w // 4) * 4]
    win = win.reshape(h // 4, 4, w // 4, 4).transpose(0, 2, 1, 3).reshape(-1, 16)
    diversity = float((np.array([len(set(r.tolist())) for r in win]) >= 2).mean())
    return diversity, q


# ---------------------------------------------------------------- 报告

def fmt(v: float, pct: bool = False) -> str:
    if v is None or not np.isfinite(v):
        return "—"
    return f"{v * 100:.1f}%" if pct else f"{v:.2f}"


def ratio(nl: float, ref: float) -> float:
    if not np.isfinite(nl) or not np.isfinite(ref) or ref == 0:
        return float("nan")
    return nl / ref


def build_report(native: dict, gcam: dict | None, nl: dict) -> str:
    lines: list[str] = []
    lines.append("## 三路像素统计（口径：长边 1024 / sRGB / Y=0.299R+0.587G+0.114B）\n")
    header = "| 指标 | 原生 | " + ("GCam | " if gcam else "") + "NightLift |"
    lines.append(header)
    lines.append("|" + "---|" * (4 if gcam else 3))
    for label, key, pct in [
        ("平均亮度 mean", "mean", False),
        ("反差 std", "std", False),
        ("暗部 <20 占比", "dark_ratio", True),
        ("死白 ≥250 占比", "white_ratio", True),
        ("饱和度", "sat", True),
        ("相邻细节差分", "detail", False),
        ("暗部码值空洞率 (A7)", "gap_ratio", True),
    ]:
        row = f"| {label} | {fmt(native.get(key), pct)} | "
        if gcam:
            row += f"{fmt(gcam.get(key), pct)} | "
        row += f"{fmt(nl.get(key), pct)} |"
        lines.append(row)

    lines.append("\n## 验收判定（对原生基准的保持率）\n")
    lines.append("| # | 指标 | 实测 | v2 达标线 | 硬失败线 | 判定 |")
    lines.append("|---|---|---|---|---|---|")

    a1 = abs(nl["mean"] - native["mean"]) / native["mean"] if native["mean"] else float("nan")
    checks = [
        ("A1", "亮度偏移", a1, "≤8%", ">12%", (a1 <= 0.08, a1 > 0.12)),
        ("A2", "反差保持率", ratio(nl["std"], native["std"]), "≥0.85", "<0.75",
         (ratio(nl["std"], native["std"]) >= 0.85, ratio(nl["std"], native["std"]) < 0.75)),
        ("A3", "暗部保持率", ratio(nl["dark_ratio"], native["dark_ratio"]), "≥0.50", "<0.20",
         (ratio(nl["dark_ratio"], native["dark_ratio"]) >= 0.50,
          ratio(nl["dark_ratio"], native["dark_ratio"]) < 0.20)),
        ("A4", "死白占比", nl["white_ratio"], "≤0.5%", ">2%", (nl["white_ratio"] <= 0.005, nl["white_ratio"] > 0.02)),
        ("A5", "饱和度保持率", ratio(nl["sat"], native["sat"]), "≥0.70", "<0.55",
         (ratio(nl["sat"], native["sat"]) >= 0.70, ratio(nl["sat"], native["sat"]) < 0.55)),
        ("A6", "细节保持率", ratio(nl["detail"], native["detail"]), "≥0.85", "<0.75",
         (ratio(nl["detail"], native["detail"]) >= 0.85, ratio(nl["detail"], native["detail"]) < 0.75)),
        ("A7", "暗部码值空洞率", nl["gap_ratio"], "≤5%", ">12%",
         (nl["gap_ratio"] <= 0.05, nl["gap_ratio"] > 0.12)),
    ]
    for tag, name, val, ok_line, fail_line, (ok, fail) in checks:
        shown = fmt(val, tag in ("A1", "A4"))
        if not np.isfinite(val):
            verdict = "无法判定（样张不足）"
        else:
            verdict = "达标" if ok else ("硬失败" if fail else "临界")
        lines.append(f"| {tag} | {name} | {shown} | {ok_line} | {fail_line} | {verdict} |")
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(description="NightLift 三路像素统计（文档 v2 §0.3 口径）")
    ap.add_argument("--native", nargs="+", type=Path, help="原生相机样张")
    ap.add_argument("--gcam", nargs="*", type=Path, help="GCam 样张（可省略）")
    ap.add_argument("--nightlift", nargs="+", type=Path, help="NightLift 成片")
    ap.add_argument("--ramp", action="store_true", help="只跑 A8 合成斜坡判据")
    ap.add_argument("--json-out", type=Path, help="原始指标 JSON 输出路径")
    args = ap.parse_args()

    if args.ramp:
        off, _ = ramp_a8(dither=False)
        on, _ = ramp_a8(dither=True)
        print("## A8 抖动空间一致性（合成 8 位线性斜坡，长边 1024）\n")
        print(f"- 未抖动：{off * 100:.1f}%（应趋近 0，全为单码值窗口）")
        print(f"- 已抖动：{on * 100:.1f}%（v2 达标线 ≥93%，硬失败线 <80%）")
        print("- 理论上限 93.75%：4×4 Bayer 只有 16 个离散阈值，当输入值的小数部分落在"
              "级边界 1/16 区间内时，16 个阈值全部倒向同一侧，该窗口必然单码值。")
        print("- 故 A8 不能定 95%（不可达）；未抖动基线约 9.6% 来自跨级边界的窗口。")
        print(f"- 判定：{'达标' if on >= 0.93 else ('硬失败' if on < 0.80 else '临界')}")
        return 0

    if not args.native or not args.nightlift:
        ap.print_help()
        return 2

    for group in (args.native, args.gcam or [], args.nightlift):
        for p in group:
            if not p.exists():
                print(f"文件不存在：{p}", file=sys.stderr)
                return 1

    native = aggregate(args.native)
    gcam = aggregate(args.gcam) if args.gcam else None
    nl = aggregate(args.nightlift)

    print(build_report(native, gcam, nl))

    payload = {"native": native, "gcam": gcam, "nightlift": nl,
               "caliber": {"long_edge": LONG_EDGE, "dark_level": DARK_LEVEL,
                           "white_level": WHITE_LEVEL, "smooth_range": SMOOTH_RANGE}}
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"\n原始指标已写入：{args.json_out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
