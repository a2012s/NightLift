# NightLift

> 夜间拍摄，提亮一步到位 · Night-time photos, lifted.

NightLift 是一款面向弱光场景的 iPhone 相机 App：通过**多帧短曝光合成**完成对齐、曝光归一化、降噪与色调映射，输出比单帧更亮、噪点更少、人物无鬼影的夜景照片。技术路线参考 Google Camera Night Sight 的多帧对齐 + 加权融合思路，**不做长曝光光轨**。

[![Platform](https://img.shields.io/badge/Platform-iOS%2026+-blue)](#)
[![Swift](https://img.shields.io/badge/Swift-6.4-orange)](#)
[![License](https://img.shields.io/badge/License-MIT-green)](#license)
[![Status](https://img.shields.io/badge/Status-WIP-red)](#现状与路线)

---

## ⚠️ 项目状态

**当前处于早期开发阶段（WIP）**。工程骨架、配置中心、拍摄计划算法、稳定性判定、错误体系、分级日志与性能监控已落地并附带单元测试；采集会话、图像处理管线、取景器与状态机等主链路仍在实现中。

> 本仓库以可编译、可测试的脚手架为基线，欢迎关注与贡献。算法效果、真机表现需在设备上进一步验证。

## 现状与路线

### 已落地
- 本地 SPM 包分层：`Core` / `Capture` / `Render` / `App`，固定依赖方向，`Core` 不依赖 AVFoundation。
- 拍摄计划生成器（纯函数）：目标偏移自检、快门上限、欠曝余量、自动/手动时长分档、帧数档位钳制。
- 稳定性判定：角速度模长持续低于阈值即判定稳定，与陀螺仪解耦、可单测。
- 统一错误体系：错误域、失败状态、恢复动作、本地化文案 key 与诊断上下文。
- 分级日志（环形缓冲 + 控制台/文件 sink）与分阶段性能监控（耗时 / 帧统计 / 内存峰值）。
- App 图标与品牌色资源接入；隐私清单与权限文案齐备。

### 计划中
- 采集会话：设备能力探测、前后置互斥切换、逐帧背压、中断与超时处理。
- 处理管线：帧对齐、逐块失配加权合成、曝光归一化、降噪、色调映射、人脸鬼影抑制。
- 输出与 UI：CIContext 渲染与 JPEG 编码、相册写入、权限流程、取景器、状态机、结果页与设置页。

### 明确不做（V1 范围外）
视频录制、长曝光光轨、社交分享、滤镜商城、RAW / ProRAW 专业模式、照片后期编辑、Live Photo、闪光灯。

## 技术栈与架构

| 层 | 技术 |
|---|---|
| 语言 / UI | Swift 6.4、SwiftUI |
| 采集 | AVFoundation（视频流 / photo output 按分辨率档位分派） |
| 图像处理 | CoreImage、Vision（帧对齐）、Metal（GPU 合成） |
| 工程结构 | Xcode 工程 + 本地 Swift Package；`project.yml`（XcodeGen）描述工程 |

依赖方向（无环）：

```
App ──▶ Core
Capture ──▶ Core
Render ──▶ Core
```

## 目录结构

```
NightLift/
├── NightLift.xcodeproj/        # Xcode 工程
├── project.yml                 # XcodeGen 工程描述
├── NightLift/
│   ├── Info.plist              # 权限键与应用元数据
│   ├── PrivacyInfo.xcprivacy    # 隐私清单
│   ├── Resources/              # 本地化字符串
│   ├── Assets.xcassets/        # AppIcon / 品牌色
│   └── Packages/               # 本地 SPM 包
│       ├── Core/                # 配置、计划算法、稳定性、错误、日志、监控
│       ├── Capture/            # 帧源抽象与采集实现（进行中）
│       ├── Render/              # 渲染与编码（占位）
│       └── App/                 # 应用入口与取景器 UI（进行中）
├── docs/                       # 产品需求、评审报告、开源参考索引
├── reports/                    # 需求评审报告
├── prototype/                  # 高保真原型（单文件 HTML）
└── assets/                     # 品牌 Logo 源文件
```

## 快速开始

### 环境要求
- macOS + Xcode 27.2（部署目标 iOS 26.0）
- Swift 6.4（随 Xcode 提供）
- 模拟器：iOS 27.2 runtime；真机需 iOS ≥ 26.0 并完成开发者签名

### 构建
1. 克隆仓库：
   ```bash
   git clone https://github.com/a2012s/NightLift.git
   cd NightLift
   ```
2. 用 Xcode 打开 `NightLift.xcodeproj`（若工程描述变更，可在仓库根执行 `xcodegen generate` 重新生成）。
3. 选择 iOS 27.2 模拟器运行。

### 测试

各模块为本地 SPM 包，测试在 iOS 模拟器目标下运行。Capture / Render 含 UIKit，不能用 macOS 命令行 `swift test`，需走 `xcodebuild test` 指定模拟器目标：

```bash
# Core（纯逻辑；包目录内也可直接 swift test）
cd NightLift/Packages/Core
xcodebuild test -scheme Core -destination 'platform=iOS Simulator,name=iPhone 18 Pro'

# Render（Metal 合成 / 降噪 / 输出编码与元数据）
cd NightLift/Packages/Render
xcodebuild test -scheme Render -destination 'platform=iOS Simulator,name=iPhone 18 Pro'

# Capture（镜头档位 / 位置枚举 / 像素尺寸等纯逻辑）
cd NightLift/Packages/Capture
xcodebuild test -scheme Capture -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

> 说明：包内测试 target 由各包独立 scheme 管理；主 App scheme 的 TestAction 面向主工程测试 bundle，本地包测试请通过上述包 scheme 在模拟器执行。

## 文档索引

| 文档 | 位置 |
|---|---|
| 产品需求文档（当前基线 v1.4） | [`docs/PRD-v1.4.md`](docs/PRD-v1.4.md) |
| 开源参考项目索引与许可 | [`docs/reference/README.md`](docs/reference/README.md) |
| 第三方 / 参考源码许可声明 | [`docs/OPEN_SOURCE_NOTICE.md`](docs/OPEN_SOURCE_NOTICE.md) |
| 原型 | [`prototype/NightLift-prototype.html`](prototype/NightLift-prototype.html) |

## 隐私与数据

- 本项目不主动采集、不上传任何用户拍摄的图像。
- EXIF 中不写入地理位置、设备唯一标识；诊断日志不含图像、相册路径或位置信息。
- 隐私清单见 `NightLift/PrivacyInfo.xcprivacy`。

## 许可

NightLift 主代码以 **MIT License** 发布，详见 [LICENSE](LICENSE)。

仓库 `docs/reference/` 下收录的第三方开源项目代码，各自遵循其原始许可证（MIT / GPL-3.0）；归属与使用边界见 [docs/OPEN_SOURCE_NOTICE.md](docs/OPEN_SOURCE_NOTICE.md)。**GPL-3.0 目录仅作算法阅读材料，未被主项目代码引用、链接或复制。**

## 贡献

欢迎 Issue 与 Pull Request。提交前请阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md)，遵守 [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md)。
