# NightLift 夜间迭代交接笔记 2026-12-05

> 状态：Core 147 单测全绿；真机构建 SUCCEEDED、签名深校验通过、已装机到 iPhone17（`<DEVICE_UDID>`）。
> 工作区改动仍未提交（沿用既有口径）。Render 模拟器单测因 bless service hub 故障跑不起来，本轮未跑 Render 回归，降噪改动按断言边界人工核算背书。

## 一、本轮关键纠错（纠正上一轮误判）

1. **阶段帧统计口径错误已纠正**
   `StageDumper.dump(buffer:isLinear:true)` 在落盘前已对线性帧做 `CIGammaAdjust(1/2.2)` 反 gamma 到 sRGB 显示域，再量化 8 位 PNG。
   上一轮脚本 `stage_stats2.py` 又对 half 阶段帧二次反 gamma，把合成帧人为压暗，造出「合成步掉暗」的假象。
   正确口径见 `/tmp/nl3stages/stage_stats3.py`：所有 PNG 直接按显示域读取，**不再二次反 gamma**。

2. **但合成掉暗在正确口径下仍然成立（证据为真）**，以最暗 run `20261205_014146`（ISO 7392，planned 18 / valid 3）为例：
   - reference：y_mean 0.123、p50 0.116、暗部(<0.10) 46.2%、nearblack 30%、sat 0.508
   - composited：y_mean **0.045**、p50 **0**、暗部 86.7%、nearblack **77.6%**、sat 0.176
   - 逐像素：ref 0.05~0.20 的中暗像素，92.4% 被压到 <0.05；composited 黑像素上 ref 中位 0.081（本来不是黑）。
   - 通道掉暗递进 R(0.128→0.064) > G(0.124→0.041) > B(0.102→0.021)，蓝最先塌，符合「线性域累加 + 半精度/低码位量化 + 反 gamma」的暗部压缩特征。

3. **降噪步去色去暖在正确口径下同样为真**（reduced 对比 composited，四个 run 一致）：
   - 231945：sat 0.248→0.106、warm(R−B) 0.064→0.019
   - 233518：sat 0.246→0.161、warm 0.086→0.041
   - 014146：sat 0.176→0.064、warm 0.043→0.006
   - 直接来源：`LightweightNoiseReducer.chromaMergeKernel`，暗部色度保留比 = `1 − darkAmount`；ISO3200 暗部 darkAmount=0.88 → 色度只留 12%。注意这些 stages 可能是二轮参数前拍的，待新片复验二轮参数是否已改善。

## 二、本轮已落地改动（低风险、Core 已验证）

1. **补全帧去向诊断**（`CapturePipeline.swift` dumpInfo）
   plan.json 新增 `frames` 段：`sourceMerged / sourceRejected / sourceSkipped / sourceRejections[曝光/元数据/捕获错误] / processingDropped / pipelineRejections[sharpness/alignment/zeroWeight/mismatch]`。
   下一轮真机拍摄后，凭这组计数可把 plannedFrames → validFrames 缺掉的帧定位到：采集回调层拒绝、背压丢弃、还是处理循环四道闸之一。

2. **修无脸人像误判**（`AppConfiguration.Filter.skinCoveragePortraitThreshold` 0.03 → 0.18）
   原 0.03 过低：暖木地板/棕色织物/粉袋等暖调杂物易越过 3% 被误判成人像，无人脸框时叠加磨皮/提亮/饱和。
   本案 run faceCount=0、skinCoverage=0.164 被误判 isPortrait=true；提至 0.18 后不再误判。测试未锁定旧阈值（`FilterPlannerTests` 仅覆盖 skin=0.01 非人像、forced portrait 分支）。

## 二·五、第三轮落地（2026-12-05 凌晨，已装机）

**新 run `20261205_020207` 帧数拆解（plan.json `frames` 段首次出数，信心 8/10）**：
planned 18 / valid 2；`sourceMerged 2`、`sourceRejected 4`（全 `exposure`）、`sourceSkipped 11`（背压）、`processingDropped 0`、`pipelineRejections {}` 空。
→ 处理四道闸（锐度/配准/失配/零权重）零拒帧，问题不在它们；两大原因：① 背压 `.bufferingNewest(0)` 无缓冲，处理循环同步阻塞（align+mismatch+GPU waitUntilCompleted），采集回调时流满即 dropped；② 暗光高 ISO（7392）设备实际快门/ISO 漂移，被旧容差拒掉。

### 本轮改动 1：放宽帧间曝光容差（`AppConfiguration.Exposure`）
- `frameShutterTolerance` 0.15 → **0.25**；`frameISOTolerance` 0.20 → **0.30**。
- 依据：多帧合成有逐通道归一化增益兜底，帧间小幅曝光差可拉齐；测试未锁定旧值（`FrameAcceptancePolicy.evaluate` 从配置读）。

