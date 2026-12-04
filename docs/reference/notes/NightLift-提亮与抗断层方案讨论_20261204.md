---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 52d7cbed3339caa07e492f0e7eefab0d_9b595cbdefd911f1961f525400f8a581
    ReservedCode1: zSYuixbsKwYa2cqyHnz1xdlV2FFxUYAXH7Ef/DJvV2sFcGKY23R7WnJ3pzNbkSdnyIydNn+vYm3emkLxGH3O2Ovkc5wWGIXE49FCOPUMJsqou85vwe7MsBRi+aBlrmK/moQ3Rn3rQyL03mfRcjViC6uzT3rfkRu423zuMgxX37vyAtCXkssuXHHBzpA=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 52d7cbed3339caa07e492f0e7eefab0d_9b595cbdefd911f1961f525400f8a581
    ReservedCode2: zSYuixbsKwYa2cqyHnz1xdlV2FFxUYAXH7Ef/DJvV2sFcGKY23R7WnJ3pzNbkSdnyIydNn+vYm3emkLxGH3O2Ovkc5wWGIXE49FCOPUMJsqou85vwe7MsBRi+aBlrmK/moQ3Rn3rQyL03mfRcjViC6uzT3rfkRu423zuMgxX37vyAtCXkssuXHHBzpA=
---

# NightLift 成片「不亮 / 色彩断层 / 暗场景不如原生且更慢」分析与改造方案（讨论稿）

- 日期：2026-12-04
- 性质：**只讨论，不改代码**。本文所有结论基于对现有源码的只读核对。
- 范围：拍摄链路（采集 → 对齐 → 融合 → 增强 → 编码），不含已有照片滤镜链路。

---

## 1. 症状拆解

用户反馈可拆为四个独立症状，分别落在链路的不同段，不能当成一个问题处理：

| 症状 | 直接观感 | 主要落点 |
|---|---|---|
| 不亮 | 整张发灰、暗部糊成一团、提不起亮度 | 曝光策略 + 影调映射缺环 |
| 色彩断层 | 暗部渐变出现色块/环带、天空渐变分层 | 最终平底钳制 + 8 位量化 + 抖动阈值不足 |
| 暗场景不如原生 | 噪点重、细节糊、动态范围窄 | 总光子量不足导致的 ISO 顶上 |
| 比原生慢 | 按下快门到出图明显更久 | 24MP 逐帧 photo output + 全尺寸多 pass |

---

## 2. 根因诊断（带代码证据）

### R1｜影调映射缺环：`CIColorClamp[0,1]` 出现在 tone mapping 之前

`Render/Sources/Render/Output/OutputService.swift` 的 `makeCGImage` 链路第一步就是：

```
CIColorClamp[0,1]  →  applyEnhancement  →  CIGammaAdjust(1/2.2)  →  ...
```

融合结果是**线性光**，HDR 信息本来就在 1.0 以上。第一步的 `CIColorClamp[0,1]` 把所有 >1 的高光余量**先烧掉**，之后才在 [0,1] 区间里用 gamma + 曲线做影调。

后果：没有可用的「高光肩部」去换取暗部提亮。想让画面变亮，只能整体抬 gamma 或抬曲线中低频 → 高光立刻糊死发白；不抬就一片灰。**这是"不亮"的结构性根因，不是参数没调好。**

正确顺序应当是：线性 HDR → 全局 shoulder（保留 >1 的滚降）→ 局部提亮 → sRGB 编码 → 量化。

### R2｜最终钳制是"平底 + 平顶"双重压平，直接制造断层

同文件最终钳制段：

```
ceiling   = (highlightCeilingLevel - outputEncodingHeadroomLevels) / 255 = (250 - 6)/255 = 244/255
blackFloor = blackLiftLevels / 255 = 7/255
CIColorClamp[blackFloor, ceiling]
```

- **平底 7/255**：所有 ≤7 级的像素被压成同一个值 7。0–7 这一段本来只是"黑位抬升"的意图，实现成硬钳制后，暗部所有层次塌成一块同色——这正是"暗部色彩断层/死黑块"。
- **平顶 244/255**：所有 >244 级压成 244，高光同样被平掉。250 − 6 的 6 级编码余量是为 JPEG 4:2:0 过冲留的，实际过冲通常 ±2 级，余量偏大。
- 结果是有效范围只剩 7–244（238 级），两端还被平压。8 位量化再切一刀。

注意：抖动（`OrderedDither`）放在这层钳制**之后**是对的（之前讨论已确认），但抖动只能打散「已存在的台阶」，**无法恢复被平底钳制抹掉的梯度**。

