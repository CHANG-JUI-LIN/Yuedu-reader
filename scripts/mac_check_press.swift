// Presses what a person would see under a name in the Yuedu Mac app, with the mouse, for
// `mac_check.sh`'s `press:` step and `mac_dmg.sh`; or writes down everything the app tells
// VoiceOver (`labels:`).
//
// Usage: mac_check_press <pid> press <name>     the frontmost window's element of that name (all of
//                                               it, else the first that contains it)
//        mac_check_press <pid> double <name>    the same, with two clicks
//        mac_check_press <pid> find <name>      only whether it is there
//        mac_check_press <pid> labels           every element, a button without a name marked `??`
import AppKit
import ApplicationServices

let arguments = CommandLine.arguments
guard arguments.count > 2, let pid = pid_t(arguments[1]) else { fatalError("usage: mac_check_press <pid> press|double|find <name> | labels") }
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 5)

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
}

func text(_ element: AXUIElement, _ name: String) -> String? {
    (value(element, name) as? String).flatMap { $0.isEmpty ? nil : $0 }
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let place = value(element, kAXPositionAttribute), let extent = value(element, kAXSizeAttribute) else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(place as! AXValue, .cgPoint, &origin)
    AXValueGetValue(extent as! AXValue, .cgSize, &size)
    return CGRect(origin: origin, size: size)
}

struct Found {
    let element: AXUIElement
    let depth: Int
    let role: String
    let names: [String]
}

/// The tree under `root`, a parent before its children.
func walk(_ root: AXUIElement) -> [Found] {
    var found: [Found] = []
    func visit(_ element: AXUIElement, _ depth: Int) {
        guard depth < 60, found.count < 6000 else { return }
        found.append(Found(element: element, depth: depth, role: text(element, kAXRoleAttribute) ?? "?",
                           names: [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { text(element, $0) }))
        for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, depth + 1) }
    }
    visit(root, 0)
    return found
}

guard let window = value(app, kAXFocusedWindowAttribute) ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first else {
    print("!! the app has no window")
    exit(1)
}
let elements = walk(window as! AXUIElement)

if arguments[2] == "labels" {
    let named: Set<String> = [kAXButtonRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole, kAXSliderRole, kAXIncrementorRole]
    for found in elements where !found.names.isEmpty || named.contains(found.role) {
        // A child's text names a button too.
        let isNameless = found.names.isEmpty && !walk(found.element).contains { !$0.names.isEmpty }
        print(isNameless ? "??" : "  ", String(repeating: " ", count: min(found.depth, 20)), found.role,
              text(found.element, kAXSubroleAttribute) ?? "", found.names.joined(separator: " | ").prefix(120))
    }
    exit(0)
}

let name = arguments.count > 3 ? arguments[3] : ""
let screen = CGDisplayBounds(CGMainDisplayID())
func isOnScreen(_ found: Found) -> Bool {
    frame(found.element).map { $0.width > 0 && $0.height > 0 && screen.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
}
// The innermost of nested elements that share a name.
let named = elements.filter { $0.names.contains(name) } + elements.filter { $0.names.contains { $0.contains(name) } }.reversed()
// One a list has scrolled away is brought back first.
if !named.contains(where: isOnScreen), let hidden = named.last {
    AXUIElementPerformAction(hidden.element, "AXScrollToVisible" as CFString)
    usleep(800_000)
}
guard let target = elements.last(where: { $0.names.contains(name) && isOnScreen($0) })
        ?? elements.first(where: { $0.names.contains { $0.contains(name) } && isOnScreen($0) }),
      let place = frame(target.element) else {
    print("!! nothing on screen is called \(name)")
    exit(1)
}
if arguments[2] == "find" { exit(0) }
let point = CGPoint(x: place.midX, y: place.midY)
print("press \(name): \(target.role) at \(Int(point.x))x\(Int(point.y))")
for click in 0...(arguments[2] == "double" ? 2 : 1) {
    for type in click == 0 ? [CGEventType.mouseMoved] : [.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
        event?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
}
