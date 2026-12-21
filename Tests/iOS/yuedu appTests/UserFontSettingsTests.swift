import Foundation
import CoreGraphics
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

@Suite("User reader fonts", .serialized)
@MainActor
struct UserFontSettingsTests {

    @Test("font import reads real TrueType metadata")
    func fontImportReadsRealTrueTypeMetadata() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
        #expect(FileManager.default.fileExists(atPath: fixtureURL.path))

        let info = try UserFontStorageManager.shared.importFont(fileURL: fixtureURL)
        defer { UserFontStorageManager.shared.delete(info) }

        #expect(info.displayName == "Ahem")
        #expect(info.familyName == "Ahem")
        #expect(info.postScriptName == "Ahem")
        #expect(info.fileName.hasSuffix(".ttf"))
        #expect(UIFont(name: info.postScriptName, size: 18) != nil)
    }

    /// Re-importing a font — every time an appearance pack carrying it is imported
    /// again — used to drop the old list entry but leave its file behind: a device
    /// reached 1 GB of identical copies in `Documents/fonts`.
    @Test("re-importing a font replaces its file instead of piling up copies")
    func reimportingFontReplacesItsFile() throws {
        let settings = GlobalSettings.shared
        let previousFonts = settings.userFonts
        let fixtureURL = Self.ahemFixtureURL
        let before = try Self.fontFiles()

        let first = try settings.importUserFont(from: fixtureURL)
        let second = try settings.importUserFont(from: fixtureURL)
        defer {
            UserFontStorageManager.shared.delete(second)
            settings.userFonts = previousFonts
        }

        let added = try Self.fontFiles().subtracting(before)
        #expect(added == [second.fileName])
        #expect(!added.contains(first.fileName))
        #expect(settings.userFonts.filter { $0.postScriptName == "Ahem" }.map(\.fileName) == [second.fileName])
        #expect(UIFont(name: "Ahem", size: 18) != nil)
    }

    @Test("launch cleanup removes copies superseded by a listed font and keeps the rest")
    func launchCleanupRemovesSupersededCopies() throws {
        let manager = UserFontStorageManager.shared
        let listed = try manager.importFont(fileURL: Self.ahemFixtureURL)
        let orphan = try manager.importFont(fileURL: Self.ahemFixtureURL)
        defer {
            manager.delete(listed)
            manager.delete(orphan)
        }

        // Nothing listed under the orphan's name: it is not provably a duplicate.
        manager.removeSupersededCopies(keeping: [])
        #expect(try Self.fontFiles().isSuperset(of: [listed.fileName, orphan.fileName]))

        manager.removeSupersededCopies(keeping: [listed])
        let remaining = try Self.fontFiles()
        #expect(remaining.contains(listed.fileName))
        #expect(!remaining.contains(orphan.fileName))
    }

    private static var ahemFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
    }

    private static func fontFiles() throws -> Set<String> {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("fonts", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    @Test("Reflowable EPUB exposes user-selected font")
    func epubPipelineExposesUserSelectedFont() {
        #expect(BookPipelineKind.epub.allowsUserSelectedReaderFont == true)
        #expect(BookPipelineKind.fixedPage.allowsUserSelectedReaderFont == false)
        #expect(BookPipelineKind.txt.allowsUserSelectedReaderFont == true)
    }

    @Test("Online books and EPUB expose user-selected font")
    func onlineBooksAndEPUBExposeUserSelectedFont() {
        var onlineBook = ReadingBook(title: "線上書", source: "https://example.com/book", contentFilename: "")
        onlineBook.isOnline = true

        let epubBook = ReadingBook(title: "EPUB", source: "local_epub", contentFilename: "book.epub")

        #expect(onlineBook.allowsUserSelectedReaderFont == true)
        #expect(epubBook.allowsUserSelectedReaderFont == true)
    }

    @Test("native bold face does not receive synthetic stroke")
    func nativeBoldFaceDoesNotReceiveSyntheticStroke() {
        let font = UIFont.boldSystemFont(ofSize: 18)
        let attributes = UserReaderFontResolver.syntheticBoldAttributes(
            for: font,
            isBoldRequested: true
        )

        #expect(attributes[.strokeWidth] == nil)
    }

    @Test("global font import selects only the app interface font")
    func globalFontImportDoesNotChangeReaderSelection() throws {
        let settings = GlobalSettings.shared
        let savedFonts = settings.userFonts
        let savedGlobal = settings.selectedGlobalFontPostScript
        let savedReader = settings.selectedReaderFontPostScript
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
        var imported: UserFontInfo?
        defer {
            if let imported {
                UserFontStorageManager.shared.delete(imported)
            }
            settings.userFonts = savedFonts
            settings.selectedGlobalFontPostScript = savedGlobal
            settings.selectedReaderFontPostScript = savedReader
        }

        settings.selectedReaderFontPostScript = "Courier"
        imported = try settings.importGlobalFont(from: fixtureURL)

        #expect(settings.selectedGlobalFontPostScript == imported?.postScriptName)
        #expect(settings.selectedReaderFontPostScript == "Courier")
        #expect(settings.userFonts.contains { $0.postScriptName == imported?.postScriptName })
    }

    @Test("reader font import does not change the app interface font")
    func readerFontImportDoesNotChangeGlobalSelection() throws {
        let settings = GlobalSettings.shared
        let savedFonts = settings.userFonts
        let savedGlobal = settings.selectedGlobalFontPostScript
        let savedReader = settings.selectedReaderFontPostScript
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
        var imported: UserFontInfo?
        defer {
            if let imported {
                UserFontStorageManager.shared.delete(imported)
            }
            settings.userFonts = savedFonts
            settings.selectedGlobalFontPostScript = savedGlobal
            settings.selectedReaderFontPostScript = savedReader
        }

        settings.selectedGlobalFontPostScript = "ExistingGlobalFont"
        imported = try settings.importReaderFont(from: fixtureURL)

        #expect(settings.selectedReaderFontPostScript == imported?.postScriptName)
        #expect(settings.selectedGlobalFontPostScript == "ExistingGlobalFont")
        #expect(settings.userFonts.contains { $0.postScriptName == imported?.postScriptName })
    }

    @Test("deleting a shared font clears every selection that references it")
    func deletingSharedFontClearsGlobalAndReaderSelections() throws {
        let settings = GlobalSettings.shared
        let savedFonts = settings.userFonts
        let savedGlobal = settings.selectedGlobalFontPostScript
        let savedReader = settings.selectedReaderFontPostScript
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
        let imported = try UserFontStorageManager.shared.importFont(fileURL: fixtureURL)
        defer {
            UserFontStorageManager.shared.delete(imported)
            settings.userFonts = savedFonts
            settings.selectedGlobalFontPostScript = savedGlobal
            settings.selectedReaderFontPostScript = savedReader
        }

        settings.userFonts.removeAll { $0.postScriptName == imported.postScriptName }
        settings.userFonts.append(imported)
        settings.selectedGlobalFontPostScript = imported.postScriptName
        settings.selectedReaderFontPostScript = imported.postScriptName

        settings.deleteUserFont(imported)

        #expect(settings.selectedGlobalFontPostScript == nil)
        #expect(settings.selectedReaderFontPostScript == nil)
        #expect(!settings.userFonts.contains { $0.id == imported.id })
    }
}
