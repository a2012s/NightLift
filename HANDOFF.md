---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 52d7cbed3339caa07e492f0e7eefab0d_02cb8ce3eeff11f1961f525400f8a581
    ReservedCode1: yrjl8x0S2cIxbaKKkSxDFaps7GZ8MBJkITw2mWGJ+NzH6LhU+PS2ni/tY5kHthH+onAz4D8LZpWJ1mG6umMum/LIFMgiIaMMDEXBfay8eylqCqX89Ksk5fWOdbupJcbWtpyFm0rv5QOZY0Zk7UQM59TPVvSt1iDWb5Hqhhh4yWQbLxM+wykY0mL3UNc=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 52d7cbed3339caa07e492f0e7eefab0d_02cb8ce3eeff11f1961f525400f8a581
    ReservedCode2: yrjl8x0S2cIxbaKKkSxDFaps7GZ8MBJkITw2mWGJ+NzH6LhU+PS2ni/tY5kHthH+onAz4D8LZpWJ1mG6umMum/LIFMgiIaMMDEXBfay8eylqCqX89Ksk5fWOdbupJcbWtpyFm0rv5QOZY0Zk7UQM59TPVvSt1iDWb5Hqhhh4yWQbLxM+wykY0mL3UNc=
---

# NightLift 项目交接文档

> 用途：会话上下文受限时的接续入口。新会话第一句让 Agent 读本文件即可恢复全部上下文。
> 更新时间：2026-12-03（本次刷新：v1.2 → v1.3 真实状态对齐，补齐品牌资产、决策建议、本机工具链）
> **状态基线：PRD v1.3（1880 行）。凡本文件与 `docs/PRD-v1.3.md` 冲突，以 PRD 为准。**

## 一、项目基本信息

| 项 | 内容 |
|---|---|
| 项目名 | NightLift（夜景提亮相机） |
| 项目根目录 | `/Users/gugu/Downloads/codes/IP_apps/NightLift/` |
| 目标 | 晚上拍人拍景更亮的 iOS 相机 App |
| 技术路线 | 参考 Google Camera Night Sight，多帧短曝光合成 + 提亮降噪 |
| 平台 / 设备 | iOS 26+，iPhone 17 及同代后置双摄机型 |
| 明确不做 | 长曝光光轨、视频、社交分享、滤镜商城、前置镜头、RAW、手动对焦、直方图 |
| 默认输出 | JPEG（质量 0.9），默认 24MP |
| 镜头 | 主摄 1× / 超广角 0.5×；2× 为 1× 数字裁切，不切物理镜头 |
| 当前阶段 | 需求文档已到 v1.3，**尚未建 Xcode 工程**；Step 1 骨架已有 3 个源文件落盘（未组工程） |

## 二、已完成产物

### 文档

| 文件 | 绝对路径 | 说明 |
|---|---|---|
| 原始 PRD v1.0 | `docs/夜景提亮相机 App 完整产品开发需求（iOS _ iPho....md` | 用户提供的初版需求 |
| 评审报告 | `reports/夜景提亮相机App需求专业评审报告.md` | 识别 15 处缺失/模糊、3 项高风险假设、9 项技术风险 |
| PRD v1.1 | `docs/PRD-v1.1.md` | 1389 行，补齐评审意见 + 落地 6 项技术决策 |
| PRD v1.2 | `docs/PRD-v1.2.md` | 1760 行，修复 32 项缺陷（4 P0 / 13 P1 / 15 P2） |
| **PRD v1.3（当前基线）** | `docs/PRD-v1.3.md` | **1880 行**，补品牌视觉规范（5.5 节）+ 修正 3 项内部矛盾；含附录 A 参数速查表、附录 B 验收清单、第七节 16 个开发步骤 |
| 待决策项决策建议 | `docs/NightLift-待决策项决策建议.md` | D-1~D-5 逐项分析 + 建议 + 落地清单 |
| 参考算法要点 | `docs/reference/notes/NightLift-参考算法要点.md` | 8 个开源文件精读结论，372 行 |
| 参考算法要点初稿备份 | `docs/reference/notes/NightLift-参考算法要点_初稿备份_20261203.md` | 历史备份，不再更新 |

### 品牌资产（`assets/`）

