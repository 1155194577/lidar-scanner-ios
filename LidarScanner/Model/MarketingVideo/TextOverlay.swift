import CoreGraphics
import CoreImage
import CoreText
import Foundation
import UIKit

/// Where the title block sits.
enum OverlayPosition: String, CaseIterable, Codable {
    case top
    case bottom
}

/// Draws the text layer that is composited over each rendered frame.
enum TextOverlay {
    /// Region inside which text must stay for the given output size:
    /// 9:16 (portrait) keeps clear of the top 10% and bottom 20% platform UI;
    /// other aspects use 5% margins.
    ///
    /// The rectangle is in image coordinates with the origin at the top left, matching how
    /// platform UI insets are described. `CGContext` draws from the bottom left, so convert
    /// with `y = size.height - rect.maxY` before drawing.
    static func safeArea(for size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let portrait = abs(size.width / size.height - 9.0 / 16.0) < 0.01
        let horizontal = portrait ? 0 : size.width * 0.05
        let top = size.height * (portrait ? 0.10 : 0.05)
        let bottom = size.height * (portrait ? 0.20 : 0.05)
        return CGRect(x: horizontal, y: top, width: size.width - 2 * horizontal,
                      height: size.height - top - bottom)
    }

    /// Largest font size (capped at `maximum`) such that `text` fits on one line in `width`.
    static func fontSizeFitting(_ text: String, in width: CGFloat, maximum: CGFloat,
                                font: UIFont = .systemFont(ofSize: 64, weight: .bold)) -> CGFloat {
        guard width > 0, maximum > 0 else { return 0 }
        let string = text as NSString
        func fits(_ size: CGFloat) -> Bool {
            string.size(withAttributes: [.font: font.withSize(size)]).width <= width
        }
        if fits(maximum) { return maximum }
        var low: CGFloat = 0, high = maximum
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return low
    }

    /// Transparent image of `size` with the title, optional subtitle and optional
    /// "Scanned with LiDAR Scanner" watermark drawn inside the safe area.
    /// The title is white with a soft shadow; the watermark is 60% opacity in the bottom corner above the safe area.
    static func render(title: String, subtitle: String?, position: OverlayPosition,
                       watermark: Bool, size: CGSize) -> CIImage {
        guard size.width >= 1, size.height >= 1 else {
            return CIImage(color: CIColor.clear).cropped(to: CGRect(origin: .zero, size: size))
        }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return CIImage(color: CIColor.clear).cropped(to: CGRect(origin: .zero, size: size))
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let safe = safeArea(for: size)
        // CGContext has a bottom-left origin; safeArea is expressed from the top left.
        let area = CGRect(x: safe.minX, y: size.height - safe.maxY, width: safe.width, height: safe.height)

        let maximumTitle = size.width * 0.09
        let titleSize = fontSizeFitting(title, in: safe.width, maximum: maximumTitle)
        let titleLine = title.isEmpty ? nil : makeLine(title, font: .systemFont(ofSize: max(1, titleSize), weight: .bold),
                                                      color: .white)
        var subtitleLine: Line?
        if let subtitle, !subtitle.isEmpty {
            let subtitleSize = fontSizeFitting(subtitle, in: safe.width, maximum: max(1, titleSize * 0.6),
                                               font: .systemFont(ofSize: 64, weight: .regular))
            subtitleLine = makeLine(subtitle, font: .systemFont(ofSize: max(1, subtitleSize), weight: .regular),
                                    color: UIColor.white.withAlphaComponent(0.9))
        }

        let gap = max(4, titleSize * 0.12)
        switch position {
        case .top:
            var baseline = area.maxY - ((titleLine ?? subtitleLine)?.ascent ?? 0)
            if let titleLine {
                draw(titleLine, centeredIn: area, baseline: baseline, in: context, shadow: true)
                baseline -= titleLine.descent + gap + (subtitleLine?.ascent ?? 0)
            }
            if let subtitleLine {
                draw(subtitleLine, centeredIn: area, baseline: baseline, in: context)
            }
        case .bottom:
            var baseline = area.minY + ((subtitleLine ?? titleLine)?.descent ?? 0)
            if let subtitleLine {
                draw(subtitleLine, centeredIn: area, baseline: baseline, in: context)
                baseline += subtitleLine.ascent + gap + (titleLine?.descent ?? 0)
            }
            if let titleLine {
                draw(titleLine, centeredIn: area, baseline: baseline, in: context, shadow: true)
            }
        }

        if watermark {
            let maximum = size.width * 0.028
            let watermarkSize = fontSizeFitting(watermarkText, in: area.width, maximum: maximum,
                                                font: .systemFont(ofSize: 64, weight: .semibold))
            let line = makeLine(watermarkText, font: .systemFont(ofSize: max(1, watermarkSize), weight: .semibold),
                                color: UIColor.white.withAlphaComponent(0.6))
            context.textPosition = CGPoint(x: area.maxX - line.width, y: area.minY + line.descent)
            CTLineDraw(line.line, context)
        }

        guard let image = context.makeImage() else {
            return CIImage(color: CIColor.clear).cropped(to: CGRect(origin: .zero, size: size))
        }
        return CIImage(cgImage: image)
    }

    private static let watermarkText = "Scanned with LiDAR Scanner"

    private struct Line {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    private static func makeLine(_ text: String, font: UIFont, color: UIColor) -> Line {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return Line(line: line, width: width, ascent: ascent, descent: descent)
    }

    private static func draw(_ line: Line, centeredIn area: CGRect, baseline: CGFloat, in context: CGContext,
                             shadow: Bool = false) {
        if shadow {
            context.setShadow(offset: CGSize(width: 0, height: -max(1, line.ascent * 0.05)),
                              blur: max(2, line.ascent * 0.12),
                              color: UIColor.black.withAlphaComponent(0.7).cgColor)
        }
        context.textPosition = CGPoint(x: area.midX - line.width / 2, y: baseline)
        CTLineDraw(line.line, context)
        if shadow { context.setShadow(offset: .zero, blur: 0, color: nil) }
    }
}
