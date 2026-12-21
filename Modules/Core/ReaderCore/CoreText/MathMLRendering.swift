import Foundation
import JavaScriptCore
import UIKit
import iosMath

enum MathMLLatexConverter {
    static func normalizeLatex(_ latex: String) -> String {
        var result = latex
        result = result.replacingOccurrences(of: "−", with: "-")
        result = result.replacingOccurrences(of: "∕", with: "/")
        result = result.replacingOccurrences(of: "\\hdots", with: "\\ldots")
        result = result.replacingOccurrences(of: "\\blacksquare", with: "\\square")
        result = result.replacingOccurrences(of: "\\subsetneq", with: "\\subset")
        result = replacing(pattern: #"\\overset\{̂\}\{([^{}]+)\}"#, in: result, template: #"\\hat{$1}"#)
        result = replacing(pattern: #"\\underset\{([^{}]+)\}\{\\prod\}"#, in: result, template: #"\\prod_{$1}"#)
        result = replacing(pattern: #"\\left〈"#, in: result, template: #"\\left\\langle "#)
        result = replacing(pattern: #"\\right〉"#, in: result, template: #"\\right\\rangle "#)
        result = replacing(pattern: #"\s+"#, in: result, template: " ")
        result = result
            .replacingOccurrences(of: " {", with: "{")
            .replacingOccurrences(of: "{ ", with: "{")
            .replacingOccurrences(of: " }", with: "}")
            .replacingOccurrences(of: "} ", with: "}")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fallbackText(alt: String?, latex: String) -> String {
        let trimmedAlt = alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedLatex = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAlt.isEmpty,
           trimmedAlt != trimmedLatex,
           trimmedAlt.range(of: "alternative text not available", options: .caseInsensitive) == nil,
           trimmedAlt.count <= 80 {
            return "[\(trimmedAlt)]"
        }
        return "[math]"
    }

    private static func replacing(pattern: String, in string: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return string }
        let range = NSRange(string.startIndex..., in: string)
        return regex.stringByReplacingMatches(in: string, range: range, withTemplate: template)
    }
}

final class MathMLToLatexJSBridge: Sendable {
    static let shared = MathMLToLatexJSBridge()

    private struct State {
        var context: JSContext?
        var loadFailed = false
    }

    /// Every conversion runs its JavaScript on this serial queue, one at a time, as it always
    /// has. The context lives in `state` so the class can be `Sendable`; the lock is only ever
    /// taken on `queue`, so it never contends and does not change which thread runs the JS.
    private let queue = DispatchQueue(label: "com.yuedu.mathml-to-latex")
    private let state = Locked(State())

    func convert(_ mathML: String) -> String? {
        queue.sync { convertOnQueue(mathML) }
    }

    /// `convert` without blocking the caller: the browser engine's chapter preparation
    /// awaits it on the main actor.
    func convertOffMain(_ mathML: String) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.convertOnQueue(mathML)) }
        }
    }

    private func convertOnQueue(_ mathML: String) -> String? {
        state.withLock { state in
            guard let context = Self.preparedContext(&state) else { return nil }
            context.exception = nil
            let namespace = context.objectForKeyedSubscript("MathMLToLaTeX")
            let converter = namespace?.objectForKeyedSubscript("MathMLToLaTeX")
            let value = converter?.invokeMethod("convert", withArguments: [mathML])
            if let exception = context.exception {
                AppLogger.render("[MathML] mathml-to-latex threw \(exception) for \(mathML.prefix(120))")
                return nil
            }
            guard let latex = value?.toString(),
                  !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return latex
        }
    }

    private static func preparedContext(_ state: inout State) -> JSContext? {
        if let context = state.context {
            return context
        }
        guard !state.loadFailed,
              let script = loadBundleScript()
        else {
            state.loadFailed = true
            return nil
        }
        let newContext = JSContext()
        newContext?.exceptionHandler = { context, exception in
            context?.exception = exception
        }
        newContext?.evaluateScript("var console = { error: function(){}, warn: function(){}, log: function(){} };")
        newContext?.evaluateScript(script)
        guard newContext?.exception == nil,
              newContext?.objectForKeyedSubscript("MathMLToLaTeX").isUndefined == false
        else {
            state.loadFailed = true
            return nil
        }
        state.context = newContext
        return newContext
    }

    private static func loadBundleScript() -> String? {
        let bundles = [Bundle.main] + Bundle.allBundles + Bundle.allFrameworks
        for bundle in bundles {
            let url = bundle.url(
                forResource: "MathMLToLaTeX.bundle.min",
                withExtension: "js",
                subdirectory: "Assets"
            ) ?? bundle.url(
                forResource: "MathMLToLaTeX.bundle.min",
                withExtension: "js"
            )
            guard let url,
                  let script = try? String(contentsOf: url, encoding: .utf8)
            else { continue }
            return script
        }
        return nil
    }
}

@MainActor
enum MathMLImageRenderer {
    enum DisplayMode {
        case inline
        case block
    }