| 文件 | 说明 |
|---|---|
| `assets/NightLift-logo.png` | **定稿主 Logo**，1536×1536；v1.3 品牌色即由此实测取色 |
| `logo-1-moon-beam.png` ~ `logo-5-aperture-wordmark.png` | 5 版候选（月光束 / 光圈星点 / 帧序 + 月 / 字标 N / 光圈 + 字标），已被定稿取代，仅存档 |

品牌色板（PRD 5.5.1，禁止进入成片管线，见 TR-5.5.1）：

| 角色 | HEX |
|---|---|
| 主色 深夜靛蓝 | `#161F3F` |
| 主色·深 午夜藏青 | `#0D132A` |
| 主色·浅 岩板蓝 | `#1A2247` |
| 强调 暖金 / 高光金 | `#EBB565` / `#F2C97C` |
| 前景 暖白 | `#FEFDFD` |
| 中性 雾灰 | `#8A8B9A` |
| 浅底 云白 / 浅底强调深金 | `#F5F6FA` / `#C98F3E` |

### 开源参考源码（`docs/reference/`）

| 项目 | License | 可否复制代码 |
|---|---|---|
| Prism | MIT | ✅ 可 |
| Firmament | MIT | ✅ 可 |
| long-exposures | MIT | ✅ 可 |
| hdr-plus-swift | **GPL-3.0** | ❌ **只读，禁止复制** |

实测：**25 个源文件、6080 行**。详细索引见 `docs/reference/README.md`。

## 三、关键技术结论（已写入 PRD v1.3）

1. **配准**：单应变换优先 → 失败退纯平移，在 1/4 降采样图上做
2. **采集通道按档位分派**（TR-3.2.1）：12MP 首选视频流，24MP 必须 photo output（视频上限 4K），48MP 单帧
3. **拍摄计划**：参数化推导，非固定 8 帧；帧数区间 3–32（12MP）/ 3–16（24MP）/ 1（48MP）
4. **防鬼影**：逐块失配度加权为主，人脸检测为辅（预算 150ms，超时跳过）
5. **曝光归一化**：逐通道线性光增益，钳制 0.5–2.0，必须补（原需求漏项）
6. **锐度筛选**：以已见帧中位数为基准，非参考帧
7. **内存**：12 / 24 / 48MP 峰值预算 300 / 450 / 400 MB；累加器口径为 2 通道 float32（196MB @24MP）

## 四、待决策项（阻塞架构选型，建议 M0 一并定案）

详见 `docs/NightLift-待决策项决策建议.md`（含每项事实、选项代价、我的判断与落地清单）。摘要：

| 编号 | 决策内容 | v1.3 默认 | 建议 | 时点 |
|---|---|---|---|---|
| **D-1** | 12MP 能否走纯视频通道 | 按 A 设计，M0 不过切 B 混合路径 | 接口抽象为「帧源可替换」，M0 枚举 format 一票定性；倾向失败（≈70%） | M0 结束 |
| D-2 | 24MP 内存 450MB 是否接受 | 接受 | **接受**；删掉 300MB 统一表述 | M0 结束 |
| D-3 | 24MP 端到端 ~10.6s 是否接受 | 接受 | 先实测；9–12s 走 C（非阻断出片 + 队列 2），不轻易降到 4 帧 | M0 实测后 |
| D-4 | 48MP 档位是否保留 | 保留 | **V1 移除**；若对外宣传需保留则改为默认隐藏（C） | M0 前 |
| D-5 | 手动拍摄时长是否保留 | 移除 | **移除**，TR-3.3.9 降级为内部钳制边界 | M1 前 |

## 五、里程碑与下一步

| 阶段 | 内容 | 周期 | 验收 |
|---|---|---|---|
| M0 | 预研与基线建立（H-1/H-2/H-3 三项高风险假设） | 5–7 天 | 输出《预研报告》+ 设备能力基线表 |
| M1 | 采集骨架 + UI 基础 + 权限 | 3 天 | 冷启动 ≤2s、镜头切换无黑屏、权限流程完整 |
| M2 | 计划生成 + 逐帧采集 + 配准 + 基础合成 | 6 天 | 12MP 端到端跑通，合成 ≤2s |
| M3 / M4 | 画质调参（并行 M4：24MP 路径） | 5 / 5 天 | 无明显鬼影 / 24MP ≤5s、≤450MB |
| M5 | 结果页 + 保存 + EXIF + 设置页 | 4 天 | 交互闭环、EXIF 准确 |
| M6 | 优化 + QA + 上架预审 | 7–10 天 | 非功能全达标、崩溃率 <0.5% |

