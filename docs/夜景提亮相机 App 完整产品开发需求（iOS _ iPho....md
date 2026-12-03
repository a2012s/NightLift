#

夜景提亮相机 App 完整产品开发需求（iOS / iPhone 17 专用）

本文档可直接作为 Codex 的开发输入。目标：做一款晚上拍人拍景更亮的 iOS 相机 App，参考 Google Camera Night Sight 思路，走多帧短曝光合成，不做长曝光光轨。默认 JPEG，默认 24MP，支持主摄/超广角切换。

***

一、产品概述

• 产品名：NightLift（暂定）

• 平台：iOS 26+，仅 iPhone 17 后置双摄

• 核心价值：弱光下拍人拍景更亮、更干净、人不出鬼影

• 默认输出：JPEG，24MP（5712×4284）

• 不做：视频、长曝光光轨、社交、滤镜商城、前置镜头（V1 不做）

***

二、功能需求

2.1 拍摄模式

模式	说明	默认镜头

夜景 Night（默认）	多帧短曝光合成 + 提亮降噪	主摄 1×

超广夜景 UltraWide Night	同上，帧数更多、ISO 上限更低	超广角 0.5×

V1 只有夜景一个模式，0.5× 只是切镜头，不是独立模式。

2.2 相机控制

• 镜头切换：1×（主摄）/ 0.5×（超广角）

• 2×：主摄 zoomFactor = 2.0 裁切，不切物理镜头

• 曝光补偿滑块：-1.0 \~ +2.0 EV，默认 +0.8

• 快门按钮

• 网格线开关

• 闪光灯：V1 关闭，不提供

2.3 输出设置（设置页）

档位	分辨率	说明

12MP	4032×3024	最快最稳

24MP（默认）	5712×4284	甜点位

48MP	8064×6048	仅单帧/高质量，夜景多帧慎用

• 格式固定 JPEG，quality 0.9

• 不支持自定义像素输入框

• 用户选不支持的档 → 回退最近可用档

2.4 拍摄流程（用户体验）

1. 打开 App → 预览（夜景模式已就绪）
2. 按快门 → 显示“请保持稳定”+ 进度环
3. 连拍 N 帧 → 对齐 → 合成 → 提亮
4. 结果页：显示成片 + 保存 / 重拍
5. 点保存 → 写相册，带 EXIF

2.5 失败与兜底

• 对齐失败帧 → 丢弃

• 有效帧 \< 3 → 返回单帧最亮图 + 提示“环境过暗，建议重拍”

• 合成超时 10s → 中止并提示

• 连续拍 3 次 → 提示“设备较热，建议稍等”

***

三、技术架构

3.1 模块划分

NightLift/

├── Camera/

│   ├── CaptureSessionManager.swift    // AVCaptureSession 管理

│   ├── PhotoCaptureController.swift   // 连拍多帧

│   └── DeviceCapability.swift         // 分辨率/镜头能力探测

├── Processing/

│   ├── FrameAligner.swift             // Vision 对齐

│   ├── NightComposer.swift            // 多帧合成

│   ├── FaceAwareCompositor.swift      // 人脸区域差异化合成

│   └── ToneMapper.swift               // 提亮/高光压制/降噪

├── Output/

│   ├── ImageWriter.swift              // JPEG 编码 + EXIF

│   └── PhotoLibrarySaver.swift        // 相册写入

├── UI/

│   ├── CameraView\.swift               // SwiftUI 主界面

│   ├── ResultView\.swift               // 结果预览页

│   └── SettingsView\.swift             // 分辨率/网格设置

└── App/

└── NightLiftApp.swift

3.2 采集层（AVFoundation）

• AVCaptureSession，sessionPreset = .photo

• 后置设备：

◦ 主摄 builtInWideAngleCamera（f/1.6）

◦ 超广角 builtInUltraWideCamera（f/2.2）

◦ iPhone 17 无独立 tele，2× 用主摄 zoom 裁切

• 连拍：AVCapturePhotoOutput.capturePhoto 连续调用 N 次，或 AVCapturePhotoBracketSettings

• 每帧参数：曝光 1/15 \~ 1/4s，ISO 自动（上限 800；超广角上限 400）

• 拍摄前锁定：

◦ device.whiteBalanceMode = .locked

◦ device.exposureMode = .custom（固定 duration/ISO 区间）

• 24MP 路径：

◦ 读 activeFormat.supportedMaxPhotoDimensions，取 5712×4284

◦ 开 photoOutput.isAutoDeferredPhotoDeliveryEnabled = true

◦ photoSettings.photoQualityPrioritization = .quality

◦ 等待 deferred 代理图回调后再进入合成

3.3 对齐层（Vision）

• VNTranslationalImageRegistrationRequest 估计相邻帧相对首帧的 2D 平移

• 位移超阈值（如 > 30px）→ 丢帧

• 对齐在 GPU 上做平移变换（Core Image CIAffineTransform）

3.4 合成层（Metal / Core Image）

• 基础合成：逐像素加权平均，rgba16Float 纹理防截断

• 人脸差异化合成（关键）：

◦ VNDetectFaceRectanglesRequest 检测人脸

◦ 人脸区域：只取前 2 帧（最清晰），避免鬼影

◦ 背景区域：全帧平均

◦ 用 mask 混合人脸区与背景区，边缘羽化

• 降噪：CINoiseReduction 轻量 + 多帧平均本身降噪

• 色调映射：

◦ CIExposureAdjust：+0.8EV（用户可调）

◦ CIHighlightShadowAdjust：提阴影、压高光

◦ 自定义 tone curve 防死白

3.5 输出层

• CIContext 渲染 → JPEG（quality 0.9）