### R3｜曝光侧：总光子量系统性不足 2–3 EV

`Core/Sources/Core/Camera/ExposurePlanBuilder.swift` 的曝光策略：

- 手持快门天花板 = `min(1/8 s, 3 / 等效焦距)`；稳定态才 0.5 s。
  - 1× 主摄（≈24mm）→ `3/24 = 0.125s` 恰好落到 1/8 上限
  - 0.5×（≈13mm）→ 上限 1/8，安全因子算不出更长的值
  - 2× 数字裁切（≈48mm）→ `3/48 ≈ 1/16 s`
- 每帧再额外欠曝 `perFrameUnderexposureMarginEV = 0.3`，靠多帧累加补回。
- 帧数上限：24MP 16 帧、12MP 32 帧。
- 24MP 必须走 photo output，每帧要等完整快门结束 + ISP 全管线落盘。

对照原生夜景：单帧可到 1/4–1s（OIS + 多帧对齐容忍位移），总累积曝光常在 1–3 s 量级。我们上限 1/8 s、帧数又受 photo output 吞吐限制，**总光子量差 2–3 EV**，只能靠 ISO 顶上去，于是噪点重 → 降噪档位拉满（1 帧 2.5× / 2–3 帧 1.8×）→ 细节被抹平。这是"暗场景不如原生"的直接原因。

### R4｜8 位输出 + 4×4 Bayer 抖动阈值不足

`OrderedDither` 用 4×4 Bayer，只有 16 个离散阈值，抖动峰值 ±0.5 个 8 位步长。理论上限：输入值落在级边界 1/16 内时窗口必然单码值，故「4×4 窗口内出现 ≥2 种码值」的占比上限约 93.75%（此前已论证，不能定 95% 验收）。

对平滑天空渐变够用，但对被 R2 压平后的暗部过渡**不够**——那里本来就是低梯度区，16 阈值打不散。

### R5｜速度：24MP 逐帧 photo output + 全尺寸多 pass

`makeCGImage` 共约 9 个独立 pass：clamp → enhancement → gamma → FilterStage → vibrance → sharpen → vignette → clamp → dither，每个 pass 在 24MP 上都是一次全尺寸读写。加上：
- 采集：16 帧 ×（1/8 s 快门 + photo output 转换/落盘），光采集就 ≥2 s；
- 处理超时预算 24MP：`6.0 + 0.60 × 帧数`，16 帧 = 15.6 s，预算本身已默认慢；
- JPEG 0.9 编码同步发生在保存路径上。

而原生是 video 流 1/30 s 间隔连续取帧，单帧开销远小于 photo output，同样时间内能吃到更多帧。

---

## 3. 改造方案（分层，P0 不改架构）

### P0｜参数与钳制形态修正（1–2 天，收益最大/风险最低）

| 改动 | 现值 | 建议 | 预期收益 |
|---|---|---|---|
| 最终下限由"硬钳制"改"软膝" | `blackFloor = 7/255` 平底 | 用 smoothstep/曲线在 0–12 级做软过渡，真正的抬黑交给曲线 | 直接消除暗部平色块（断层主因） |
| 抬黑幅度 | 7 级 | 2–3 级（配合软膝） | 保留暗部梯度 |
| 编码余量 | 6 级（ceiling 244） | 2 级（ceiling 248） | 高光不再被平掉 6 级 |
| 手持快门天花板 | `min(1/8, 3/f)` | `min(1/4, 2/f)`；稳定态 1 s | +1 EV |
| 每帧欠曝余量 | 固定 0.3 EV | 按场景高光占比自适应：暗场景 0，高光饱和才 0.3–0.7 | 暗场景 +0.3 EV，且不牺牲真高光 |
| 24MP 帧数上限 | 16 | 24（配合快门放宽后的时长预算） | 信噪比 +0.5 EV 等效 |

> 「稳定态」建议用陀螺/加速度计方差（CMMotionManager）实时判定，而不是用户手动切换模式。原生就是靠这个把快门放到 1 s。

### P1｜补上真正的 HDR 影调层（架构改动，核心）

