import CoreGraphics
import Foundation

/// 對話氣泡's plan for a chapter, the same on both engines: which speech becomes a bubble, on
/// which side, how each bubble looks, and which of its characters it hides. The legacy
/// engine marks its attributed string with it (`ReaderDialogueBubbleMarker`); the browser
/// engine splits its paragraphs with it (`ReaderDialogueBubbleSegmenter`).
///
/// Sides alternate per *utterance*, which is only meaningful because speech is split out of
/// its narration first: `「甲。」張三道。「乙。」李四道。` yields two bubbles with their
/// attributions between them, so flipping sides tracks the two speakers. Nothing here
/// identifies who is talking — 左右交替 can be switched off to keep every bubble on one side.
struct ReaderDialogueBubblePlanner {
    /// One run of a paragraph: narration, or a bubble on `side`.
    struct Segment {
        let range: NSRange
        let side: ReaderDialogueBubbleSide?
        var speaker: String?
        var index: Int = 0
    }

    /// How one bubble looks: its side's style with the utterance's variant, resolved to points.
    struct Bubble {
        let sideStyle: ReaderDialogueBubbleSideStyle
        let metrics: ReaderDialogueBubbleMetrics
    }

    let style: ReaderDialogueBubbleStyle
    private var side: ReaderDialogueBubbleSide
    private var bubbleIndex = 0
    /// One speaker, one side, for the whole chapter — the reason a name is read out of the
    /// narration at all.
    private var sidesBySpeaker: [String: ReaderDialogueBubbleSide] = [:]

    init(style: ReaderDialogueBubbleStyle) {
        self.style = style
        side = style.startSide
    }

    /// The paragraph at `paragraphRange` of `ns` as narration and bubbles, in order; nil when
    /// it holds no speech. Paragraphs are planned in reading order, once each.
    mutating func plan(paragraph paragraphRange: NSRange, dialogueRanges: [NSRange], in ns: NSString) -> [Segment]? {
        let segments = ReaderDialogueSegmentation.segments(
            of: paragraphRange,
            dialogueRanges: dialogueRanges,
            in: ns,
            mergesAdjacent: style.mergesAdjacent
        )
        guard segments.contains(where: { $0.isDialogue }) else { return nil }

        var planned: [Segment] = []
        for (offset, segment) in segments.enumerated() {
            guard segment.isDialogue else {
                planned.append(Segment(range: segment.range, side: nil))
                continue
            }
            let speaker = style.showsSpeakerName || style.sidesFollowSpeaker
                ? ReaderDialogueSegmentation.speaker(forSegmentAt: offset, in: segments, ns: ns)
                : nil

            let resolvedSide: ReaderDialogueBubbleSide
            if style.sidesFollowSpeaker, let speaker {
                if let known = sidesBySpeaker[speaker] {
                    resolvedSide = known
                } else {
                    resolvedSide = side
                    sidesBySpeaker[speaker] = side
                    if style.alternatesSides { side = side.opposite }
                }
            } else {
                resolvedSide = side
                if style.alternatesSides { side = side.opposite }
            }

            planned.append(Segment(range: segment.range, side: resolvedSide, speaker: speaker, index: bubbleIndex))
            bubbleIndex += 1
        }
        return planned
    }

    /// How the bubble of an utterance looks. Palette and sticker are per utterance, derived
    /// from the line's own text so the same line always looks the same.
    static func bubble(
        side: ReaderDialogueBubbleSide,
        speaker: String?,
        index: Int,
        text: String,
        style: ReaderDialogueBubbleStyle,
        columnWidth: CGFloat,
        bodyFontSize: CGFloat
    ) -> Bubble {
        let variant = ReaderDialogueBubbleVariantResolver.variant(
            style.side(side).variants,
            text: text,
            index: index
        )
        var resolved = style.side(side)
        if let variant {
            resolved.fillHex = variant.fillHex
            resolved.borderHex = variant.borderHex ?? resolved.borderHex
            resolved.textHex = variant.textHex ?? resolved.textHex
        }
        let decoration = ReaderDialogueBubbleVariantResolver.decoration(
            resolved.decoration,
            kindOverride: variant?.decorationKind,
            text: text,
            index: index
        )
        return Bubble(
            sideStyle: resolved,
            metrics: ReaderDialogueBubbleMetrics(
                sideStyle: resolved,
                style: style,
                side: side,
                columnWidth: columnWidth,
                bodyFontSize: bodyFontSize,
                speakerName: style.showsSpeakerName ? (speaker ?? resolved.name) : nil,
                decoration: decoration
            )
        )
    }

    /// The quote marks in a bubble's `range`, which 去掉引號 hides: the bubble already says
    /// "this is speech". Hidden, never deleted, so selection, copy, search and TTS read the
    /// text as the author wrote it.
    static func quoteMarks(in range: NSRange, of ns: NSString) -> [NSRange] {
        (range.location..<NSMaxRange(range)).compactMap { index in
            DialogueHighlighter.isQuoteMark(ns.character(at: index)) ? NSRange(location: index, length: 1) : nil
        }
    }

