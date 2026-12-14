import YueduCoreText
import YueduCoreTextTypography
import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import ReadiumShared

/// EPUB style resolver: encapsulates CSS @import inlining, @font-face fetching, and font registration logic.
/// Keeps CoreTextPageEngine focused on layout without directly handling CSS or font downloads.
@MainActor
final class EPUBStyleResolver {

    private struct FontFaceDefinition {
        let alias: String
        let weight: Int
        let italic: Bool
        let resolvedURL: String
        /// False when the face's `unicode-range` holds marks only: see `RegisteredFontFace.isPrimaryCandidate`.
        var coversText = true
    }

    struct RegisteredFontFace {
        let alias: String
        let familyName: String
        let postScriptName: String
        var weight: Int = 400
        var isItalic: Bool = false
        /// False for a face its `@font-face` limits, by `unicode-range`, to marks: characters
        /// that include neither the space nor any letter, kana, Han or hangul
        /// (`unicodeRangeCoversText`). CSS Fonts 4 §5.2: a face whose range leaves out the
        /// space is not the "first available font", the one a line's height and a ruby's size
        /// are measured from. 草枕 embeds a seven-glyph font for dashes (`unicode-range:
        /// U+2013-2016`) and lists it first in `font-family`; taken as the primary font, its
        /// metrics set every line of the book.
        ///
        /// Narrower than the rule: a subset of a text face (`U+4E00-9FFF`, no space) stays a
        /// primary candidate. A font cascade draws a character in a later font only when the
        /// earlier ones lack it, so moving such a face behind the next family would stop it
        /// drawing anything that family also has.
        var isPrimaryCandidate = true
    }

    private let resourceProvider: any BookResourceProvider
    private let fontRegistrationService: any FontRegistrationServicing
    /// Representative face per alias (the first registered), used for CSS `font-family` rewriting.
    private(set) var registeredFontFaces: [String: RegisteredFontFace] = [:]
    /// Every registered variant per alias — one entry per `@font-face` weight/style. Lets resolution
    /// pick the closest match instead of collapsing a multi-face family (separate light / bold /
    /// italic `@font-face` blocks) down to whichever happened to register first.
    private(set) var registeredFontVariants: [String: [RegisteredFontFace]] = [:]
    private var registeredFontFileURLs: [String: URL] = [:]
    private var registeredFontAssets: [String: FontRegistrationResult] = [:]
    private var pendingFontFaces: [String: [FontFaceDefinition]] = [:]
    private var failedFontResourceURLs: Set<String> = []
    struct ProcessedStylesheet {
        let text: String
        let diagnostics: [String]
    }
    private var processedStylesheetCache: [String: ProcessedStylesheet] = [:]

    init(
        resourceProvider: any BookResourceProvider,
        fontRegistrationService: any FontRegistrationServicing
    ) {
        self.resourceProvider = resourceProvider
        self.fontRegistrationService = fontRegistrationService
    }