总计 35–40 天（M3/M4 并行可压到 30–35 天）。

**下一步顺序**：
1. 定 D-4（现在就能定）→ 刷新 PRD 1.4 / 2.3.1 / 附录 A
2. 进 M0：先做设备能力枚举（30 分钟出 D-1 结论），再采 30 组弱光样本验 H-1，最后压测 H-2/H-3
3. M0 报告出来冻结 D-1/D-2/D-3，PRD 升 v1.4 并标「已冻结」
4. 按 PRD 第七节 Step 1 起开工

## 六、本机开发环境（2026-12-03 已配置并验证）

| 项 | 状态 |
|---|---|
| Xcode | 27.2（27B52）；`xcode-select` 指向 `/Applications/Xcode.app/Contents/Developer`；许可已同意、首次启动已完成 |
| iOS SDK | iOS 27.2（iphoneos / iphonesimulator） |
| Swift | 6.4.2 |
| 模拟器 runtime | **iOS 18.2 + iOS 27.2（本次补装，8.32GB）**；iOS 27.2 下可用 iPhone 18 Pro / 18 Pro Max / 17e 等 |
| 工具链验证 | `swiftc -target arm64-apple-ios26.0-simulator` 与 `arm64-apple-ios26.0` 双目标 typecheck 通过（SwiftUI / AVFoundation / CoreImage / Vision / Metal 全部可解析） |
| 模拟器实跑 | iPhone 18 Pro（iOS 27.2）启动成功，验证后已关机 |
| 辅助工具 | xcbeautify 3.2.1 / swiftlint 0.65.1 / swift-format 604.0.0（位于 `/opt/homebrew/bin`，需 export PATH） |
| 版本控制 | 已 `git init`（分支 main），54 个文件入库；`.gitignore` 覆盖 Xcode / SPM / temp / output；本地身份 jie <wjj99@qq.com> |
| 代码签名 | **0 个签名身份**、无描述文件 → 见下方待办 |
| 真机 | 历史配对过 `iPhonejie`（iPhone 15，iPhone15,4），当前未连接 |

**唯一仍需手动的一步**：真机装机需要在 Xcode → Settings → Accounts 登录 Apple ID（免费个人团队即可），之后首次运行自动生成描述文件。账号密码类凭据不由 Agent 代填。

**结论**：编译与模拟器验证已完全就绪；真机相关验收（冷启动、format 枚举、内存、发热、画质）仍需 iPhone 实机，且该机 iOS 需 ≥26.0。

## 七、已落盘的骨架代码（Step 1 部分，未组 Xcode 工程）

| 文件 | 内容 |
|---|---|
| `NightLift/App/NightLiftApp.swift` | `@main` 入口 + `RootView` |
| `NightLift/Configuration/AppConfiguration.swift` | 附录 A 参数全量常量化（档位/曝光/稳定性/帧数/配准/合成/人脸/内存/超时/输出/发热/交互） |
| `NightLift/Configuration/DebugFlags.swift` | 调试开关 + `CaptureChannelOverride`（D-1 验证用） |

目录已建：`NightLift/{App,Configuration,Camera,Processing/{Alignment,Composition,Enhancement},Output,UI,Support,Assets.xcassets}`。

**未完成**：`NightLift.xcodeproj`、Info.plist 键、`PrivacyInfo.xcprivacy`、Assets 内容（AppIcon / 品牌色）。

> 口径提醒：`AppConfiguration.accumulatorBytes` 目前按 4 通道 float32 估算，与 PRD 4.5.1 的 2 通道口径（196MB @24MP）不一致，落地时需以 4.5.1 为准修正。

## 八、开发纪律（用户偏好）

写代码项目过程中**不要**在中间要求用户删除文件，统一在收尾时列清单一次性确认。

*（内容由AI生成，仅供参考）*
*（内容由AI生成，仅供参考）*