1. **把 tone mapping 移到第一层 clamp 之前**：累加结果保持线性 HDR，先做全局 shoulder（filmic / AgX 类曲线，高光滚降到 1.0 以内而不是硬裁），再做局部提亮，最后 sRGB 编码。这一步做完，"变亮"才不需要牺牲高光。
2. **局部提亮三选一**（按实现成本从低到高）：
   - **曝光融合（Mertens）**：对同一场景的多帧分别用不同虚拟曝光做权重融合（权重 = 对比度 + 饱和度 + 曝光良好度），拉普拉斯金字塔合成。无需相机响应标定，可直接移植 Metal；对"暗部提亮不产生光晕"效果稳。
   - **局部拉普拉斯滤波**（Paris/Hasinoff/Kautz 2011）：边缘保持的局部对比调整，可以只抬暗部细节而不动边缘。质量最好，成本中等。
   - **双边网格 / learned local tone mapping**（HDRNet 路线）：把 IU（低分辨率仿射系数）+ 全分辨率引导图切片，实时性最好，但要训练或转换模型，工程量最大。
3. **精度贯穿**：融合累加器（rgba16Float）→ 影调 → 编码前唯一的量化点。避免任何中间 8 位往返。
4. **输出格式**：优先 HEIF 10-bit（iOS 系统原生支持，暗部断层问题可降一个量级）；JPEG 8 位保留作为兼容档，抖动升级为 blue-noise。

### P2｜抗断层与性能

- **抖动升级**：4×4 Bayer（16 阈值）→ void-and-cluster 生成的 64×64 blue-noise tile（4096 阈值），瓦片平铺、零全尺寸缓冲。libplacebo 的 `dithering=blue` 就是这条路线，其生成脚本可直接借鉴算法流程。
- **采集改流**：24MP 场景改用 video 数据的 4K 流做对齐与多帧累积，photo output 只在必要时取一张全分辨率参考帧（或直接接受 12MP→超分）。这是"更快"的主杠杆。
- **对齐降分辨率**：对齐与权重在 1/2 或 1/4 分辨率算，只对最终累积结果做一次全分辨率 warp。
- **pass 合并**：vibrance / sharpen / vignette / clamp / dither 在 Metal compute 里合并为 1–2 个 pass；`OrderedDither` 的 CIColorKernel 运行时编译结果要缓存（同一 kernel 只编译一次）。
- **编码异步**：HEIF/JPEG 编码移出保存等待路径，先出预览再落盘。

---

## 4. 开源项目参考表

> 许可一栏中「已核实」为历史上实际拉取仓库确认过的；「待核实」表示本项目尚未逐一核对 LICENSE 文件，借鉴前必须先看。

| 项目 | 许可 | 可借鉴点 | 借鉴边界 |
|---|---|---|---|
| Hasinoff et al. 2016《Burst photography for HDR and low-light imaging on mobile cameras》(ACM TOG 35(6):192) | 论文，无官方开源代码 | **最贴合本项目的算法骨架**：① 不做曝光包围（bracket），改用**恒定曝光的短曝光帧**，曝光设低以避免高光溢出，对齐更稳健；② 分层由粗到细的对齐（粗层 1/32 分辨率）容许手持位移；③ 合并后得到干净暗部 + 高位深，再交给标准 HDR tone mapping；④ 用维纳滤波在频域做合并权重 | 只能参照论文实现，无代码可抄 |
| hdr-plus-swift | **GPL-3.0（只读禁复制）** | 上述 HDR+ 的 Swift 移植，读结构、读对齐与合并的工程组织方式 | 严禁复制任何代码；只能作为阅读材料 |
| OpenCV `photo` 模块（HDR） | Apache-2.0（4.5 起；此前 BSD-3） | `AlignMTB`（中值阈值位图对齐）、`MergeMertens`（无 CRF 标定的曝光融合，权重 = contrast + saturation + well-exposedness，拉普拉斯金字塔合成）、`TonemapDrago` / `TonemapDurand` / `TonemapReinhard` | C++ 不能直接上 iOS，但算法与参数可以直接移植到 Metal 或 Core Image |
| libplacebo | LGPL-2.1 | ① **blue-noise 抖动**（void-and-cluster 生成 + 瓦片采样）；② 高质量 tone mapping 曲线族（hable / mobius / reinhard）与色域映射策略 | LGPL：链接方式需评估，**只借鉴算法与生成流程**，不静态链接 |
| Local Laplacian Filters（Paris, Hasinoff, Kautz, SIGGRAPH 2011） | 论文 + 存在 PyTorch 复现（如 `vectorlaplace`，**许可待核实**） | 边缘保持的局部对比/局部提亮，用金字塔逐层设定不同边缘阈值，避免光晕 | 复现仓库许可未核实，勿直接搬代码 |
| HDRNet（`mgharbi/hdrnet`，SIGGRAPH 2017 Deep Bilateral Learning） | **待核实**（研究用途倾向） | 双边网格 + 低分辨率仿射系数 + 全分辨率引导图切片的实时局部影调；若要上端侧需转 Core ML | 许可未核实；训练数据与算力成本高，作为 P1 备选而非首选 |
| Prism | MIT（已核实） | 相机采集与多帧合成的工程结构、`gainEV` / `targetKey` 等曝光键值设计 | 可直接借鉴，但**数值不可照搬**（其曝光体系与本项目叠加后会重复补偿） |
| Firmament | MIT（已核实） | 峰值对焦、直方图与采集回调组织 | 同上 |
| long-exposures | MIT（已核实） | 长曝光累积的加法累加与归一化思路 | 同上 |
| Apple 系统能力 | 系统 API | `CIExposureAdjust` + `CIToneCurve` + `CIColorCubeWithColorSpace` 可拼出全局影调；HEIF 10-bit 编码路径 | 无内置局部 tone mapping，局部需自己写 |

