import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// UIKit, like WebKit, asks `respondsToSelector:` before calling an optional delegate method.
/// The reader's edit-menu conformance is isolated (`@preconcurrency`, main actor) under Swift 6;
/// these tests ask the class exactly what `UIEditMenuInteraction` asks, so a witness that stops
/// being exposed to Objective-C — the selection menu silently reverting to the system default —
/// fails here instead of on a device. Paged and scroll text both select through
/// `BrowserTextSelectionController`.
@Suite("UIKit delegate witnesses")
struct UIKitDelegateWitnessTests {
    @Test("the reader's edit-menu delegate methods are exposed to UIKit", arguments: [
        "editMenuInteraction:menuForConfiguration:suggestedActions:",
        "editMenuInteraction:targetRectForConfiguration:",
        "editMenuInteraction:willPresentMenuForConfiguration:animator:",
        "editMenuInteraction:willDismissMenuForConfiguration:animator:",
    ])
    func readerEditMenu(selector: String) {
        #expect(BrowserTextSelectionController.instancesRespond(to: NSSelectorFromString(selector)))
    }
}
