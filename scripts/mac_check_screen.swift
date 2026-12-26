// Gives the screen of a GitHub Mac, which starts at 1024x768, the size of a real Mac's: the windows of
// `mac_check.sh` fit on it, and its pictures are sharp where the screen has two pixels to a point.
import CoreGraphics

let display = CGMainDisplayID()
let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
let modes = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? [])
    .filter { $0.isUsableForDesktopGUI() && (1400...1920).contains($0.width) && $0.height >= 860 }
let best = modes.max { ($0.pixelWidth / $0.width, -$0.width) < ($1.pixelWidth / $1.width, -$1.width) }
if let best {
    // For the login session: the plain call's mode ends with this script.
    var config: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&config)
    CGConfigureDisplayWithDisplayMode(config, display, best, nil)
    let result = CGCompleteDisplayConfiguration(config, .forSession)
    print("screen \(best.width)x\(best.height), \(best.pixelWidth) pixels wide: \(result.rawValue)")
} else {
    print("no larger screen among", (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).map { "\($0.width)x\($0.height)" })
}
