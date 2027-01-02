//
//  PlatformViews.swift
//  yuedu app
//
//  A UIKit view inside SwiftUI, and a page or an alert put up from code, under one name on both
//  platforms. On the Mac a representable keeps its `makeUIView` and `updateUIView` around an
//  `NSView`, and what iOS presents over the screen is a sheet on the front window.
//

import SwiftUI
#if canImport(UIKit)
import UIKit

typealias PlatformView = UIView
typealias PlatformViewRepresentable = UIViewRepresentable
typealias PlatformViewController = UIViewController
typealias PlatformHostingController = UIHostingController
typealias PlatformAlertController = UIAlertController
typealias PlatformAlertAction = UIAlertAction
#elseif canImport(AppKit)
import AppKit

typealias PlatformView = NSView

@MainActor
protocol PlatformViewRepresentable: NSViewRepresentable where NSViewType == UIViewType {
    associatedtype UIViewType: NSView
    /// Named again with SwiftUI's default: without it the compiler finds neither type of a view that
    /// has no coordinator.
    associatedtype Coordinator = Void
    func makeUIView(context: Context) -> UIViewType
    func updateUIView(_ view: UIViewType, context: Context)
    static func dismantleUIView(_ view: UIViewType, coordinator: Coordinator)
}

extension PlatformViewRepresentable {
    func makeNSView(context: Context) -> UIViewType { makeUIView(context: context) }
    func updateNSView(_ view: UIViewType, context: Context) { updateUIView(view, context: context) }
    static func dismantleNSView(_ view: UIViewType, coordinator: Coordinator) {
        dismantleUIView(view, coordinator: coordinator)
    }
    static func dismantleUIView(_ view: UIViewType, coordinator: Coordinator) {}
}

extension NSView {
    func setNeedsLayout() { needsLayout = true }
    func layoutIfNeeded() { layoutSubtreeIfNeeded() }
}

typealias PlatformViewController = NSViewController
typealias PlatformHostingController = NSHostingController

/// `UIAlertAction`: a button of `PlatformAlertController`.
@MainActor
final class PlatformAlertAction {
    enum Style { case `default`, cancel, destructive }

    let title: String
    let style: Style
    let handler: ((PlatformAlertAction) -> Void)?

    init(title: String?, style: Style, handler: ((PlatformAlertAction) -> Void)? = nil) {
        self.title = title ?? ""
        self.style = style
        self.handler = handler
    }
}

/// `UIAlertController`'s alert, shown as an `NSAlert` on the window it is presented on.
@MainActor
final class PlatformAlertController: NSViewController {
    enum Style { case alert, actionSheet }

    struct TextField {
        var text: String? = nil
        var placeholder: String? = nil
        var isSecureTextEntry = false
    }

    private let message: String?
    private var actions: [PlatformAlertAction] = []
    private var fields: [TextField] = []
    private var inputs: [NSTextField] = []

    init(title: String?, message: String?, preferredStyle: Style) {
        self.message = message
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() { view = NSView() }

    /// What each field holds: as typed once the alert has been answered.
    var textFields: [TextField]? {
        guard !fields.isEmpty else { return nil }
        guard inputs.count == fields.count else { return fields }
        return zip(fields, inputs).map { field, input in
            var field = field
            field.text = input.stringValue
            return field
        }
    }

    func addAction(_ action: PlatformAlertAction) { actions.append(action) }

    func addTextField(configurationHandler: ((inout TextField) -> Void)? = nil) {
        var field = TextField()
        configurationHandler?(&field)
        fields.append(field)
    }

    fileprivate func begin(on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = title ?? message ?? ""
        if title != nil { alert.informativeText = message ?? "" }
        // A Mac's default button is the first one, on the right, and 取消 stands beside it.
        let shown = actions.filter { $0.style != .cancel } + actions.filter { $0.style == .cancel }
        for action in shown {
            let button = alert.addButton(withTitle: action.title)
            button.hasDestructiveAction = action.style == .destructive
            if action.style == .cancel, shown.count > 1 { button.keyEquivalent = "\u{1b}" }
        }
        if !fields.isEmpty {
            inputs = fields.map { field in
                let input = field.isSecureTextEntry ? NSSecureTextField() : NSTextField()
                input.stringValue = field.text ?? ""
                input.placeholderString = field.placeholder
                input.widthAnchor.constraint(equalToConstant: 260).isActive = true
                return input
            }
            let stack = NSStackView(views: inputs)
            stack.orientation = .vertical
            stack.frame.size = stack.fittingSize
            alert.accessoryView = stack
            alert.window.initialFirstResponder = inputs.first
        }
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard shown.indices.contains(index) else { return }
            shown[index].handler?(shown[index])
        }
    }
}

extension NSViewController {
    /// The controller of the window in front, or of the sheet on it: where a page a script or a
    /// link asks for goes up. A SwiftUI window has no controller of its own, so one is made for it.
    static func frontmost() -> NSViewController? {
        let windows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
            + NSApp.orderedWindows.filter { $0.isVisible && $0.canBecomeMain }
        guard var window = windows.first(where: { !($0 is NSPanel) }) else { return nil }
        while let sheet = window.attachedSheet { window = sheet }
        if let controller = window.contentViewController { return controller }
        return WindowAnchorController(window: window)
    }

    /// The window this controller stands for. `view.window` is nil for the one `frontmost()` makes
    /// for a SwiftUI window or sheet.
    var presentationWindow: NSWindow? { (self as? WindowAnchorController)?.window ?? view.window }

    /// `UIViewController.present`: `controller` as a sheet on this controller's window.
    func present(_ controller: NSViewController, animated: Bool, completion: (() -> Void)? = nil) {
        guard let window = presentationWindow else {
            AppLogger.error("Sheet: the page it goes on is not on screen", context: ["sheet": "\(type(of: controller))"])
            return
        }
        if let alert = controller as? PlatformAlertController {
            alert.begin(on: window)
            completion?()
            return
        }
        // SwiftUI says how small a page can be, which for a list is next to nothing.
        let fitting = controller.view.fittingSize
        controller.preferredContentSize = CGSize(width: max(fitting.width, DSLayout.macSheetSize.width),
                                                 height: max(fitting.height, DSLayout.macSheetSize.height))
        let sheet = NSWindow(contentViewController: controller)
        sheet.styleMask = [.titled, .resizable, .fullSizeContentView]
        sheet.setContentSize(controller.preferredContentSize)
        window.beginSheet(sheet)
        completion?()
    }

    /// `UIViewController.dismiss`: the sheet on this controller's window, else this controller itself.
    func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
        if let window = presentationWindow {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            } else if let parent = window.sheetParent {
                parent.endSheet(window)
            }
        }
        completion?()
    }
}

/// Stands for a SwiftUI window, which has no view controller, where one is asked for.
private final class WindowAnchorController: NSViewController {
    weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() { view = NSView() }
}
#endif

extension PlatformView {
    /// The view's frame in its window from the top left, as SwiftUI's global space has it.
    var frameInWindow: CGRect {
        let frame = convert(bounds, to: nil)
        #if canImport(UIKit)
        return frame
        #else
        guard let content = window?.contentView else { return frame }
        return CGRect(x: frame.minX, y: content.frame.height - frame.maxY, width: frame.width, height: frame.height)
        #endif
    }
}