    /// The punctuation that opens narration continuing after a bubble (`「好」，然後…`),
    /// which would otherwise open a line with a comma: hidden the way the quote marks are.
    static func leadingConnectives(of range: NSRange, in ns: NSString) -> [NSRange] {
        var result: [NSRange] = []
        for index in range.location..<NSMaxRange(range) {
            guard let scalar = Unicode.Scalar(ns.character(at: index)),
                  ReaderDialogueSegmentation.connectors.contains(scalar), scalar != "\n" else { break }
            result.append(NSRange(location: index, length: 1))
        }
        return result
    }
}

/// A bubble's ratios resolved into points for one column width and body size.
struct ReaderDialogueBubbleMetrics: Equatable, Sendable {
    let columnWidth: CGFloat
    let bodyFontSize: CGFloat
    let maxWidth: CGFloat
    let sideInset: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let spacing: CGFloat
    let cornerRadius: CGFloat
    let borderWidth: CGFloat
    let tail: Tail?
    let avatar: Avatar?
    /// Speaker label above the bubble, already resolved to points.
    let name: String?
    let nameFontSize: CGFloat
    let decoration: Decoration?

    struct Decoration: Equatable, Sendable {
        let kind: ReaderDialogueBubbleDecorationKind
        let anchor: ReaderDialogueBubbleAnchor
        let size: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat
        let jitter: CGFloat
        let rotationDegrees: CGFloat
        let colorHex: UInt32
        let opacity: CGFloat
        let isOutside: Bool
    }

    /// Vertical room the label needs above the bubble, zero when there is none.
    var nameHeight: CGFloat { name == nil ? 0 : nameFontSize * 1.35 }

    struct Tail: Equatable, Sendable {
        let width: CGFloat
        let height: CGFloat
        let outside: CGFloat
        let bottomOffset: CGFloat
    }

    struct Avatar: Equatable, Sendable {
        let assetID: UUID
        let size: CGFloat
        let gap: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat
        let cornerRadius: CGFloat
        let backgroundHex: UInt32?
        let borderHex: UInt32?
        let borderWidth: CGFloat
    }

    /// Distance from the bubble's own side of the column to the first glyph:
    /// the gap, the avatar, whatever the tail hangs outside, and the padding.
    var nearTextInset: CGFloat {
        // The avatar sits beside the bubble, the tail hangs off it; the sticker
        // may overhang too. Whatever needs room outside the box is reserved
        // here, because the paragraph indents are the only thing that can.
        let avatarInset = avatar.map { $0.size + $0.gap + max(0, $0.offsetX) } ?? 0
        let decorationInset = decoration.map { $0.isOutside ? $0.size * 0.62 : 0 } ?? 0
        return sideInset + avatarInset
            + max(max(0, tail?.outside ?? 0), decorationInset)
            + horizontalPadding
    }

    /// Where the bubble's own near edge sits, measured from the column edge.
    var bubbleNearInset: CGFloat {
        nearTextInset - horizontalPadding
    }

    init(
        sideStyle: ReaderDialogueBubbleSideStyle,
        style: ReaderDialogueBubbleStyle,
        side: ReaderDialogueBubbleSide,
        columnWidth: CGFloat,
        bodyFontSize: CGFloat,
        speakerName: String? = nil,
        decoration resolvedDecoration: ReaderDialogueBubbleVariantResolver.ResolvedDecoration? = nil
    ) {
        let em = bodyFontSize
        self.columnWidth = columnWidth
        self.bodyFontSize = em
        sideInset = columnWidth * CGFloat(style.sideInsetRatio)
        maxWidth = columnWidth * CGFloat(style.maxWidthRatio)
        horizontalPadding = em * CGFloat(style.horizontalPaddingEm)
        verticalPadding = em * CGFloat(style.verticalPaddingEm)
        spacing = em * CGFloat(style.spacingEm)
        cornerRadius = em * CGFloat(sideStyle.cornerRadiusEm)
        borderWidth = em * CGFloat(sideStyle.borderWidthEm)
        tail = sideStyle.tail.map {
            Tail(
                width: em * CGFloat($0.widthEm),
                height: em * CGFloat($0.heightEm),
                outside: em * CGFloat($0.outsideEm),
                bottomOffset: em * CGFloat($0.bottomOffsetEm)
            )
        }
        name = speakerName
        nameFontSize = em * 0.75
        decoration = resolvedDecoration.map {
            Decoration(
                kind: $0.kind,
                anchor: $0.anchor,
                size: em * CGFloat($0.sizeEm),
                offsetX: em * CGFloat($0.offsetXEm),
                offsetY: em * CGFloat($0.offsetYEm),
                jitter: em * CGFloat($0.jitterEm),
                rotationDegrees: CGFloat($0.rotationDegrees),
                colorHex: $0.colorHex,
                opacity: CGFloat($0.opacity),
                isOutside: $0.isOutside
            )
        }
        avatar = sideStyle.avatar.map {
            Avatar(
                assetID: $0.assetID,
                size: em * CGFloat($0.sizeEm),
                gap: em * CGFloat($0.gapEm),
                offsetX: em * CGFloat($0.offsetXEm),
                offsetY: em * CGFloat($0.offsetYEm),
                cornerRadius: em * CGFloat($0.sizeEm) * CGFloat($0.cornerRadiusRatio),
                backgroundHex: $0.backgroundHex,
                borderHex: $0.borderHex,
                borderWidth: em * CGFloat($0.borderWidthEm)
            )
        }
    }
}
