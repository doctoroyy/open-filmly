import CoreText
import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 基于 CoreText 测量关键 HUD、时间码、胶囊标签与操作按钮在最坏情况文本下的排版宽度，
/// 防止窄定宽容器引发的文字折行（如 "100\n%"）或按钮截断回归。
final class UiTypographyMetricsTests: XCTestCase {
    private enum FontWeight {
        case regular
        case medium
        case semibold
        case bold

        var ctWeightValue: Double {
            switch self {
            case .regular: return 0.0
            case .medium: return 0.23
            case .semibold: return 0.3
            case .bold: return 0.4
            }
        }
    }

    /// 使用 CoreText 构造与 SwiftUI `.system(size:weight:)` 一致的字体并测量单行排版宽度。
    private func measureWidth(
        _ text: String,
        size: CGFloat,
        weight: FontWeight = .regular,
        monospacedDigits: Bool = false
    ) -> CGFloat {
        let baseFont = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)

        var attributes: [CFString: Any] = [
            kCTFontTraitsAttribute: [
                kCTFontWeightTrait: weight.ctWeightValue
            ]
        ]
        if monospacedDigits {
            attributes[kCTFontFeatureSettingsAttribute] = [
                [
                    kCTFontFeatureTypeIdentifierKey: Int(kNumberSpacingType),
                    kCTFontFeatureSelectorIdentifierKey: Int(kMonospacedNumbersSelector)
                ]
            ]
        }

        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateCopyWithAttributes(baseFont, size, nil, descriptor)
        let attrString = CFAttributedStringCreate(
            nil,
            text as CFString,
            [kCTFontAttributeName: font] as CFDictionary
        )!
        let line = CTLineCreateWithAttributedString(attrString)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        return ceil(CGFloat(width))
    }

    func testPlayerVerticalHudPercentFitsWithin46pt() {
        // PlayerVerticalHud 百分比在最宽数字 "100%"（12.5pt bold 等宽数字）下必须稳妥容纳于 minWidth = 46pt 内
        let measured = measureWidth("100%", size: 12.5, weight: .bold, monospacedDigits: true)
        XCTAssertLessThan(measured, 46.0, "100% 宽度 \(measured)pt 超过最小容器宽度 46pt")
    }

    func testPlayerTimecodesFitWithinMobileAndDesktopContainers() {
        // 最长常见影视时间码 "9:59:59" 在 12pt medium 等宽数字下需容纳于移动端 58pt 与桌面端 64pt 内
        let worstTimecode = measureWidth("9:59:59", size: 12.0, weight: .medium, monospacedDigits: true)
        XCTAssertLessThan(worstTimecode, 58.0, "时间码 \(worstTimecode)pt 超过移动端 minWidth 58pt")
        XCTAssertLessThan(worstTimecode, 64.0, "时间码 \(worstTimecode)pt 超过桌面端 minWidth 64pt")
    }

    func testPlayerSeekHudFitsWithoutWrappingWithinMinWidth216() {
        // Seek HUD 文本 "9:59:59 / 9:59:59"（15pt bold）在扣除左右内边距 36pt 后需小于 180pt
        let measured = measureWidth("9:59:59 / 9:59:59", size: 15.0, weight: .bold, monospacedDigits: true)
        XCTAssertLessThan(measured, 216.0 - 36.0, "Seek HUD 文本宽度 \(measured)pt 超过可用内容宽度 180pt")
    }

    func testTransferRateAndStatusPillsHaveSafeBounds() {
        let rateWidth = measureWidth("999.9 MB/s", size: 12.0, weight: .semibold, monospacedDigits: true)
        XCTAssertLessThan(rateWidth, 96.0)
    }

    func testActionButtonsAndEpisodeBadgesRemainSingleLineWithinReasonableCaps() {
        for label in ["继续播放", "从头播放", "立即播放"] {
            let w = measureWidth(label, size: 15.0, weight: .bold)
            XCTAssertLessThan(w, 80.0, "按钮 \(label) 测量宽度 \(w)pt 异常")
        }
        let episodeBadge = measureWidth("S12E24", size: 11.0, weight: .bold, monospacedDigits: true)
        XCTAssertLessThan(episodeBadge, 64.0)
    }
}