    nonisolated func cleanupFontFiles() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let service = self.fontRegistrationService
            for url in self.registeredFontFileURLs.values {
                service.cleanupTemporaryFile(at: url)
            }
        }
    }

    // MARK: - Main Entry Point

    func processStylesheet(_ cssText: String, cssHref: String, chapterHref: String) async -> String {
        await processStylesheetResult(cssText, cssHref: cssHref, chapterHref: chapterHref).text
    }

    /// Identity is independent of the URL base. Authored inline style nodes
    /// need distinct cache entries while Current keeps its historical key.
    func processStylesheetResult(
        _ cssText: String, cssHref: String, chapterHref: String, cacheIdentity: String? = nil
    ) async -> ProcessedStylesheet {
        let cacheKey = cacheIdentity.map { "authored:\($0)" }
            ?? (cssHref.isEmpty ? "inline:\(chapterHref)" : cssHref)
        if let cached = processedStylesheetCache[cacheKey] {
            return cached
        }

        var diagnostics: [String] = []
        let withImports = await inlineLocalImports(
            from: cssText, cssHref: cssHref, chapterHref: chapterHref, visited: [cssHref],
            diagnostics: &diagnostics
        )
        let fontFaces = extractFontFaces(from: withImports, cssHref: cssHref, chapterHref: chapterHref)
        if !fontFaces.isEmpty {
            AppLogger.parse("[EPUBStyleResolver] discovered font faces: \(fontFaces.map { $0.alias })")
        }
        for fontFace in fontFaces {
            let definitions = pendingFontFaces[fontFace.alias] ?? []
            if !definitions.contains(where: {
                $0.weight == fontFace.weight
                    && $0.italic == fontFace.italic
                    && $0.resolvedURL == fontFace.resolvedURL
            }) {
                pendingFontFaces[fontFace.alias, default: []].append(fontFace)
            }
        }

        let stripped = stripFontFaceBlocks(from: withImports)
        let processed = rewriteResourceURLs(in: stripped, cssHref: cssHref)
        let result = ProcessedStylesheet(text: processed, diagnostics: diagnostics)
        processedStylesheetCache[cacheKey] = result
        return result
    }

    /// Browser-style lazy font loading: stylesheet parsing only records `@font-face` descriptors.
    /// Once cascade matching has produced the chapter AST, fetch and register the families that the
    /// chapter actually references. Local publication resources are immutable, so failed URLs are
    /// negatively cached for the lifetime of this resolver.
    func registerFontFaces(requests: Set<ResolvedFontRequest>) async {
        for request in requests.sorted(by: Self.fontRequestSort) {            let alias = Self.normalizeFontName(request.family)
            guard !alias.isEmpty else { continue }

            let definitions = (pendingFontFaces[alias] ?? []).sorted {
                Self.fontMatchScore(weight: $0.weight, italic: $0.italic, request: request)
                    < Self.fontMatchScore(weight: $1.weight, italic: $1.italic, request: request)
            }
            guard !definitions.isEmpty else { continue }

            var registeredScore = (registeredFontVariants[alias] ?? []).map {
                Self.fontMatchScore(weight: $0.weight, italic: $0.isItalic, request: request)
            }.min()

            for fontFace in definitions {
                let candidateScore = Self.fontMatchScore(
                    weight: fontFace.weight,
                    italic: fontFace.italic,
                    request: request
                )
                if let registeredScore, registeredScore <= candidateScore {
                    break
                }
                guard !failedFontResourceURLs.contains(fontFace.resolvedURL),
                      let fontURL = URL(string: fontFace.resolvedURL),
                      resourceProvider.resourceAvailability(for: fontURL) != false
                else {
                    failedFontResourceURLs.insert(fontFace.resolvedURL)
                    continue
                }

                let registeredFont: FontRegistrationResult
                if let cached = registeredFontAssets[fontFace.resolvedURL] {
                    registeredFont = cached
                } else {
                    let variantDetail = "\(alias)|\(fontFace.weight)|\(fontFace.italic ? "i" : "n")"
                    let response = try? await SourcePerfTrace.spanAsync(
                        "epub.font.fetch",
                        variantDetail
                    ) {
                        try await resourceProvider.response(for: fontURL)
                    }
                    guard let response else {
                        failedFontResourceURLs.insert(fontFace.resolvedURL)
                        AppLogger.parse("[EPUBStyleResolver] font resource FAILED alias=\(variantDetail)")
                        continue
                    }
                    let assetKey = Self.fontAssetKey(for: fontFace.resolvedURL)
                    let result = SourcePerfTrace.span(
                        "epub.font.register",
                        variantDetail
                    ) {
                        fontRegistrationService.registerFont(
                            data: response.data,
                            alias: assetKey,
                            existingTempURL: registeredFontFileURLs[fontFace.resolvedURL]
                        )
                    }
                    guard let result else {
                        failedFontResourceURLs.insert(fontFace.resolvedURL)
                        AppLogger.parse("[EPUBStyleResolver] font registration FAILED alias=\(variantDetail)")
                        continue
                    }
                    registeredFontAssets[fontFace.resolvedURL] = result
                    if let tempFileURL = result.tempFileURL {
                        registeredFontFileURLs[fontFace.resolvedURL] = tempFileURL
                    }
                    registeredFont = result
                }

                let face = RegisteredFontFace(
                    alias: alias,
                    familyName: registeredFont.familyName,
                    postScriptName: registeredFont.postScriptName,
                    weight: fontFace.weight,
                    isItalic: fontFace.italic,
                    isPrimaryCandidate: fontFace.coversText
                )
                if !(registeredFontVariants[alias] ?? []).contains(where: {
                    $0.weight == face.weight && $0.isItalic == face.isItalic
                }) {
                    registeredFontVariants[alias, default: []].append(face)
                }
                if registeredFontFaces[alias] == nil {
                    registeredFontFaces[alias] = face
                }
                registeredScore = candidateScore
                AppLogger.parse("[EPUBStyleResolver] registered font alias=\(alias) weight=\(fontFace.weight) italic=\(fontFace.italic) -> family=\(registeredFont.familyName) ps=\(registeredFont.postScriptName)")
                break
            }
        }
    }

    /// Preserves eager preparation for direct, pre-migration corpus diagnostics.
    /// Production Browser admission passes its computed-style demand to
    /// registerFontFaces instead; rejected chapters never prepare Browser fonts.
    func registerAllPendingFontFaces() async {
        let aliases = Array(pendingFontFaces.keys)
        var requests = Set<ResolvedFontRequest>()
        for alias in aliases {
            requests.insert(ResolvedFontRequest(family: alias, weight: 400, italic: false))
            requests.insert(ResolvedFontRequest(family: alias, weight: 700, italic: false))
        }
        await registerFontFaces(requests: requests)
    }

    /// The faces registered so far, as a value any thread may resolve from — the only way
    /// fonts are resolved. Browser layout and the CoreText renderer both resolve off the main
    /// thread: a chapter takes this after its requested faces are registered, while other
    /// chapters keep registering on the main actor without touching what it reads.
    var registeredFonts: RegisteredFonts {
        RegisteredFonts(faces: registeredFontFaces, variants: registeredFontVariants)
    }

    struct RegisteredFonts: @unchecked Sendable {
        let faces: [String: RegisteredFontFace]
        let variants: [String: [RegisteredFontFace]]

        nonisolated func resolve(families: [String], weight: Int, italic: Bool, size: CGFloat) -> PlatformFont? {
            let normalizedFamilies = families
                .map(EPUBStyleResolver.normalizeFontName)
                .filter { !$0.isEmpty }
            // No CSS font-family means "use the reader default", not a failed embedded
            // font lookup. Logging this normal path produced hundreds of false ERROR
            // entries per chapter in exported diagnostics.
            guard !normalizedFamilies.isEmpty else { return nil }

            // CSS font-family is a glyph fallback list, not just a search for the
            // first installed name. Resolve aliases before building the cascade so
            // subset EPUB faces can hand missing characters to the next authored face.
            var rangedOnly: [PlatformFont] = []
            var fonts = families.compactMap { authoredName -> PlatformFont? in
                let family = EPUBStyleResolver.normalizeFontName(authoredName)
                guard !family.isEmpty else { return nil }
                let baseFont: PlatformFont?
                let face = bestVariant(for: family, weight: weight, italic: italic)
                if let face {
                    baseFont = PlatformFont(name: face.postScriptName, size: size)
                        ?? PlatformFont(name: face.familyName, size: size)
                } else {
                    let name = authoredName.trimmingCharacters(in:
                        .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    baseFont = PlatformFont(name: name, size: size)
                }
                guard var font = baseFont else { return nil }
                if weight >= 600 {
                    font = UserReaderFontResolver.boldVersion(of: font, size: size)
                }
                if italic {
                    var traits = font.fontDescriptor.symbolicTraits
                    traits.insert(.traitItalic)
                    if let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(traits) {
                        font = PlatformFont.resolving(descriptor, size: size)
                    } else {
                        font = FontTraits.synthesizedObliqueFont(from: font)
                    }
                }
                if face?.isPrimaryCandidate == false {
                    rangedOnly.append(font)
                    return nil
                }
                return font
            }
            // A face limited to marks follows the first font that is not: that one is the
            // primary font, whose metrics the line takes. The limited face then supplies the
            // characters the primary lacks. (Its marks that the primary also has are drawn by
            // the primary: a cascade list has no way to prefer a later font for some characters.)
            fonts.insert(contentsOf: rangedOnly, at: min(1, fonts.count))
            guard let primary = fonts.first else { return nil }
            let descriptor = primary.fontDescriptor.addingAttributes([
                .cascadeList: fonts.dropFirst().map(\.fontDescriptor)
            ])
            return ReaderFontCascade.preservingPrimary(
                PlatformFont.resolving(descriptor, size: size), size: size, isBoldRequested: weight >= 600
            )
        }

        /// Picks the registered variant closest to the requested weight/style — weight distance first,
        /// then a style (italic) tiebreak. With one registered face this just returns it; with several
        /// (separate light / bold / italic `@font-face` blocks) it returns the right file instead of
        /// whichever registered first.
        private nonisolated func bestVariant(for family: String, weight: Int, italic: Bool) -> RegisteredFontFace? {
            let candidates: [RegisteredFontFace]
            if let direct = variants[family], !direct.isEmpty {
                candidates = direct
            } else {
                candidates = variants.values.flatMap { $0 }.filter {
                    EPUBStyleResolver.normalizeFontName($0.familyName) == family
                        || EPUBStyleResolver.normalizeFontName($0.postScriptName) == family
                }
            }
            guard !candidates.isEmpty else {
                // Fall back to the legacy representative-face map if variants weren't recorded.
                return faces[family]
                    ?? faces.values.first {
                        EPUBStyleResolver.normalizeFontName($0.familyName) == family
                            || EPUBStyleResolver.normalizeFontName($0.postScriptName) == family
                    }
            }
            return candidates.min { lhs, rhs in
                let l = (abs(lhs.weight - weight), lhs.isItalic == italic ? 0 : 1)
                let r = (abs(rhs.weight - weight), rhs.isItalic == italic ? 0 : 1)
                return l.0 != r.0 ? l.0 < r.0 : l.1 < r.1
            }
        }
    }

    // MARK: - Static EPUB Path Resolution (shared externally)

    /// Resolves an HTML img src (possibly relative) to an absolute EPUB path relative to the chapter href.
    /// Absolute URLs of any scheme (http, data, reader-book, …) pass through unchanged.
    nonisolated static func resolveImageHref(_ src: String, chapterHref: String) -> String {
        guard !src.isEmpty,
              !src.contains("://"),
              !src.hasPrefix("data:") else { return src }
        if src.hasPrefix("/") { return String(src.dropFirst()) }

        let dir = (chapterHref as NSString).deletingLastPathComponent
        let combined = dir.isEmpty ? src : dir + "/" + src

        var stack: [String] = []
        for seg in combined.components(separatedBy: "/") {
            switch seg {
            case "", ".": break
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(seg)
            }
        }
        return stack.joined(separator: "/")
    }

    static func resolveCSSHref(_ href: String, cssHref: String, chapterHref: String) -> String {
        cssHref.isEmpty
            ? resolveImageHref(href, chapterHref: chapterHref)
            : resolveCSSRelativePath(href, cssHref: cssHref)
    }

    static func resolveCSSRelativePath(_ href: String, cssHref: String) -> String {
        guard !href.isEmpty,
              !href.hasPrefix("http://"),
              !href.hasPrefix("https://"),
              !href.hasPrefix("data:") else { return href }
        if href.hasPrefix("/") { return String(href.dropFirst()) }

        let dir = (cssHref as NSString).deletingLastPathComponent
        let combined = dir.isEmpty ? href : dir + "/" + href
        var stack: [String] = []
        for segment in combined.components(separatedBy: "/") {
            switch segment {
            case "", ".": break
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(segment)
            }
        }
        return stack.joined(separator: "/")
    }

    nonisolated static func normalizeFontName(_ name: String) -> String {
        name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            .lowercased()
    }

    private static func fontRequestSort(
        _ lhs: ResolvedFontRequest,
        _ rhs: ResolvedFontRequest
    ) -> Bool {
        let leftFamily = normalizeFontName(lhs.family)
        let rightFamily = normalizeFontName(rhs.family)
        if leftFamily != rightFamily { return leftFamily < rightFamily }
        if lhs.weight != rhs.weight { return lhs.weight < rhs.weight }
        return lhs.italic == false && rhs.italic == true
    }

    private static func fontMatchScore(
        weight: Int,
        italic: Bool,
        request: ResolvedFontRequest
    ) -> Int {
        abs(weight - request.weight) * 2 + (italic == request.italic ? 0 : 1)
    }

    /// Stable publication-resource identity for the temporary file name. Descriptor aliases are
    /// deliberately excluded because several aliases may point at the same underlying font asset.
    private static func fontAssetKey(for resolvedURL: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in resolvedURL.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "asset-\(String(hash, radix: 16))"
    }

    // MARK: - Private CSS Helpers

    private func inlineLocalImports(
        from cssText: String, cssHref: String, chapterHref: String, visited: Set<String>,
        diagnostics: inout [String]
    ) async -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"@import\s+(?:url\()?['"]?([^'")]+)['"]?\)?\s*;"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText

        for match in matches.reversed() {
            let rawHref = nsCSS.substring(with: match.range(at: 1))
            if rawHref.hasPrefix("http://") || rawHref.hasPrefix("https://") {
                AppLogger.parse("[EPUBStyleResolver] ignoring remote @import \(rawHref)")
                diagnostics.append("remote @import rejected: \(rawHref)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }

            let resolved = Self.resolveCSSHref(rawHref, cssHref: cssHref, chapterHref: chapterHref)
            if visited.contains(resolved) {
                diagnostics.append("cyclic @import rejected: \(resolved)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }

            guard
                let response = try? await resourceProvider.response(for: resourceProvider.resourceURL(for: resolved)),
                let imported = String(data: response.data, encoding: .utf8)
            else {
                AppLogger.parse("[EPUBStyleResolver] local @import FAILED \(resolved)")
                diagnostics.append("local @import load failed: \(resolved)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }

            let inlined = await inlineLocalImports(
                from: imported, cssHref: resolved, chapterHref: chapterHref,
                visited: visited.union([resolved]), diagnostics: &diagnostics
            )
            result = (result as NSString).replacingCharacters(in: match.range, with: inlined)
        }

        return result
    }

    private func rewriteResourceURLs(in cssText: String, cssHref: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"url\(\s*['"]?([^'")]+)['"]?\s*\)"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText
        for match in matches.reversed() {
            let rawHref = nsCSS.substring(with: match.range(at: 1))
            if rawHref.hasPrefix("data:") || rawHref.hasPrefix("http://") || rawHref.hasPrefix("https://") {
                continue
            }
            let resolved = Self.resolveCSSRelativePath(rawHref, cssHref: cssHref)
            let absolute = resourceProvider.resourceURL(for: resolved).absoluteString
            result = (result as NSString).replacingCharacters(in: match.range(at: 1), with: absolute)
        }
        return result
    }

    private func extractFontFaces(
        from cssText: String, cssHref: String, chapterHref: String
    ) -> [FontFaceDefinition] {
        guard
            let blockRegex = try? NSRegularExpression(
                pattern: #"@font-face\s*\{.*?\}"#,
                options: [.caseInsensitive, .dotMatchesLineSeparators]
            ),
            let familyRegex = try? NSRegularExpression(
                pattern: #"font-family\s*:\s*['"]?([^;'"}]+)['"]?"#,
                options: [.caseInsensitive]
            ),
            let srcRegex = try? NSRegularExpression(
                pattern: #"src\s*:\s*url\(\s*['"]?([^'")]+)['"]?\s*\)"#,
                options: [.caseInsensitive]
            )
        else {
            return []
        }

        let nsCSS = cssText as NSString
        return blockRegex.matches(
            in: cssText, range: NSRange(location: 0, length: nsCSS.length)
        ).compactMap { match in
            let block = nsCSS.substring(with: match.range)
            let nsBlock = block as NSString
            guard
                let familyMatch = familyRegex.firstMatch(
                    in: block, range: NSRange(location: 0, length: nsBlock.length)
                ),
                let srcMatch = srcRegex.firstMatch(
                    in: block, range: NSRange(location: 0, length: nsBlock.length)
                )
            else {
                AppLogger.parse("[EPUBStyleResolver] unable to parse @font-face block: \(block)")
                return nil
            }
            let alias = Self.normalizeFontName(nsBlock.substring(with: familyMatch.range(at: 1)))
            let rawURL = nsBlock.substring(with: srcMatch.range(at: 1))
            let resolvedHref = Self.resolveCSSHref(rawURL, cssHref: cssHref, chapterHref: chapterHref)
            let resolvedURL = resourceProvider.resourceURL(for: resolvedHref).absoluteString
            let weight = Self.fontDescriptorValue(in: block, property: "font-weight").map(Self.cssFontWeightValue) ?? 400
            let style = Self.fontDescriptorValue(in: block, property: "font-style") ?? "normal"
            let italic = style == "italic" || style == "oblique"
            return alias.isEmpty ? nil : FontFaceDefinition(
                alias: alias,
                weight: weight,
                italic: italic,
                resolvedURL: resolvedURL,
                coversText: Self.unicodeRangeDescriptor(in: block).map(Self.unicodeRangeCoversText) ?? true
            )
        }
    }

    /// The `unicode-range` descriptor of an `@font-face` block, lowercased; nil when it has none.
    private static func unicodeRangeDescriptor(in block: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"unicode-range\s*:\s*([^;}]+)"#, options: [.caseInsensitive])
        else { return nil }
        let ns = block as NSString
        guard let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// Whether a `unicode-range` descriptor's value (`U+26`, `U+0-7F`, `U+4??`, comma-separated,
    /// lowercased) includes the space, a Latin letter, kana, Han or hangul: text, not marks
    /// alone. A value that does not parse limits nothing.
    nonisolated static func unicodeRangeCoversText(_ value: String) -> Bool {
        let text: [ClosedRange<UInt32>] = [0x20...0x20, 0x41...0x5A, 0x61...0x7A, 0x3041...0x30FF,
                                           0x3400...0x9FFF, 0xAC00...0xD7AF]
        var parsedAny = false
        for item in value.split(separator: ",") {
            let token = item.trimmingCharacters(in: .whitespaces)
            guard token.hasPrefix("u+") else { continue }
            let body = token.dropFirst(2)
            let bounds: (UInt32, UInt32)?
            if body.contains("?") {
                let low = UInt32(body.replacingOccurrences(of: "?", with: "0"), radix: 16)
                let high = UInt32(body.replacingOccurrences(of: "?", with: "f"), radix: 16)
                bounds = low.flatMap { low in high.map { (low, $0) } }
            } else {
                let parts = body.split(separator: "-", omittingEmptySubsequences: false)
                let low = parts.first.flatMap { UInt32($0, radix: 16) }
                let high = parts.count > 1 ? UInt32(parts[1], radix: 16) : low
                bounds = low.flatMap { low in high.map { (low, $0) } }
            }
            guard let bounds else { continue }
            parsedAny = true
            if text.contains(where: { $0.lowerBound <= bounds.1 && bounds.0 <= $0.upperBound }) { return true }
        }
        return !parsedAny
    }

    /// Reads a single descriptor value (e.g. `font-weight: 700`) from an `@font-face` block, lowercased.
    private static func fontDescriptorValue(in block: String, property: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\(property)\\s*:\\s*([a-z0-9]+)",
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = block as NSString
        guard let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// Maps a CSS `font-weight` keyword/number to a numeric weight (100–900). `@font-face` descriptors
    /// only carry absolute values, so `bolder`/`lighter` are treated as bold/normal.
    private static func cssFontWeightValue(_ raw: String) -> Int {
        switch raw {
        case "normal", "lighter": return 400
        case "bold", "bolder": return 700
        default: return Int(raw).map { min(900, max(100, $0)) } ?? 400
        }
    }

    private func stripFontFaceBlocks(from cssText: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"@font-face\s*\{.*?\}"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return cssText
        }
        return regex.stringByReplacingMatches(
            in: cssText,
            range: NSRange(location: 0, length: (cssText as NSString).length),
            withTemplate: ""
        )
    }

    private func rewriteFontFamilies(in cssText: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"font-family\s*:\s*([^;}{]+)"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText
        for match in matches.reversed() {
            let familyList = nsCSS.substring(with: match.range(at: 1))
            let rewritten = familyList
                .split(separator: ",", omittingEmptySubsequences: false)
                .map { part in
                    let normalized = Self.normalizeFontName(String(part))
                    if let registered = registeredFontFaces[normalized] {
                        return "\"\(registered.familyName)\""
                    }
                    return String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .joined(separator: ", ")
            result = (result as NSString).replacingCharacters(in: match.range(at: 1), with: rewritten)
        }
        return result
    }

    private func fontCascadeDescriptors(size: CGFloat) -> [PlatformFontDescriptor] {
        ReaderFontCascade.descriptors(size: size)
    }

    private func addFontFallbacks(to font: PlatformFont, size: CGFloat) -> PlatformFont {
        ReaderFontCascade.preservingPrimary(font, size: size)
    }
}