**结论**：算法骨架照 Hasinoff 2016；曝光融合先落 Mertens（OpenCV 思路，许可最干净）；局部提亮优先局部拉普拉斯；抖动换 blue-noise（libplacebo 思路）；HDRNet 只作远期备选。GPL 的 hdr-plus-swift 只读不抄。

---

## 5. 验收指标（怎么证明"改好了"）

改造前必须先建基线，否则无法判断收益。建议四组：

| 维度 | 指标 | 采集方式 |
|---|---|---|
| 亮度 | 成片中位亮度（LV）、18% 灰卡落点、相对原生相机的 EV 差 | 固定场景三脚架 + 灰卡，本机与原生同机位各拍一组 |
| 动态范围 | 高光可再生级数（>250 级像素占比）、暗部可分辨级数（0–20 级内的阶梯可分辨数） | 用灰阶阶梯靶 + 现有 `clippedRatio` 工具扩展 |
| 断层 | 暗部线性斜坡的相邻差分分布、4×4/8×8 窗口码值多样性、色度通道独立断层计数 | 现有斜坡合成脚本，注意斜坡每级需 ≥32 px 且加 +0.37 级非整数偏移，否则假阴性 |
| 速度 | 按下快门 → 出图耗时（分采集/对齐/融合/渲染/编码五段埋点） | 与原生相机同场景同机位对比 |

指标评估注意（此前踩过）：亮度差异会压低相对饱和度、降噪强度会压低相邻细节差分，两者都是混杂变量。画质对比必须换成 MTF50 与亮度归一化色度，否则结论不可信。

---

## 6. 待决策清单（讨论用）

1. 输出格式是否允许从 JPEG 8 位迁到 HEIF 10-bit？（断层收益最大的一步，但涉及保存格式策略与外部兼容）
2. 暗场景能否接受快门放宽到 1/4–1/2 s、帧数到 24？（+1~1.5 EV，代价是手持成片率与总时长）
3. 局部提亮走曝光融合（快、稳、许可干净）还是局部拉普拉斯（质量最好、实现更重）？
4. 24MP 是否愿意降级到 12MP + 超分换取速度？
5. 是否引入运动检测自动放宽快门（原生夜景的关键机制），还是保持手动模式切换？

---

## 7. 与既有 P0/P1 整改的关系

- 前一轮已修：影调配方五条（TR-3.5.24~28）、有序抖动插入位置（钳制之后、量化之前）、三路像素统计脚本。
- 本轮新增结论：**抖动位置对但底座错了** —— 平底钳制造成的梯度丢失不是抖动层面能救的，必须先改钳制形态（P0 第 1、2 条）与影调层（P1 第 1 条）。
- 因此建议顺序：P0 参数修正 → 建基线 → P1 影调层 → P2 抖动升级与采集提速。

---

## 8. 追加（用户实拍成片反馈）：滤镜阶段三处 `CISubtractBlendMode` 方向反了

用户提供的实拍成片：夜景街道，整体严重发灰、饱和度极低、暗部死黑无层次、高光被压平。配方参数本身温和（clarity 0.22 / hueSat 0.28 / vignette 0.35 / keepDetail 0.72），**不足以产生这种效果——问题在实现，不在配方强度。**

### 实测事实（本机 CoreImage 探针，非推断）

| 调用 | 输入 | 输出 R |
|---|---|---|
| `CISubtractBlendMode`, background = 0.2 | source = 0.8 | **0**（负值被钳） |
| `CISubtractBlendMode`, background = 0.8 | source = 0.2 | **153**（= 0.8 − 0.2） |

