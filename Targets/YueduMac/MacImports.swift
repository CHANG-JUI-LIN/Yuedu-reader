import SwiftUI

/// A theme, reading-settings or 主題包 file opened from Finder or dropped on the window: read it,
/// ask when it would replace the reader's settings, apply it, then show what came in. The steps of
/// the iOS app's `SharedCustomizationImportFlow`, one file at a time.
struct MacCustomizationImport: ViewModifier {
    @ObservedObject private var drainer = SharedImportQueueDrainer.shared
    /// One of the steps below is on screen, or the file is being read.
    @State private var isBusy = false
    @State private var question: Question?
    @State private var progress: CustomizationImportProgress?
    @State private var failure: String?

    private struct Question: Identifiable {
        let id = UUID()
        let prompt: CustomizationImportPrompt
        let plan: SharedCustomizationImportService.Plan
    }

    /// The next file, once the last one is done and nothing else is said about an import.
    private var request: SharedCustomizationDocument? {
        !isBusy && drainer.lastOutcome == nil ? drainer.customizationRequest : nil
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id, initial: true) {
                guard let request else { return }
                isBusy = true
                drainer.didPresentCustomization(requestID: request.id)
                Task { await read(request) }
            }
            .alert(
                question?.prompt.title ?? "",
                isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
                presenting: question
            ) { question in
                Button(localized(CustomizationImportPrompt.confirmTitleKey), role: .destructive) { apply(question.plan) }
                Button(localized("取消"), role: .cancel) { isBusy = false }
            } message: { Text($0.prompt.message) }
            .alert(
                localized("匯入失敗"),
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button(localized("確定"), role: .cancel) { isBusy = false }
            } message: { Text($0) }
            .sheet(item: $progress, onDismiss: { isBusy = false }) { progress in
                CustomizationImportOverviewView(progress: progress) { self.progress = nil }
                    .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
            }
    }

    private func read(_ document: SharedCustomizationDocument) async {
        do {
            let plan = try await drainer.trackingCustomizationRead {
                try await SharedCustomizationImportService.load(document)
            }
            if let prompt = plan.prompt {
                question = Question(prompt: prompt, plan: plan)
            } else {
                // Nothing to decide: a look, a theme pack, or a file with no layout.
                apply(plan)
            }
        } catch {
            AppLogger.error("⟐ shared customization unreadable", error: error, context: ["kind": "\(document.kind)"])
            failure = Self.message(for: error)
        }
    }

    private func apply(_ plan: SharedCustomizationImportService.Plan) {
        let progress = CustomizationImportProgress()
        self.progress = progress
        Task {
            do {
                progress.phase = .finished(try await SharedCustomizationImportService.apply(plan))
            } catch {
                AppLogger.error("⟐ shared customization import failed", error: error)
                progress.phase = .failed(Self.message(for: error))
            }
        }
    }

    private static func message(for error: Error) -> String {
        if let themeError = error as? AppearanceThemeImportError { return localized(themeError.messageKey) }
        return (error as? any LocalizedError)?.errorDescription ?? localized("匯入主題失敗。")
    }
}

/// A `legado://` or `yuedu://` link to a pack of 來源配置, from the system or from a source's
/// script: the confirmation the iOS app shows. A link to a module opens 新增模組's own sheet
/// (`MacMainModel.open`).
struct MacSourceImportLinks: ViewModifier {
    @Environment(MacMainModel.self) private var model
    @ObservedObject var links: BookSourceDeepLinkHandler

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .sourceRequestedImportLink)) { note in
                guard let url = note.userInfo?["url"] as? URL else { return }
                model.open(url)
            }
            .sheet(isPresented: Binding(get: { links.phase != .idle }, set: { if !$0, links.phase != .idle { links.finish() } })) {
                BookSourceImportConfirmSheet(handler: links)
                    .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
            }
    }
}
