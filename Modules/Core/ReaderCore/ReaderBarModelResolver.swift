import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// Turns a `ReaderBarLayout` plus what the page says into something `ReaderBarRenderer` can
/// draw: which fields each slot holds, their text, font and colour, and what VoiceOver reads.
/// The iOS app adds its imported battery pictures (`ReaderBarRenderModelBuilder`).
@MainActor
enum ReaderBarModelResolver {
    /// - Parameter importedBattery: the picture a battery field that wears an imported template is
    ///   drawn with, nil for the system battery.
    static func model(
        for bar: ReaderBar,
        layout: ReaderBarLayout,
        content: ReaderOverlayContentSnapshot,
        readerTextColor: PlatformColor,
        horizontalPadding: CGFloat,
        userInterfaceStyle: PlatformInterfaceStyle,
        bodyFontPostScriptName: String?,
        importedBattery: (ReaderBarField, ReaderOverlayResolvedStyle) -> (assetID: UUID, image: PlatformImage)? = { _, _ in nil }
    ) -> ReaderBarRenderModel {
        let layout = layout.resolved(isChapterOpening: content.pageScope == .chapterOpening)
        let margins = bar == .header ? layout.headerMargins : layout.footerMargins
        let style = ReaderBarStyleResolver.resolve(
            layout.style,
            readerTextColor: readerTextColor,
            userInterfaceStyle: userInterfaceStyle,
            bodyFontPostScriptName: bodyFontPostScriptName
        )
        let barSlots = ReaderBarSlot.slots(in: bar)
        let slots = barSlots.map { slot in
            layout.fields(in: slot).compactMap { field in
                var fieldStyle = layout.style
                fieldStyle.color = field.effectiveColor ?? layout.style.color
                let resolved = ReaderBarStyleResolver.resolve(
                    fieldStyle,
                    readerTextColor: readerTextColor,
                    userInterfaceStyle: userInterfaceStyle,
                    bodyFontPostScriptName: bodyFontPostScriptName
                )
                return self.field(field, content: content, style: resolved,
                                  battery: importedBattery(field, resolved))
            }
        }

        return ReaderBarRenderModel(
            bar: bar,
            slots: slots,
            font: style.font,
            color: style.color,
            opacity: style.opacity,
            horizontalPadding: horizontalPadding,
            showsDivider: bar == .header ? layout.showsHeaderDivider : layout.showsFooterDivider,
            accessibilityValue: Self.accessibilityValue(
                slots: barSlots,
                layout: layout,
                content: content
            ),
            leftPadding: margins.left.map { CGFloat($0) },
            rightPadding: margins.right.map { CGFloat($0) },
            showsComponentSeparators: layout.showsComponentSeparators,
            syntheticBoldOffset: style.syntheticBoldOffset
        )
    }

    /// Reads the bar the way it looks: slot order, then field order within a slot.
    private static func accessibilityValue(
        slots: [ReaderBarSlot],
        layout: ReaderBarLayout,
        content: ReaderOverlayContentSnapshot
    ) -> String {
        slots
            .flatMap { layout.fields(in: $0) }
            .compactMap { field in
                let presentation = ReaderOverlayPresentationResolver.resolve(
                    kind: field.kind,
                    configuration: field.effectiveConfiguration,
                    snapshot: content
                )
                guard !presentation.accessibilityValue.isEmpty else { return nil }
                return "\(presentation.accessibilityLabel) \(presentation.accessibilityValue)"
            }
            .joined(separator: localized("、"))
    }

    /// A field that resolves to empty text is dropped rather than drawn, so a book
    /// with no title or a chapter with no name does not leave a separator dot
    /// hanging with nothing on one side of it.
    private static func field(
        _ field: ReaderBarField,
        content: ReaderOverlayContentSnapshot,
        style: ReaderOverlayResolvedStyle,
        battery: (assetID: UUID, image: PlatformImage)?
    ) -> ReaderBarRenderModel.Field? {
        let presentation = ReaderOverlayPresentationResolver.resolve(
            kind: field.kind,
            configuration: field.effectiveConfiguration,
            snapshot: content,
            availableSVGAssetIDs: battery.map { [$0.assetID] } ?? []
        )

        switch presentation.content {
        case .text(let value):
            return value.isEmpty ? nil : .text(value, color: style.color)
        case .progress(let value):
            return .progress(value, color: style.color)
        case .systemBattery(let level, let isCharging, let percentage):
            return .battery(level: level, isCharging: isCharging, percentage: percentage, color: style.color)
        case .importedBattery(_, let percentage):
            guard let battery else { return nil }
            return .image(battery.image, percentage: percentage, color: style.color)
        }
    }
}