结论：`CISubtractBlendMode` 语义是 **background − source**，且**结果钳制到 [0,1]，负值归 0**。写法的直觉（source − background）与实际相反。

### 三处受影响点与实际效果

| 位置 | 意图 | 实际计算 | 实际观感 |
|---|---|---|---|
| `LandscapeFilterStage.clarity` | `detail = image − base`（USM 锐化） | `base − image`，且负值归 0 | detail 恒 ≥ 0，只能单向抬亮 → **发灰、蒙层**，反差消失 |
| `FilterMath.blend` | `original + (target − original) × mask` | `original − target`，负值归 0 | 掩码区被**减**而不是加 → 色相分离饱和变成压色、压暗 → **饱和度崩、白平衡失衡** |
| `PortraitFilterStage.smoothed` | `smoothed = base + keep × (image − base)`，`keep=1` 应等于原图 | `base + keep × (base − image)` | 越磨**越亮**并出光晕；`keep=1` 时得 `2×base − image`，与原图不等 |

三者叠加 → 全图单向抬亮撞上 ceiling 244 平顶、掩码区又被反相压暗 → 同时出现「发灰 + 高光平 + 暗部死黑 + 饱和低」。

### 修正方向（讨论，未动代码）

1. 三个 detail 一律改用 `CIColorMatrix` 求差（`image×1 + base×(−1)`，bias 0）：双极性保留、alpha 不被削、无隐藏钳制。`blend` 同理。
2. 加"符号自检"单测：`keepDetail = 1` 时输出必须与原图逐像素等价（当前必然失败），外加纯色 0.8/0.2 断言 detail 的正负号。这比黄金图对比更能锁死方向。
3. clarity 只作用亮度通道，RGB 逐通道做会把彩色边缘做出彩边。
4. 每个 stage 单独 no-op 回归出图，逐个开关验证；整条链路一起看分不清是谁坏的。

### 8.1 落地记录（已改代码，Render 包 25 tests 全绿）

**方案修正**：`CIColorMatrix + CIAdditionCompositing` 这条路走不通——探针实测 `(a−b)` 后 alpha 被加成 2，而 `CIColorMatrix` 在 unpremultiplied 空间工作，之后再取 alpha=1 等于把 RGB 除以 2（0.6 → 0.3，成片会整体压暗一半）。

| 探针链路 | 输出 R |
|---|---|
| `a×1 + b×(−1)`（不收回 alpha） | 153 ✓ |
| 上一步再 `restoreAlpha` | **77**（被 2 除） |
| 上一步再加回 `b` | 128（应为 204） |

最终实现改走 `CIColorKernel`（运行时编译，与本包 `SkinMaskKernel` 同一套路），输入输出都是 unpremultiplied、alpha 显式写 1，clamp 与 alpha 两类坑一起消失：

- `FilterMath.amplifyDetail(local:base:gain:)` → `local + (local − base) × gain`
  - clarity：`gain = clarityAmount`（正，放大反差）
  - 磨皮：`gain = keepDetail − 1`（`keep=1` 恒等，`keep=0` 退化为纯 base）
- `FilterMath.blend(original:target:mask:extent:)` → `original + (target − original) × mask`（kernel 内 clamp mask 到 [0,1]）

删除 `FilterMath.diff` / `restoreAlpha`（连同 alpha 累积坑一起清掉），`linearGain`、`longEdge` 保留。

**新增自检测试** `Render/Tests/RenderTests/FilterMathTests.swift`（6 条）
1. `amplifyDetail` 正负两向定值（0.5/0.4→153、0.4/0.5→77，钳制实现会得 102）
2. `gain = 0` 逐像素恒等
3. 磨皮两端：`keep=1` 等于原图、`keep=0` 等于 base
4. `mask=1` 等于 target、`mask=0` 等于 original
5. clarity 端到端：均值不变（±0.01）、反差上升
6. `clarityAmount = 0` 恒等

**已知副作用**：本机无 Metal Toolchain，kernel 运行时编译，首个调用它的测试耗时 164 s（之后同进程复用为毫秒级）。真机首帧预览可能有一次可感知延迟，需要预热或迁到离线 metallib。

**验证**：`xcodebuild test -scheme Render -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:RenderTests` → 25 tests / 0 failures（原 14 + 新 6 + CompositionService 5）。

> 与第 2 节的「不亮/断层」是两个独立问题：影调团是架构缺失，滤镜团是纯实现 bug。两者都会让成片变灰，但只修其中一个仍不合格。
*（内容由AI生成，仅供参考）*
