# NightLift 依赖登记表

> 依据 PRD v1.4 NFR-5.4.6（安装包体积与第三方依赖约束）与 NFR-5.3.1（崩溃监控）。
> 新增依赖必须先在本表登记名称、License、隐私清单字段、预估二进制体积与可替代系统框架方案，
> 再通过 `scripts/check-dependencies.sh` 校验。表中没有登记的远程依赖不得进入工程。

## 一、第三方依赖

**无。** V1 不接入任何需要账号或密钥的第三方 SDK，也不引入第三方渲染 / 滤镜 / 图像处理库。

| 名称 | 版本 | License | 需声明的隐私清单字段 | 预估二进制体积 | 可替代的系统框架 | 状态 |
|---|---|---|---|---|---|---|
| （无） | - | - | - | - | - | - |

崩溃与诊断采用系统 **MetricKit**（见下表），因此 NFR-5.4.4 的「第三方崩溃监控关闭开关」条件不触发；
诊断数据仅保存在本机，可由用户在设置页导出，不对外传输。

## 二、内部 SPM 包

| 名称 | 路径 | License | 需声明的隐私清单字段 | 预估二进制体积 | 可替代的系统框架 |
|---|---|---|---|---|---|
| Core | `NightLift/Packages/Core` | 项目自有 | 无 | 随 App 链接 | 无（纯 Swift 算法与协议） |
| Capture | `NightLift/Packages/Capture` | 项目自有 | 相机用途见 `PrivacyInfo.xcprivacy` | 随 App 链接 | AVFoundation |
| Render | `NightLift/Packages/Render` | 项目自有 | 无 | 随 App 链接 | Metal / Core Image |
| App | `NightLift/Packages/App` | 项目自有 | 相机、相册写入 | 随 App 链接 | SwiftUI |

## 三、使用的系统框架

| 框架 | 用途 | 引入方式 |
|---|---|---|
| AVFoundation | 采集会话、格式能力、帧输出 | 系统 |
| Vision | 人脸检测（参考帧） | 系统 |
| Core Image / Metal | 配准、合成、降噪、增强 | 系统 |
| Photos | addOnly 保存成片 | 系统 |
| MetricKit | 崩溃 / 卡死 / 性能诊断（本机留存） | 系统 |
| SwiftUI | 界面 | 系统 |

## 四、许可红线

- 传染性开源协议（如 **GPL-3.0**）代码不得进入本项目。
- `docs/reference/hdr-plus-swift` 为 GPL-3.0，只读参考，禁止复制代码；实现须按系统框架重写（见 `docs/reference/README.md`）。
- 其他参考项目（Prism / Firmament / long-exposures）为 MIT，可按需参考。

## 五、安装包体积预算

| 项 | 值 | 验证方式 |
|---|---|---|
| 首次安装包体积 | < 80 MB（NFR-5.4.6） | `scripts/check-size.sh`（Release 设备构建，不签名） |
| 成片缓存 | 不计入包体 | - |

## 六、自动化校验

| 脚本 | 作用 |
|---|---|
| `scripts/ci.sh` | 生成工程、构建、Core/Render 单测、静态分析、依赖校验、体积检查 |
| `scripts/lint.sh` | swiftlint（配置见 `.swiftlint.yml`） |
| `scripts/check-dependencies.sh` | 禁止未登记远程 SPM 依赖、校验本地包路径与本表完整性 |
| `scripts/check-size.sh` | Release 产物体积与 80 MB 预算 |
| `.github/workflows/ci.yml` | GitHub Actions 合并前置流水线 |
