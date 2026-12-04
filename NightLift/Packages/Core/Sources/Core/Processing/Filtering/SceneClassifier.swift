import Foundation

/// 场景统计输入（TR-3.5.29）。
///
/// 全部来自成片合成阶段已有的统计量，不额外遍历画面：
/// `meanLuma` / `highlightRatio` / `meanColor` 来自 `FrameColorStatistics`，
/// `faceCount` 来自 `FaceDetector`，`skinCoverage` 来自 64 px 采样图上的肤色占比。
public struct SceneSignals: Sendable, Equatable {
    public let meanLuma: Double
    public let highlightRatio: Double
    public let meanColor: SIMD3<Double>
    public let faceCount: Int
    public let skinCoverage: Double

    public init(
        meanLuma: Double,
        highlightRatio: Double,
        meanColor: SIMD3<Double>,
        faceCount: Int,
        skinCoverage: Double
    ) {
        self.meanLuma = meanLuma
        self.highlightRatio = highlightRatio
        self.meanColor = meanColor
        self.faceCount = faceCount
        self.skinCoverage = skinCoverage
    }
}

/// 场景分流结果（TR-3.5.29）。
///
/// 刻意用两个正交布尔而不是 `sceneKind` 三选一枚举：NightLift 成片几乎全是夜景，
/// 夜间人像同时满足「夜景」与「人像」，三选一必然让磨皮失效。
public struct SceneFlags: Sendable, Equatable {
    /// 检出人脸，或肤色占比足够。
    public let isPortrait: Bool
    /// 非人像且中高亮度，适合风景风格。
    public let prefersLandscapeStyle: Bool
    /// 肤色占比是否可信（超过上限时视为背景误判，只信人脸框）。
    public let skinCoverageReliable: Bool

    public init(isPortrait: Bool, prefersLandscapeStyle: Bool, skinCoverageReliable: Bool) {
        self.isPortrait = isPortrait
        self.prefersLandscapeStyle = prefersLandscapeStyle
        self.skinCoverageReliable = skinCoverageReliable
    }

    public static let none = SceneFlags(
        isPortrait: false,
        prefersLandscapeStyle: false,
        skinCoverageReliable: false
    )
}

/// 场景分流（TR-3.5.29）。
public enum SceneClassifier {

    public static func flags(
        for signals: SceneSignals,
        selection: FilterKind
    ) -> SceneFlags {
        guard selection != .neutral else {
            return .none
        }

        let coverageReliable = signals.skinCoverage <= AppConfiguration.Filter.skinMaskCoverageCeiling
        let hasFace = signals.faceCount > 0
        // 无脸时只信「占比不过在限」的肤色统计，避免暖木地板 / 棕色织物误判。
        let skinOnly = coverageReliable
            && signals.skinCoverage >= AppConfiguration.Filter.skinCoveragePortraitThreshold

        let isPortrait = hasFace || skinOnly
        let isLandscapeLike = !isPortrait
            && signals.meanLuma >= AppConfiguration.Enhancement.meanLumaThreshold

        switch selection {
        case .neutral:
            return .none
        case .portrait:
            return SceneFlags(
                isPortrait: true,
                prefersLandscapeStyle: false,
                skinCoverageReliable: coverageReliable
            )
        case .landscape:
            return SceneFlags(
                isPortrait: false,
                prefersLandscapeStyle: true,
                skinCoverageReliable: coverageReliable
            )
        case .auto:
            return SceneFlags(
                isPortrait: isPortrait,
                prefersLandscapeStyle: isLandscapeLike,
                skinCoverageReliable: coverageReliable
            )
        }
    }
}
