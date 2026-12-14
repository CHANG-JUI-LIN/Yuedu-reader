import CoreGraphics
import CoreText
import CryptoKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct FontRegistrationResult {
    let familyName: String
    let postScriptName: String
    let tempFileURL: URL?
}

protocol FontRegistrationServicing {
    func registerFont(data: Data, alias: String, existingTempURL: URL?) -> FontRegistrationResult?
    func cleanupTemporaryFile(at url: URL)
}

final class CoreTextFontRegistrationService: FontRegistrationServicing {
    /// URL registrations are path-backed on iOS: removing the temporary file
    /// while the process registration is still live makes a later PlatformFont lookup
    /// fall through to LastResort. Frontends own separate resolver instances, so
    /// immutable font bytes need one process-wide registration and one retained
    /// backing file rather than resolver-scoped UUID files.
    private static let registrationLock = NSLock()
    private nonisolated(unsafe) static var registrationsByDigest: [String: FontRegistrationResult] = [:]

    static func cleanupStaleTemporaryFonts(maxAge: TimeInterval = 7 * 24 * 60 * 60) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        let cutoff = Date().addingTimeInterval(-maxAge)

        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for url in urls where url.lastPathComponent.hasPrefix("reader-font-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    func registerFont(data: Data, alias: String, existingTempURL: URL?) -> FontRegistrationResult? {
        let digest = Self.digest(for: data)
        Self.registrationLock.lock()
        defer { Self.registrationLock.unlock() }

        if let existing = Self.registrationsByDigest[digest] {
            return existing
        }

        let result = registerUncached(
            data: data,
            alias: alias,
            digest: digest,
            existingTempURL: existingTempURL
        )
        if let result {
            Self.registrationsByDigest[digest] = result
        }
        return result
    }

    private func registerUncached(
        data: Data,
        alias: String,
        digest: String,
        existingTempURL: URL?,
        isNamespaced: Bool = false
    ) -> FontRegistrationResult? {
        _ = alias
        // A font a book embeds is reachable only through the family its `@font-face`
        // names, as in a browser. Registered under its own names it also answers to
        // them, for every book and for the system lookup: 壹▪洪武大帝 sets its body in
        // `"DK-SONGTI", "方正书宋_GBK", …`, meaning the device's font, and embeds a
        // 65-character subset for one table whose own family name is 方正书宋_GBK. The
        // body found the subset by name, drew what it holds in it and the rest in the
        // fallback, and every line came out in two weights. So each face gets a private
        // name before it is registered. A face that cannot be renamed (CFF, a
        // collection) keeps its names; the collision check below still covers it.
        if !isNamespaced, let isolated = EmbeddedTrueTypeFontIdentity.namespaced(data, digest: digest) {
            return registerUncached(data: isolated, alias: alias, digest: digest, existingTempURL: nil, isNamespaced: true)
        }
        let sourceFont: CTFont?
        if let provider = CGDataProvider(data: data as CFData),
           let cgFont = CGFont(provider) {
            let directFont = CTFontCreateWithGraphicsFont(cgFont, 12, nil, nil)
            sourceFont = directFont

            let name = CTFontCopyPostScriptName(directFont) as String
            if let existing = PlatformFont(name: name, size: 12),
               !Self.hasMatchingGlyphMap(source: directFont, registered: existing as CTFont) {
                // EPUBs can embed unrelated subsets named "Undefined". A
                // family-name lookup may succeed during registration, but a
                // later PostScript lookup would silently pick the other book.
                // Give this asset its own internal identity before registration.
                guard let isolated = EmbeddedTrueTypeFontIdentity.namespaced(data, digest: digest) else {
                    // Unsupported/non-SFNT collisions must use the next authored
                    // CSS family, never the unrelated registered font. Remove
                    // this limitation when CFF/collection renaming is supported.
                    AppLogger.render("[CoreTextEngine] unsupported embedded font name collision ps=\(name)")
                    return nil
                }
                return registerUncached(data: isolated, alias: alias, digest: digest, existingTempURL: nil, isNamespaced: true)
            }

            var graphicsError: Unmanaged<CFError>?
            let registered = CTFontManagerRegisterGraphicsFont(cgFont, &graphicsError)
            if let resolved = Self.resolveRegisteredGraphicsFont(
                cgFont: cgFont,
                sourceFont: directFont
            ) {
                return FontRegistrationResult(
                    familyName: CTFontCopyFamilyName(resolved as CTFont) as String,
                    postScriptName: resolved.fontName,
                    tempFileURL: nil
                )
            }

            // A successful graphics registration that cannot be resolved back
            // to the source glyph map must not poison the following URL path.
            if registered {
                var unregisterError: Unmanaged<CFError>?
                _ = CTFontManagerUnregisterGraphicsFont(cgFont, &unregisterError)
            } else if let error = graphicsError?.takeRetainedValue() {
                AppLogger.render("[CoreTextEngine] registerFont graphics warning: \(error)")
            }
        } else {
            sourceFont = nil
        }

        let tempURL = existingTempURL
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("reader-font-\(digest)")
                .appendingPathExtension("ttf")

        var writableTempURL: URL? = tempURL

        do {
            try data.write(to: tempURL, options: .atomic)

            var registrationError: Unmanaged<CFError>?
            let registered = CTFontManagerRegisterFontsForURL(tempURL as CFURL, .process, &registrationError)
            if !registered, let error = registrationError?.takeRetainedValue() {
                AppLogger.render("[CoreTextEngine] registerFont URL register warning: \(error)")
            }

            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(tempURL as CFURL) as? [[CFString: Any]],
               let descriptor = descriptors.first {
                let postScriptName = descriptor[kCTFontNameAttribute] as? String ?? ""
                let familyName = descriptor[kCTFontFamilyNameAttribute] as? String ?? ""
                if !familyName.isEmpty || !postScriptName.isEmpty {
                    let resolvedPostScript = postScriptName.isEmpty ? familyName : postScriptName
                    let resolvedFamily = familyName.isEmpty ? postScriptName : familyName
                    if let sourceFont,
                       let registeredFont = PlatformFont(name: resolvedPostScript, size: 12)
                            ?? PlatformFont(name: resolvedFamily, size: 12),
                       !Self.hasMatchingGlyphMap(
                            source: sourceFont,
                            registered: registeredFont as CTFont
                       ) {
                        var unregisterError: Unmanaged<CFError>?
                        _ = CTFontManagerUnregisterFontsForURL(
                            tempURL as CFURL,
                            .process,
                            &unregisterError
                        )
                        try? FileManager.default.removeItem(at: tempURL)
                        AppLogger.render("[CoreTextEngine] registerFont URL glyph-map mismatch ps=\(resolvedPostScript)")
                        return nil
                    } else {
                        return FontRegistrationResult(
                            familyName: resolvedFamily,
                            postScriptName: resolvedPostScript,
                            tempFileURL: tempURL
                        )
                    }
                }
            }
        } catch {
            writableTempURL = nil
            AppLogger.render("[CoreTextEngine] registerFont temp write failed: \(error)")
        }

        guard
            let provider = CGDataProvider(data: data as CFData),
            let cgFont = CGFont(provider)
        else {
            AppLogger.render("[CoreTextEngine] registerFont CGFont provider failed header=\(data.prefix(8).map { String(format: "%02x", $0) }.joined())")
            return nil
        }

        let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData)
        if CFArrayGetCount(descriptors) == 0 {
            AppLogger.render("[CoreTextEngine] registerFont warning: failed to register font from data")
        }

