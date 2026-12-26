#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The tick a changing choice gives under the finger: the Taptic Engine's on iOS, the trackpad's
/// on the Mac, where one is felt only while a finger rests on it.
@MainActor
final class PlatformSelectionHaptics {
    #if canImport(UIKit)
    private let generator = UISelectionFeedbackGenerator()

    func prepare() { generator.prepare() }
    func selectionChanged() { generator.selectionChanged() }
    #elseif canImport(AppKit)
    func prepare() {}
    func selectionChanged() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    #endif
}
