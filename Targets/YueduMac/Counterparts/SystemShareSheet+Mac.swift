import AppKit

/// Where a file the app has written goes on the Mac: the person picks its place in a save panel.
@MainActor
enum SystemShareSheet {
    static func present(fileURL: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    // The panel has asked before it lets an existing file be chosen.
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: fileURL, to: destination)
            } catch {
                AppLogger.error("Exported file could not be saved", error: error,
                                context: ["file": fileURL.lastPathComponent])
                NSAlert(error: error).runModal()
            }
        }
    }
}