        let postScriptName = cgFont.postScriptName as String? ?? ""
        let font = CTFontCreateWithGraphicsFont(cgFont, 12, nil, nil)
        let familyName = CTFontCopyFamilyName(font) as String
        guard !familyName.isEmpty || !postScriptName.isEmpty else { return nil }

        return FontRegistrationResult(
            familyName: familyName.isEmpty ? postScriptName : familyName,
            postScriptName: postScriptName.isEmpty ? familyName : postScriptName,
            tempFileURL: writableTempURL
        )
    }

    func cleanupTemporaryFile(at url: URL) {
        Self.registrationLock.lock()
        let backsLiveRegistration = Self.registrationsByDigest.values.contains {
            $0.tempFileURL?.standardizedFileURL == url.standardizedFileURL
        }
        Self.registrationLock.unlock()
        guard !backsLiveRegistration else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func digest(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveRegisteredGraphicsFont(
        cgFont: CGFont,
        sourceFont: CTFont
    ) -> PlatformFont? {
        let familyName = CTFontCopyFamilyName(sourceFont) as String
        let postScriptName = (cgFont.postScriptName as String?)
            ?? (CTFontCopyPostScriptName(sourceFont) as String)
        for name in [postScriptName, familyName] where !name.isEmpty {
            guard let candidate = PlatformFont(name: name, size: 12) else { continue }
            if hasMatchingGlyphMap(source: sourceFont, registered: candidate as CTFont) {
                return candidate
            }
        }
        return nil
    }

    /// Matching a few glyph IDs misses both subset coverage differences and
    /// unrelated outlines with the same cmap. Verify the actual font tables.
    private static func hasMatchingGlyphMap(source: CTFont, registered: CTFont) -> Bool {
        let tags: [CTFontTableTag] = [
            CTFontTableTag(kCTFontTableCmap), CTFontTableTag(kCTFontTableGlyf),
            CTFontTableTag(kCTFontTableCFF), 0x43464632, CTFontTableTag(kCTFontTableHmtx)
        ]
        guard CTFontGetGlyphCount(source) == CTFontGetGlyphCount(registered) else { return false }
        return tags.allSatisfy { tag in
            let lhs = CTFontCopyTable(source, tag, []).map { $0 as Data }
            let rhs = CTFontCopyTable(registered, tag, []).map { $0 as Data }
            return lhs == rhs
        }
    }

}
