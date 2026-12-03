# 贡献指南

感谢你对 NightLift 的关注！欢迎通过 Issue 反馈问题、提出改进，或提交 Pull Request 参与开发。

## 开始之前

- 阅读 [README.md](README.md) 了解项目定位、技术栈与当前阶段。
- 产品口径与需求编号以 [`docs/PRD-v1.4.md`](docs/PRD-v1.4.md) 为准；实现中引用需求时标注对应的 `FR-` / `TR-` / `NFR-` 编号。
- 任何改动请先开 Issue 讨论较大范围的调整，避免方向不一致。

## 开发环境

- macOS + Xcode 27.2，部署目标 iOS 26.0，Swift 6.4。
- 构建与测试方式见 [README.md · 快速开始](README.md#快速开始)。

## 分支与提交

- 保护分支为 `main`；请从 `main` 切出特性分支（如 `feat/front-camera`、`fix/plan-clamp`），完成后向 `main` 发起 Pull Request。
- 提交信息建议遵循 [Conventional Commits](https://www.conventionalcommits.org/)：`feat:` / `fix:` / `docs:` / `refactor:` / `test:` / `chore:` 等。
- 一个提交聚焦一件事，避免把重构、格式化与功能改动混在同一个 PR。

## 测试要求

- 新增或修改的核心逻辑需附带单元测试；Core 包测试在 `NightLift/Packages/Core/Tests/` 下。
- 提交前在本地跑通：

  ```bash
  cd NightLift/Packages/Core && swift test
  ```

- 测试应覆盖正常路径、边界与异常输入；不要为了通过测试弱化断言。

## 代码纪律

- 可调数值集中在 `Core/Configuration/AppConfiguration.swift`，不散落于各 Service。
- 品牌蓝 / 金仅用于界面控件与标识，**不得**作为滤镜、色调曲线或叠加层进入成片图像处理管线（PRD TR-5.5.1）。
- 日志与诊断上下文不得包含图像、相册路径、地理位置或设备唯一标识。
- 用户可见文案外置到本地化字符串，不在代码内硬编码。

## 提交 Pull Request

PR 请填写 [PR 模板](.github/PULL_REQUEST_TEMPLATE.md)，并说明：

- 改动目的与对应 Issue / 需求编号；
- 改动范围与影响面；
- 已运行的测试与结果；
- 涉及 UI 时附上截图或原型链接。

## 报告问题

- 功能缺陷：使用 [Bug 模板](.github/ISSUE_TEMPLATE/bug_report.md)，附上复现步骤、设备、系统版本与日志。
- 功能建议：使用 [Feature 请求模板](.github/ISSUE_TEMPLATE/feature_request.md)。

参与本项目即表示同意遵守 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)。
