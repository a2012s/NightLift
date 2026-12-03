import Foundation

/// 全局参数中心。
///
/// 纪律：所有可调数值集中在此，禁止散落到各 Service。数值来源为 PRD v1.3，
/// 注释中的 `TR-` / `FR-` 编号指向需求条目，`附录 A` 指向《关键参数速查表》。
/// 修改参数必须同步改 PRD，并在此标注对应条目。
enum AppConfiguration {

    // MARK: - 分辨率档位（1.4 / 2.3.1）

    /// 分辨率档位。像素尺寸为该档位原生输出尺寸。
    enum ResolutionTier: String, CaseIterable, Identifiable, Sendable {
        case twelveMP = "12MP"
        case twentyFourMP = "24MP"
        case fortyEightMP = "48MP"

        var id: String { rawValue }

        /// 原生像素尺寸（宽 × 高）。
        var pixelSize: (width: Int, height: Int) {
            switch self {
            case .twelveMP: return (4032, 3024)
            case .twentyFourMP: return (5712, 4284)
            case .fortyEightMP: return (8064, 6048)
            }
        }

        var megapixels: Double {
            let size = pixelSize
            return Double(size.width * size.height) / 1_000_000
        }
    }

    /// 默认输出档位（FR-1.4.1：默认 24MP）。
    static let defaultResolutionTier: ResolutionTier = .twentyFourMP

    /// 默认输出编码（1.4：JPEG 质量 0.9）。见 Output.jpegQuality。
    static let defaultOutputIsJPEG = true

    // MARK: - 曝光（2.2.3 / 3.3.2）

    enum Exposure {
        /// 曝光补偿范围（2.2.3）。
        static let evRange: ClosedRange<Double> = -1.0...2.0
        /// 曝光补偿默认值（2.2.3）。
        static let evDefault: Double = 0.8
        /// 曝光补偿步进（2.2.3）。
        static let evStep: Double = 0.1
        /// 目标偏移钳制区间（3.3.2）。
        static let targetOffsetClampEV: ClosedRange<Double> = -4.0...2.0
        /// 每帧欠曝余量（3.3.2）。
        static let perFrameUnderexposureMarginEV: Double = 0.3
        /// 手持快门上限系数：t ≤ 3 / 等效焦距（3.3.2）。
        static let handheldShutterSafetyFactor: Double = 3.0
        /// 手持快门绝对上限（3.3.2：min(1/8 s, 3/f)）。
        static let handheldShutterCeilingSeconds: Double = 1.0 / 8.0
        /// 稳定（三脚架/放置）快门上限（3.3.2）。
        static let stableShutterCeilingSeconds: Double = 0.5
        /// 自动时长档位：手持（3.3.2）。
        static let handheldDurationPresetsSeconds: [Double] = [3.0, 2.0, 1.0]
        /// 自动时长档位：稳定（3.3.2）。
        static let stableDurationPresetsSeconds: [Double] = [10.0, 6.0, 3.0]
        /// 帧间曝光容差：快门相对偏差（3.3.3）。
        static let frameShutterTolerance: Double = 0.15
        /// 帧间曝光容差：ISO 相对偏差（3.3.3）。
        static let frameISOTolerance: Double = 0.20
        /// 曝光稳定截止时间：会话开始后 1.5 s（3.3.3）。
        static let exposureSettleDeadlineSeconds: Double = 1.5
        /// 手动时长钳制区间（TR-3.3.9）。D-5 默认：V1 不暴露 UI，仅作内部边界。
        static let manualDurationClampSeconds: ClosedRange<Double> = 0.5...30.0
    }

    // MARK: - 稳定性判定（3.3.4）

    enum Stability {
        /// 角速度阈值（rad/s）。
        static let angularVelocityThreshold: Double = 0.02
        /// 持续判定时长（s）。
        static let holdDurationSeconds: Double = 1.0
    }

    // MARK: - 帧数与采集（3.3.2 / 2.5.3）

    enum FramePlan {
        /// 各档帧数区间（3.3.2）。
        static func frameCountRange(for tier: ResolutionTier) -> ClosedRange<Int> {
            switch tier {
            case .twelveMP: return 3...32
            case .twentyFourMP: return 3...16
            case .fortyEightMP: return 1...1
            }
        }

        /// 采集超时 = 计划时长 + 2.0 s（2.5.3）。
        static let captureTimeoutPaddingSeconds: Double = 2.0

        /// 24MP 走 photo output（TR-3.2.1），帧间隔目标上限（P0-02 / D-3）。
        static let twentyFourMPMaxFrameIntervalSeconds: Double = 0.7
    }

    // MARK: - 配准与锐度（3.4）

    enum Alignment {
        /// 配准降采样比：1/4 线性尺寸（3.4.2）。
        static let downsampleScale: Double = 0.25
        /// 配准合理性阈值：画幅长边 12%（3.4.4）。
        static let plausibilityThresholdRatio: Double = 0.12
        /// 锐度拒绝阈值系数：已见帧中位数 × 0.5（3.4.5）。
        static let sharpnessRejectFactor: Double = 0.5
    }