    /// A rasterised equation plus the metric needed to align it inline with surrounding text.
    final class Rendered: Sendable {
        let image: UIImage
        /// Absolute height above/below the math baseline in image points. The bitmap is rendered at
        /// exactly `ascent + descent` tall (no label padding), so these map 1:1 onto the raster.
        let ascent: CGFloat
        let descent: CGFloat
        /// Height below the math baseline as a fraction of the image height (0...1). Multiply by the
        /// drawn image height to recover the inline descent, so the math baseline lands on the text
        /// baseline regardless of any later width-scaling the caller applies.
        var descentFraction: CGFloat {
            let total = ascent + descent
            return total > 0 ? max(0, min(1, descent / total)) : 0
        }

        init(image: UIImage, ascent: CGFloat, descent: CGFloat) {
            self.image = image
            self.ascent = ascent
            self.descent = descent
        }
    }

    private static let cache = NSCache<NSString, Rendered>()

    static func render(
        latex: String,
        fontSize: CGFloat,
        textColor: UIColor,
        displayMode: DisplayMode,
        maxWidth: CGFloat,
        displayScale: CGFloat
    ) -> Rendered? {
        let mode: MTMathUILabelMode = displayMode == .block ? .display : .text
        let cacheKey = "\(latex)|\(fontSize)|\(textColor.cacheKey)|\(mode.rawValue)|\(maxWidth)|\(displayScale)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let label = MTMathUILabel()
        label.backgroundColor = .clear
        label.displayErrorInline = false
        label.fontSize = fontSize
        label.textColor = textColor
        label.mode = mode
        label.latex = latex
        guard label.error == nil else { return nil }

        // Force a layout pass so the label materialises its MTMathListDisplay; we then bypass the
        // label entirely for rasterisation. `MTMathUILabel.layoutSubviews` vertically centres the
        // display list and pads short formulas up to a minimum height of fontSize/2, so a `label.draw`
        // screenshot embeds padding the declared baseline metrics know nothing about — short inline
        // formulas would sit visibly below the surrounding text baseline.
        label.frame = CGRect(origin: .zero, size: CGSize(width: 1, height: 1))
        label.setNeedsLayout()
        label.layoutIfNeeded()
        guard let display = label.displayList else { return nil }
        display.textColor = textColor

        let naturalWidth = ceil(max(1, display.width))
        let naturalHeight = max(1, display.ascent + display.descent)
        guard naturalWidth.isFinite, naturalHeight.isFinite else { return nil }

        let widthLimit = max(1, maxWidth)
        let scaleFactor = min(1, widthLimit / naturalWidth)
        let ascent = display.ascent * scaleFactor
        let descent = display.descent * scaleFactor
        let imageSize = CGSize(
            width: ceil(naturalWidth * scaleFactor),
            height: ceil(naturalHeight * scaleFactor)
        )
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = displayScale
        let renderer = UIGraphicsImageRenderer(size: imageSize, format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            UIColor.clear.setFill()
            UIRectFill(CGRect(origin: .zero, size: imageSize))
            cg.saveGState()
            // MTMathListDisplay lays its CoreText glyphs out in a y-up coordinate system (`position`
            // is the baseline origin). UIGraphicsImageRenderer hands us a y-down context, so flip it;
            // the equation would otherwise come out vertically mirrored (upside down).
            cg.translateBy(x: 0, y: imageSize.height)
            cg.scaleBy(x: 1, y: -1)
            cg.scaleBy(x: scaleFactor, y: scaleFactor)
            // Baseline sits exactly `descent` points above the bitmap's bottom edge — matching the
            // ascent/descent this Rendered reports, with no centering padding.
            display.position = CGPoint(x: 0, y: display.descent)
            display.draw(cg)
            cg.restoreGState()
        }
        let rendered = Rendered(image: image, ascent: ascent, descent: descent)
        cache.setObject(rendered, forKey: cacheKey)
        return rendered
    }
}

private extension UIColor {
    var cacheKey: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return "\(red),\(green),\(blue),\(alpha)"
        }
        return description
    }
}