• 写 PHPhotoLibrary，EXIF 写入：

◦ 等效总曝光时长、合成帧数、镜头名、ISO、输出像素、App 版本

• 文件命名：yyyyMMdd\_HHmmss\_night\_wide\_24MP.jpg

3.6 UI 层（SwiftUI）

• 取景器：AVCaptureVideoPreviewLayer 包一层 UIViewRepresentable

• 底部：镜头切换（1× / 0.5× / 2×）、快门、曝光滑块

• 拍摄中：进度环 + “请保持稳定”

• 结果页：成片预览 + 保存 / 重拍

• 设置页：分辨率三档、网格开关、版本信息

***

四、关键实现细节（Codex 必读）

4.1 白平衡锁定

合成期间白平衡必须锁，否则颜色漂移。

4.2 人脸防鬼影（最高优先级）

• 检测到人脸 → 合成帧数降到 4–5 张

• 人脸区域只取前 2 帧

• 没人脸 → 正常 8 帧合成

4.3 内存控制

• 24MP 多帧 float 纹理易超 500MB

• 合成用 tile 分块或及时释放中间纹理

• 峰值内存目标 ≤ 300MB

4.4 处理耗时

• 12MP 8 帧：目标 1–2s

• 24MP 8 帧：目标 3–5s

• 超时 10s 中止

4.5 发热

• 合成期间降预览帧率

• 连续 3 次拍摄后提示降温

4.6 镜头切换

• removeInput + addInput，保留旧帧做过渡防黑屏

4.7 权限

• NSCameraUsageDescription：拍摄夜景照片

• NSPhotoLibraryAddUsageDescription：保存照片到相册

***

五、非功能需求

项	目标

启动到可拍	≤ 2s

快门响应	≤ 200ms

12MP 合成耗时	≤ 2s

24MP 合成耗时	≤ 5s

内存峰值	≤ 300MB

崩溃率	\< 0.5%

支持系统	iOS 26+

设备	iPhone 17

***

六、里程碑

阶段	内容	周期

M1	采集骨架 + 单帧拍摄 + 预览	3 天

M2	连拍 8 帧 + 对齐 + 平均合成（12MP）	5 天

M3	提亮/降噪/高光压制调参	3 天

M4	人脸检测 + 差异化合成	5 天

M5	24MP deferred 路径 + 分辨率设置	4 天

M6	结果页 + 保存 + EXIF + 设置页	3 天

M7	发热/内存优化 + 真机测试	5 天

***

七、给 Codex 的分步提示词（按顺序执行）

Step 1：工程骨架

创建 iOS SwiftUI App，名为 NightLift，iOS 26+，仅 iPhone 17。建立 Camera/Processing/Output/UI 四个文件夹。Info.plist 加 NSCameraUsageDescription 和 NSPhotoLibraryAddUsageDescription。

Step 2：采集与预览

用 AVCaptureSession + sessionPreset .photo，后置主摄 builtInWideAngleCamera，AVCaptureVideoPreviewLayer 嵌入 SwiftUI 预览。支持 1×/0.5× 切换（removeInput/addInput）。2× 用 zoomFactor 2.0。

Step 3：连拍多帧

用 AVCapturePhotoOutput 连续拍 8 张，每张 exposureDuration 1/15s，ISO 自动上限 800。拍摄前锁 whiteBalanceMode = .locked。返回 8 个 UIImage。

Step 4：对齐

用 VNTranslationalImageRegistrationRequest 估计每帧相对首帧位移，超 30px 丢帧。用 CIAffineTransform 对齐。

Step 5：合成

用 Metal compute shader 或 Core Image 对有效帧逐像素加权平均，rgba16Float 纹理，输出合成 UIImage。

Step 6：提亮降噪

对合成图依次应用 CIExposureAdjust(+0.8EV)、CIHighlightShadowAdjust(提阴影压高光)、CINoiseReduction(轻量)，输出最终 UIImage。

Step 7：人脸防鬼影

用 VNDetectFaceRectanglesRequest 检测人脸。有人脸时：人脸区域只取前 2 帧平均，背景区域全帧平均，用羽化 mask 混合。

Step 8：分辨率档位

读 activeFormat.supportedMaxPhotoDimensions，提供 12MP/24MP/48MP 三档，默认 24MP。24MP 开 isAutoDeferredPhotoDeliveryEnabled = true 和 photoQualityPrioritization = .quality，等 deferred 回调再合成。

Step 9：输出保存

CIContext 渲染 JPEG quality 0.9，PHPhotoLibrary 写入，EXIF 写等效曝光、帧数、镜头、ISO、输出像素。文件名 yyyyMMdd\_HHmmss\_night\_wide\_24MP.jpg。

Step 10：UI 与结果页

拍摄中显示进度环和“请保持稳定”。拍完进结果页，显示成片 + 保存/重拍按钮。设置页提供分辨率三档和网格开关。

Step 11：兜底与优化

有效帧 \< 3 返回单帧最亮图；合成超时 10s 中止；连续 3 次拍摄提示“设备较热”。合成期间降预览帧率，及时释放中间纹理，内存峰值 ≤ 300MB。

***

八、风险与对策

风险	对策

人脸鬼影	人脸区只取前 2 帧

24MP 合成慢	先 12MP 跑通，再开 deferred

内存超限	tile 分块合成、及时释放

发热降频	降预览帧率、限制连拍次数

白平衡漂移	拍摄前锁定

高光死白	tone curve 压制

对齐失败	丢帧 + 提示重拍

***

这份文档可以直接整份丢给 Codex，建议让它按 Step 1–11 顺序逐步生成，每步编译通过再下一步。 需要我再补一份 Info.plist 权限配置和 Podfile/SPM 依赖清单吗？
