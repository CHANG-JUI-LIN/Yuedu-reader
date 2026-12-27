import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Turns a `ReaderBarLayout` plus a content snapshot into something
/// `ReaderBarRenderer` can draw.
///
/// Everything that needs the main actor happens here — the presentation resolver,
/// the SVG asset store, battery rasterization — so that the model handed to
/// the page (`BrowserLayoutPageView.draw`, `DisplayListRenderer.render`) is inert.
///
/// Owns the image cache because imported batteries rasterize asynchronously. A
/// field whose template has not landed yet resolves to the system battery rather
/// than a gap, exactly as the SwiftUI bar did, and `onAssetLoaded` asks the reader
/// to redraw once the real one arrives.
@MainActor
final class ReaderBarRenderModelBuilder {

    /// Fired when an imported battery finishes rasterizing, so pages that drew the
    /// system fallback can be redrawn. Set by `ReaderView`.
    var onAssetLoaded: (() -> Void)?

    private struct ImportedKey: Hashable {
        let assetID: UUID
        let levelBucket: Int
        let isCharging: Bool
        let colorHex: String
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private var importedBatteries: [ImportedKey: PlatformImage] = [:]
    private var inFlightImports: Set<ImportedKey> = []

    // MARK: - Building

    func model(
        for bar: ReaderBar,
        layout: ReaderBarLayout,
        content: ReaderOverlayContentSnapshot,
        readerTextColor: PlatformColor,
        horizontalPadding: CGFloat,
        svgAssetStore: ReaderOverlaySVGAssetStore?,
        userInterfaceStyle: PlatformInterfaceStyle,
        displayScale: CGFloat,
        bodyFontPostScriptName: String?
    ) -> ReaderBarRenderModel {
        ReaderBarModelResolver.model(
            for: bar,
            layout: layout,
            content: content,
            readerTextColor: readerTextColor,
            horizontalPadding: horizontalPadding,
            userInterfaceStyle: userInterfaceStyle,
            bodyFontPostScriptName: bodyFontPostScriptName
        ) { field, style in
            let colorHex = ReaderOverlayPresentationResolver.rgbaHex(
                style.color, userInterfaceStyle: userInterfaceStyle
            ) ?? "#000000FF"
            guard let key = importedBatteryKey(
                for: field, content: content, style: style, colorHex: colorHex, displayScale: displayScale
            ) else { return nil }
            guard let image = importedBatteries[key] else {
                requestImportedBattery(key, svgAssetStore: svgAssetStore, style: style)
                return nil
            }
            return (key.assetID, image)
        }
    }

    // MARK: - Battery images

    private func importedBatteryKey(
        for field: ReaderBarField,
        content: ReaderOverlayContentSnapshot,
        style: ReaderOverlayResolvedStyle,
        colorHex: String,
        displayScale: CGFloat
    ) -> ImportedKey? {
        guard field.kind == .battery,
              field.effectiveConfiguration.normalized.batteryVisual == .importedSVG,
              let assetID = field.effectiveConfiguration.normalized.svgAssetID,
              displayScale.isFinite, displayScale >= 0.5, displayScale <= 4
        else {
            return nil
        }

        let level = ReaderBatteryValueResolver.resolve(
            rawLevel: content.batteryLevel ?? -1,
            isCharging: content.isCharging
        ).level ?? 0
        let size = ReaderBarRenderer.imageSize(font: style.font)
        let pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        guard pixels.width.isFinite, pixels.height.isFinite,
              pixels.width > 0, pixels.height > 0,
              pixels.width <= 4096, pixels.height <= 4096
        else {
            return nil
        }

        return ImportedKey(
            assetID: assetID,
            levelBucket: Int((level * 100).rounded()),
            isCharging: content.isCharging,
            colorHex: colorHex,
            pixelWidth: Int(pixels.width.rounded()),
            pixelHeight: Int(pixels.height.rounded())
        )
    }

    private func requestImportedBattery(
        _ key: ImportedKey,
        svgAssetStore: ReaderOverlaySVGAssetStore?,
        style: ReaderOverlayResolvedStyle
    ) {
        guard let svgAssetStore, !inFlightImports.contains(key) else { return }
        inFlightImports.insert(key)
        Task { @MainActor [weak self] in
            defer { self?.inFlightImports.remove(key) }
            do {
                let resolution = try await svgAssetStore.resolveTemplate(for: key.assetID)
                guard case .template(let template) = resolution else { return }
                let image = try await SVGWebViewRasterizer.shared.renderBattery(
                    template: template,
                    level: Double(key.levelBucket) / 100,
                    isCharging: key.isCharging,
                    colorHex: key.colorHex,
                    pixelSize: CGSize(width: key.pixelWidth, height: key.pixelHeight),
                    displayScale: CGFloat(key.pixelWidth) / max(1, ReaderBarRenderer.imageSize(font: style.font).width)
                )
                guard let image, let self else { return }
                self.importedBatteries[key] = image
                self.onAssetLoaded?()
            } catch {
                // Missing, corrupt or unrenderable templates deliberately keep the
                // system battery. An unreadable asset must not blank the bar.
            }
        }
    }

    /// Colour and font changes invalidate every cached image.
    func invalidate() {
        importedBatteries.removeAll()
    }
}