### 本轮改动 2：背压缓冲 0 → 1（`FrameStreamController.swift` 两处 + `FrameSource.swift` 注释）
- 视频流与 PhotoFrameSource 的 `.bufferingNewest(0)` → `.bufferingNewest(1)`：缓存 1 帧吸收单帧处理抖动，不无限缓存、不阻塞回调。

### 本轮改动 3：放宽色度降噪强度，回补彩色（`AppConfiguration.Enhancement`）
- `chromaDenoiseAmount` 0.38 → **0.32**；`chromaDenoiseMaxAmount` 0.82 → **0.62**；`chromaDenoiseDarkAmountBoost` 0.06 → **0.16**；`chromaDenoiseDarkMaxAmount` 0.88 → **0.68**。
- 根因：合成→降噪步 sat 0.308→0.121、warm 0.025→0.001；色度被抹成近灰后，vibrance（已顶 0.30）与保守白平衡补不回已归零的色度，回补主战场在降色度降噪强度。
- **人工核算边界**（Render 测试未跑，背书待回归）：factor=(iso−100)/3100 clamp；amount=0.32+0.30·factor；dark=min(amount+0.16, 0.68)。

| ISO | factor | amount | darkAmount | 断言核对 |
|---|---|---|---|---|
| 100 | 0 | 0.32 | 0.48 | dark>amount ✓ |
| 1600 | 0.484 | 0.465 | 0.625 | 中调残留 0.535<0.6 ✓；暗部残留 0.375<0.4 ✓；暗部降幅>中调 ✓ |
| 3200 | 1 | 0.62 | 0.68 | amount≤1 ✓；dark>amount ✓；dark≤darkMax ✓ |

- `low.amount<high.amount` ✓；`darkChromaThreshold` 未动，仍 ∈(0.01,0.03) ✓。Render 测试只锁区间、不锁具体数值。

### 口径复核（排除伪掉暗）
`StageDumper` 对 `isLinear:true` 的阶段帧已先做 `CIGammaAdjust(1/2.2)` 反 gamma 到 sRGB 再落盘；reference 为显示域、composited/reduced 为反 gamma 后显示域，**口径一致**。reference→composited 的 p50 0.175→0.034、nearblk 22%→57% 是真掉暗，不是口径假象。Metal 累加区本轮未动（高风险 + 无 Render 护栏）。

## 三、未决项与下一轮取证顺序

### #71 有效帧不足（根因已定位，容差+缓冲改动已落地，待新片复验）
- 新 run 证实：`sourceSkipped 11`（背压，最大头）+ `sourceRejected 4`（exposure 容差）；处理闸零拒。
- 已落地：背压缓冲 0→1、快门容差 15%→25%、ISO 容差 20%→30%。
- **下一步**：新片后看 plan.json `frames` 里 skipped / exposure rejected 是否同步下降；若 skipped 仍高，说明同步处理耗时 > 帧间隔，需把 align/mismatch/GPU 等待从采集回调链路进一步解耦（更大改动，待评估）。

### #72 合成步掉暗（证据最硬，但未改 Metal——风险高且本机无法复现验证）
- 嫌疑方向：rgba16Float 累加器暗部动态范围、后续帧权重压过参考帧、gains 在线性域叠加、normalize 回退阈值 1e-6。
- **不要在拿到新阶段帧前盲改 `MetalCompositionService` 着色器**。Render 单测跑不起来，改了无法回归。
- 待 Render 模拟器服务恢复（或机器重启后）先跑通 Render 41 条，再在有单测护栏前提下动累加/归一化。

### #70/#74 降噪去色、暗部平台
- 三轮色度降噪参数（amount 0.32 / max 0.62 / darkBoost 0.16 / darkMax 0.68）已落地，待新片对照 `00a_composited` 与 `00b_reduced` 的 sat/warm 差值，确认中调彩色回补且暗部彩噪未反弹。
- 暗部平台依附于 #72：composited 先掉暗，输出层 anchor/blackFloor 在已掉暗帧上锚定，治标无效。先解决合成。

## 四、取诊断帧命令
```bash
xcrun devicectl device copy from --device <DEVICE_UDID> \
  --domain-type appDataContainer --domain-identifier com.nightlift.app \
  --source Library/Caches/NightLift/stages --destination <本地目录>
```
容器路径 `Library/Caches/NightLift/stages/<runID>/`：plan.json + 00_reference / 00a_composited / 00b_reduced / 01_gamma / 02_filtered / 03_clamped / 04_final。
runID = 拍摄开始时刻 `yyyyMMdd_HHmmss`，与成片文件名可能差几秒。

## 五、测试基线
- Core：`cd NightLift/Packages/Core && swift test`（147，本轮全绿）。
- Render：`cd NightLift/Packages/Render && xcodebuild test -scheme Render -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO`（41，本机 bless 故障未跑）。
- 打包：`DEVICE_UDID=<DEVICE_UDID> bash scripts/build-device.sh --install`。