    // MARK: - 合成与归一化（3.5）

    enum Composition {
        /// 失配度块尺寸：1/4 图上 16×16（3.5.2）。
        static let mismatchBlockSizeQuarterRes = 16

        /// 鬼影阈值下限：clamp(0.10 + 0.03 × 档数, 0.10, 0.30)（3.5.2）。
        static func ghostingLowerBound(isoStops: Double) -> Double {
            min(max(0.10 + 0.03 * isoStops, 0.10), 0.30)
        }

        /// 鬼影阈值上限 = 下限 + 0.35（3.5.2）。
        static let ghostingUpperBoundOffset: Double = 0.35

        /// 归一化增益钳制区间（3.5.3）。
        static let normalizationGainClamp: ClosedRange<Double> = 0.5...2.0
        /// 归一化均值下限，低于此值放弃归一化（3.5.3）。
        static let normalizationMeanFloor: Double = 0.004

        /// 降噪强度倍数，按有效帧数（3.5.19）。
        static func denoiseStrengthMultiplier(effectiveFrameCount: Int) -> Double {
            switch effectiveFrameCount {
            case 8...: return 1.0
            case 4...7: return 1.3
            case 2...3: return 1.8
            default: return 2.5
            }
        }
    }

    // MARK: - 人脸（4.2）

    enum Face {
        /// 人脸检测耗时预算（s），超时即跳过人脸分支（4.2.4）。
        static let detectionTimeBudgetSeconds: Double = 0.150
        /// 人脸框外扩比例（4.2.5）。
        static let boxExpansionRatio: Double = 0.10
        /// 人脸 mask 羽化半径区间（px）（4.2.2）。
        static let maskFeatherRadiusPixels: ClosedRange<Double> = 8...16
    }

    // MARK: - 内存（4.5.1）

    enum Memory {
        /// 峰值内存预算（MB），按档位（4.5.1）。
        static func peakBudgetMegabytes(for tier: ResolutionTier) -> Int {
            switch tier {
            case .twelveMP: return 300
            case .twentyFourMP: return 450
            case .fortyEightMP: return 400
            }
        }

        /// 累加器与单帧缓冲的估算字节数（4.5.1，用于预检）。
        static func accumulatorBytes(for tier: ResolutionTier) -> Int {
            let size = tier.pixelSize
            // 4 通道 float32
            return size.width * size.height * 4 * MemoryLayout<Float>.size
        }
    }

    // MARK: - 超时（2.5.3）

    enum Timeout {
        /// 处理超时上限（s），按档位与帧数（2.5.3）。
        static func processingTimeoutSeconds(for tier: ResolutionTier, frameCount: Int) -> Double {
            switch tier {
            case .twelveMP:
                return min(4.0 + 0.30 * Double(frameCount), 20.0)
            case .twentyFourMP:
                return min(6.0 + 0.60 * Double(frameCount), 25.0)
            case .fortyEightMP:
                return 6.0
            }
        }
    }

    // MARK: - 存储预检（2.5.5）

    enum Storage {
        /// 拍摄前剩余空间检查系数：该档位单张预估体积 × 3（2.5.5）。
        static let precheckVolumeFactor: Double = 3.0
        /// 各档单张预估体积（MB），预检基准，M3 以实测值校准。
        static func estimatedSingleShotMegabytes(for tier: ResolutionTier) -> Double {
            switch tier {
            case .twelveMP: return 6
            case .twentyFourMP: return 12
            case .fortyEightMP: return 24
            }
        }
    }

    // MARK: - 输出（3.6.1）

    enum Output {
        /// JPEG 编码质量（3.6.1）。
        static let jpegQuality: Double = 0.9
    }

    // MARK: - 发热（4.7.1）

    enum Thermal {
        /// 降级阈值（4.7.1）：fair / serious / critical 分别对应降帧、降档、限流。
        static let downgradeLevelsOrdered = ["fair", "serious", "critical"]
        /// 低电量模式下强制降级（5.2.4）。
        static let forceDowngradeInLowPowerMode = true
    }

    // MARK: - 交互（3.7.3）

    enum Interaction {
        /// 快门最小点击区（pt）（3.7.3）。
        static let shutterMinimumTapArea: Double = 44
    }

    // MARK: - 相机（3.2）

    enum Camera {
        /// 镜头档位（FR-2.1.x）：1× 主摄、0.5× 超广角、2× 为 1× 数字裁切，不切物理镜头。
        static let lensFactors: [Double] = [0.5, 1.0, 2.0]
        static let defaultLensFactor: Double = 1.0
        /// 会话预热在后台队列执行，冷启动到可拍 ≤2 s（5.1.1）。
        static let coldStartToReadyBudgetSeconds: Double = 2.0
        /// 快门响应预算（5.1.1）。
        static let shutterResponseBudgetSeconds: Double = 0.2
    }
}
