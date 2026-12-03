import Foundation

/// 采集 format 的运行时能力。所有值必须来自实际 `activeFormat` 探测（TR-3.2.6），
/// 禁止硬编码机型参数（TR-3.2.7）。
public struct FormatCapabilities: Equatable, Sendable {
    /// 最短曝光时长（秒）。
    public let minExposureDuration: Double
    /// 最长曝光时长（秒）。
    public let maxExposureDuration: Double
    /// ISO 下限。
    public let minISO: Double
    /// ISO 上限。
    public let maxISO: Double
    /// 由 format 帧率上限推导的最短帧间隔（秒）。
    public let minFrameInterval: Double
    /// 等效焦距（mm），用于 3/f 手持快门上限。
    public let equivalentFocalLength: Double

    public init(
        minExposureDuration: Double,
        maxExposureDuration: Double,
        minISO: Double,
        maxISO: Double,
        minFrameInterval: Double,
        equivalentFocalLength: Double
    ) {
        self.minExposureDuration = minExposureDuration
        self.maxExposureDuration = maxExposureDuration
        self.minISO = minISO
        self.maxISO = maxISO
        self.minFrameInterval = minFrameInterval
        self.equivalentFocalLength = equivalentFocalLength
    }
}

/// 拍摄计划生成器的输入。纯数据，不依赖任何设备对象。
public struct ExposurePlanInput: Equatable, Sendable {
    /// 当前自动曝光快门（秒）。
    public let autoExposureDuration: Double
    /// 当前自动曝光 ISO。
    public let autoISO: Double
    /// `exposureTargetOffset`，负值表示自动曝光达不到目标（欠曝）。
    public let exposureTargetOffset: Double
    /// 用户曝光补偿（正值表示希望更亮）。
    public let userEVCompensation: Double
    /// 陀螺仪判定的稳定性（TR-3.3.14）。
    public let isStable: Bool
    /// 分辨率档位。
    public let tier: AppConfiguration.ResolutionTier
    /// 当前 format 能力。
    public let format: FormatCapabilities
    /// 手动时长（秒）；nil 表示自动时长（TR-3.3.9）。
    public let manualDuration: Double?

    public init(
        autoExposureDuration: Double,
        autoISO: Double,
        exposureTargetOffset: Double,
        userEVCompensation: Double,
        isStable: Bool,
        tier: AppConfiguration.ResolutionTier,
        format: FormatCapabilities,
        manualDuration: Double? = nil
    ) {
        self.autoExposureDuration = autoExposureDuration
        self.autoISO = autoISO
        self.exposureTargetOffset = exposureTargetOffset
        self.userEVCompensation = userEVCompensation
        self.isStable = isStable
        self.tier = tier
        self.format = format
        self.manualDuration = manualDuration
    }
}

/// 拍摄计划四元组（TR-3.3.1），附带诊断用派生值。
public struct ExposurePlan: Equatable, Sendable {
    /// 采集总时长（秒）。
    public let duration: Double
    /// 每帧快门时长（秒）。
    public let frameDuration: Double
    /// 每帧 ISO。
    public let iso: Double
    /// 最多接受的帧数。
    public let frameCount: Int

    /// 目标偏移（EV），用于诊断日志。
    public let targetOffsetEV: Double
    /// 目标曝光值（快门 × ISO 量级），用于诊断与时长分档。
    public let targetExposure: Double

    public init(
        duration: Double,
        frameDuration: Double,
        iso: Double,
        frameCount: Int,
        targetOffsetEV: Double,
        targetExposure: Double
    ) {
        self.duration = duration
        self.frameDuration = frameDuration
        self.iso = iso
        self.frameCount = frameCount
        self.targetOffsetEV = targetOffsetEV
        self.targetExposure = targetExposure
    }
}

/// 拍摄计划生成器（PRD 3.3.2）。
///
/// 纯函数：不读全局状态、无副作用，便于表驱动穷举测试（TR-3.3.2）。
public enum ExposurePlanBuilder {

