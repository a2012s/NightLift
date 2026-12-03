# 开源与第三方声明（Open Source Notice）

本文件说明 `NightLift` 仓库内原创代码与第三方 / 参考源码的归属、许可证与使用边界。

## 一、NightLift 原创代码

NightLift 主项目（`NightLift/Packages/`、`NightLift.xcodeproj`、`project.yml`、`NightLift/Resources`、`NightLift/Assets.xcassets` 下由本项目编写的代码与配置）以 **MIT License** 发布，全文见仓库根目录 [`LICENSE`](../LICENSE)。

## 二、仓库内第三方开源项目

`docs/reference/` 收录了四个与夜景多帧合成路线相关的开源项目核心源码，**仅供开发阶段对照参考**。这些目录各自保留原始许可证，其许可证约束独立于本项目的 MIT。

| 项目 | 上游仓库 | 许可证 | 位置 | 可否拷贝进主项目 |
|---|---|---|---|---|
| Prism | https://github.com/Luminoid/Prism | MIT | `docs/reference/Prism/` | ✅ 可以（须保留版权声明） |
| Firmament | https://github.com/sinhaankur/Firmament | MIT | `docs/reference/Firmament/` | ✅ 可以（须保留版权声明） |
| long-exposures | https://github.com/jameshou28/long-exposures | MIT | `docs/reference/long-exposures/` | ✅ 可以（须保留版权声明） |
| hdr-plus-swift | https://github.com/martin-marek/hdr-plus-swift | **GPL-3.0** | `docs/reference/hdr-plus-swift/` | ❌ **不可以**（见下节） |

### MIT 项目（Prism / Firmament / long-exposures）

- 许可证：MIT，版权声明见各目录 `LICENSE`。
- 允许商用、修改、再分发；前提是在副本中保留原版权声明与许可声明。
- 当前阶段主项目代码未直接复制上述文件；若后续引用其代码，应在对应位置保留归属说明。

### GPL-3.0 项目（hdr-plus-swift）

- 许可证：[GNU General Public License v3.0](https://www.gnu.org/licenses/gpl-3.0.html)，具传染性。
- **边界声明**：`docs/reference/hdr-plus-swift/` 目录仅作为**算法阅读材料**，NightLift 主代码未 `import`、未链接、未复制其任何源码。该目录的 GPL-3.0 义务**不延伸**到 NightLift 原创代码。
- 若在主项目中复用其受版权保护的代码或衍生作品，根据 GPL-3.0 条款，整个 NightLift 须以 GPL-3.0 开源并提供对应源码；届时不能再以 MIT 发布。
- 阅读其 motion-robust merge 思路后，应依据公开算法论文自行重新实现，而非搬运代码。

## 三、隔离与合规建议

- 主项目依赖方向中，`Core` 不引入 AVFoundation；采集、渲染分别由 `Capture`、`Render` 承担，避免第三方参考实现与主代码耦合。
- 如希望主仓库完全规避 GPL-3.0 传染风险，可将 `docs/reference/hdr-plus-swift/` 移出公开提交（在私有环境留存），公开仓库仅保留算法要点说明。
- 第三方项目的漏洞与维护问题，请前往各自上游仓库反馈，不在本项目安全策略范围内。

## 四、许可证全文

- MIT License: [https://opensource.org/license/mit](https://opensource.org/license/mit)
- GNU GPL v3.0: [https://www.gnu.org/licenses/gpl-3.0.html](https://www.gnu.org/licenses/gpl-3.0.html)

> 本声明随项目演进更新；如发现归属或许可标注有误，请提交 Issue 或 Pull Request 修正。