    public static func makePlan(_ input: ExposurePlanInput) throws -> ExposurePlan {
        try validate(input)

        // 步骤 1：确定曝光基准（TR-3.3.3）
        let targetOffset = clamp(
            input.exposureTargetOffset - input.userEVCompensation,
            AppConfiguration.Exposure.targetOffsetClampEV
        )
        let targetExposure = input.autoExposureDuration
            * input.autoISO
            * pow(2.0, -targetOffset)

        // 步骤 2：每帧欠曝预留高光余量（TR-3.3.4）
        let perFrameExposure = targetExposure
            * pow(2.0, -AppConfiguration.Exposure.perFrameUnderexposureMarginEV)

        // 步骤 3：快门优先，ISO 填充（TR-3.3.5 ~ TR-3.3.7）
        let shutterCeiling: Double
        if input.isStable {
            shutterCeiling = AppConfiguration.Exposure.stableShutterCeilingSeconds
        } else {
            shutterCeiling = min(
                AppConfiguration.Exposure.handheldShutterCeilingSeconds,
                AppConfiguration.Exposure.handheldShutterSafetyFactor / input.format.equivalentFocalLength
            )
        }
        let boundedCeiling = clamp(
            shutterCeiling,
            input.format.minExposureDuration,
            input.format.maxExposureDuration
        )

        let frameDuration: Double
        let iso: Double
        if perFrameExposure / input.format.minISO < input.format.minExposureDuration {
            // TR-3.3.7：明亮场景不为凑齐计划时长而强行欠曝，宁可轻微过曝。
            frameDuration = input.format.minExposureDuration
            iso = input.format.minISO
        } else {
            frameDuration = boundedCeiling
            iso = clamp(
                perFrameExposure / frameDuration,
                input.format.minISO,
                input.format.maxISO
            )
        }

        // 步骤 4：确定采集时长（TR-3.3.8 / TR-3.3.9）
        let duration: Double
        if let manualDuration = input.manualDuration {
            duration = clamp(manualDuration, AppConfiguration.Exposure.manualDurationClampSeconds)
        } else {
            duration = automaticDuration(targetExposure: targetExposure, isStable: input.isStable)
        }

        // 步骤 5：确定帧数（TR-3.3.10 / TR-3.3.11）
        let interval = max(frameDuration, input.format.minFrameInterval)
        let frameRange = AppConfiguration.FramePlan.frameCountRange(for: input.tier)
        let rawFrameCount = Int((duration / interval).rounded())
        let frameCount: Int
        if frameRange.upperBound <= 1 {
            frameCount = 1
        } else {
            // 只保证至少 1 帧，不再抬到 3；1–2 帧交给 2.5.2 结果级兜底
            // （TR-3.3.9 / PRD 817）。
            frameCount = min(max(rawFrameCount, 1), frameRange.upperBound)
        }

        return ExposurePlan(
            duration: duration,
            frameDuration: frameDuration,
            iso: iso,
            frameCount: frameCount,
            targetOffsetEV: targetOffset,
            targetExposure: targetExposure
        )
    }

    // MARK: - 内部规则

    private static func automaticDuration(targetExposure: Double, isStable: Bool) -> Double {
        let presets = isStable
            ? AppConfiguration.Exposure.stableDurationPresetsSeconds
            : AppConfiguration.Exposure.handheldDurationPresetsSeconds
        // presets 顺序固定为 [最暗档, 中档, 较亮档]。
        if targetExposure >= 400 {
            return presets[0]
        } else if targetExposure >= 100 {
            return presets[1]
        } else {
            return presets[2]
        }
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    private static func validate(_ input: ExposurePlanInput) throws {
        let format = input.format
        let values: [(String, Double)] = [
            ("autoExposureDuration", input.autoExposureDuration),
            ("autoISO", input.autoISO),
            ("minExposureDuration", format.minExposureDuration),
            ("maxExposureDuration", format.maxExposureDuration),
            ("minISO", format.minISO),
            ("maxISO", format.maxISO),
            ("minFrameInterval", format.minFrameInterval),
            ("equivalentFocalLength", format.equivalentFocalLength)
        ]
        for (name, value) in values where !value.isFinite || value <= 0 {
            throw NightError.planParameterOutOfRange(detail: "\(name)=\(value)")
        }
        guard format.minExposureDuration <= format.maxExposureDuration else {
            throw NightError.planParameterOutOfRange(
                detail: "exposureDuration range \(format.minExposureDuration)...\(format.maxExposureDuration)"
            )
        }
        guard format.minISO <= format.maxISO else {
            throw NightError.planParameterOutOfRange(
                detail: "iso range \(format.minISO)...\(format.maxISO)"
            )
        }
    }
}
