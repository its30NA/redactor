// What an app shows to accessibility (the tree VoiceOver reads), and pressing what a person
// would click, for tools/ci/mac-sim.sh. Built with `swiftc -o ax ax.swift`.
//
//   ax trusted                 `trusted` (exit 0) or `not-trusted` (exit 1): whether this process
//                              may use the accessibility API. It never asks (no prompt).
//   ax text <pid>              the texts of the app's windows in tree order, one per line:
//                              `<role>\t<text>` for each value, title and description
//   ax press <pid> <label>     AXPress (what a click does) on the first button, switch, link or
//                              menu item whose title or description is <label>; exit 1 if none
//   ax state <pid> <label>     `<role> enabled=<true|false> value=<value>` of that element
//   ax focused <pid>           `<role>\t<title or description>` of the element with the focus
//   ax buttons <pid>           the window's own close, minimise and zoom buttons, one line each:
//                              `<name>\t<x>,<y>\t<w>x<h>` in points from the window's top left
//   ax close <pid>             press the window's close button (the red one)
//   ax menu <pid> <title>      open that menu of the menu bar, print its item titles (`-` for a
//                              separator), close it again
//   ax dock <title>            press the Dock's item with that title (a click on the Dock icon)
//   ax extras <pid>            the app's own icons on the right of the menu bar (status items),
//                              one line each: `<x>,<y>\t<w>x<h>` in screen points; exit 1 if none.
//                              Asked of the app (AXExtrasMenuBar), so it also works on macOS 26,
//                              where the window that draws the icon belongs to Control Center.
//
// Without the Accessibility permission (System Settings > Privacy & Security) every reading
// command finds nothing: the caller checks `ax trusted` first.
import AppKit
import ApplicationServices

func die(_ message: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("ax: \(message)\n".utf8))
    exit(code)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    guard let s = attribute(element, name) as? String, !s.isEmpty else { return nil }
    return s
}

func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
    attribute(element, name) as? [AXUIElement] ?? []
}

func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func geometry(_ element: AXUIElement) -> CGRect? {
    guard let p = attribute(element, "AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
          let s = attribute(element, "AXSize"), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: origin, size: size)
}

/// One element: its role, its texts (value, title, description; each once) and its children,
/// read in one round trip.
struct Node {
    let role: String
    let texts: [String]
    let children: [AXUIElement]
}

func node(_ e: AXUIElement) -> Node {
    let names = ["AXRole", "AXValue", "AXTitle", "AXDescription", "AXChildren"] as CFArray
    var raw: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(e, names, [], &raw) == .success, let r = raw else {
        return Node(role: "?", texts: [], children: [])
    }
    let list = r as NSArray
    guard list.count == 5 else { return Node(role: "?", texts: [], children: []) }
    let values = list.map { $0 as AnyObject }
    var texts: [String] = []
    for v in values[1...3] {
        if let s = v as? String, !s.isEmpty, !texts.contains(s) { texts.append(s) }
    }
    return Node(role: values[0] as? String ?? "?", texts: texts, children: values[4] as? [AXUIElement] ?? [])
}

/// Visits the tree under `root` depth first, in tree order, at most 20000 elements and 120
/// levels deep, until `visit` returns false.
func walk(_ root: AXUIElement, _ visit: (AXUIElement, Node) -> Bool) {
    var stack: [(AXUIElement, Int)] = [(root, 0)]
    var count = 0
    while let top = stack.popLast() {
        let (e, depth) = top
        count += 1
        if count > 20000 { return }
        let n = node(e)
        if !visit(e, n) { return }
        if depth < 120 {
            for child in n.children.reversed() { stack.append((child, depth + 1)) }
        }
    }
}

func app(_ arg: String) -> AXUIElement {
    guard let pid = pid_t(arg) else { die("the pid must be a number") }
    let a = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(a, 5)
    return a
}

func windows(_ a: AXUIElement) -> [AXUIElement] { elements(a, "AXWindows") }

/// The window a person would look at: the main one, else the focused one, else the first.
func mainWindow(_ a: AXUIElement) -> AXUIElement? {
    element(a, "AXMainWindow") ?? element(a, "AXFocusedWindow") ?? windows(a).first
}

let pressable: Set<String> = [
    "AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
]

func find(_ a: AXUIElement, _ label: String) -> (AXUIElement, String)? {
    var found: (AXUIElement, String)?
    for w in windows(a) {
        walk(w) { e, n in
            // texts holds the title and the description (and a text value, never a button's).
            if pressable.contains(n.role), n.texts.contains(label) {
                found = (e, n.role)
                return false
            }
            return true
        }
        if found != nil { break }
    }
    return found
}

func press(_ e: AXUIElement) -> Bool { AXUIElementPerformAction(e, "AXPress" as CFString) == .success }

func flat(_ s: String) -> String {
    s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "trusted" where args.count == 1:
    if AXIsProcessTrusted() {
        print("trusted")
    } else {
        print("not-trusted")
        exit(1)
    }
case "text" where args.count == 2:
    let a = app(args[1])
    var lines: [String] = []
    // A web view builds its tree on the first question: until then its web area may be empty.
    for attempt in 0..<8 {
        lines = []
        var web = false
        for w in windows(a) {
            walk(w) { _, n in
                if n.role == "AXWebArea", !n.children.isEmpty { web = true }
                for t in n.texts { lines.append("\(n.role)\t\(flat(t))") }
                return true
            }
        }
        if web || attempt == 7 { break }
        usleep(400_000)
    }
    if lines.isEmpty { exit(1) }
    for line in lines { print(line) }
case "press" where args.count == 3:
    guard let hit = find(app(args[1]), args[2]) else { die("nothing to press named \(args[2])", 1) }
    let (e, role) = hit
    guard press(e) else { die("AXPress on the \(role) \(args[2]) failed", 1) }
    print("pressed \(role)")
case "state" where args.count == 3:
    guard let hit = find(app(args[1]), args[2]) else { die("no element named \(args[2])", 1) }
    let (e, role) = hit
    let enabled = attribute(e, "AXEnabled") as? Bool
    let value = attribute(e, "AXValue").map { "\($0)" } ?? "none"
    print("\(role) enabled=\(enabled.map { String($0) } ?? "unknown") value=\(value)")
case "focused" where args.count == 2:
    guard let e = element(app(args[1]), "AXFocusedUIElement") else {
        print("none")
        exit(1)
    }
    let role = string(e, "AXRole") ?? "?"
    print("\(role)\t\(flat(string(e, "AXTitle") ?? string(e, "AXDescription") ?? ""))")
case "buttons" where args.count == 2:
    guard let w = mainWindow(app(args[1])), let frame = geometry(w) else { die("no window", 1) }
    for (name, attr) in [("close", "AXCloseButton"), ("minimise", "AXMinimizeButton"), ("zoom", "AXZoomButton")] {
        guard let b = element(w, attr), let r = geometry(b) else {
            print("\(name)\tmissing")
            continue
        }
        print("\(name)\t\(Int(r.minX - frame.minX)),\(Int(r.minY - frame.minY))\t\(Int(r.width))x\(Int(r.height))")
    }
case "close" where args.count == 2:
    guard let w = mainWindow(app(args[1])), let b = element(w, "AXCloseButton") else { die("no close button", 1) }
    guard press(b) else { die("AXPress on the close button failed", 1) }
    print("pressed close")
case "menu" where args.count == 3:
    let a = app(args[1])
    guard let bar = element(a, "AXMenuBar"),
          let item = elements(bar, "AXChildren").first(where: { string($0, "AXTitle") == args[2] })
    else { die("no menu \(args[2]) in the menu bar", 1) }
    func items() -> [String] {
        guard let menu = elements(item, "AXChildren").first else { return [] }
        return elements(menu, "AXChildren").map { string($0, "AXTitle") ?? "-" }
    }
    let closed = items()
    // Opened as a click opens it: AppKit adds some items (Dictation, Emoji) only then.
    _ = press(item)
    usleep(500_000)
    let opened = items()
    if let menu = elements(item, "AXChildren").first {
        _ = AXUIElementPerformAction(menu, "AXCancel" as CFString)
    }
    let shown = opened.isEmpty ? closed : opened
    for title in shown { print(title) }
case "dock" where args.count == 2:
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
    else { die("the Dock is not running", 1) }
    let d = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(d, 5)
    var target: AXUIElement?
    walk(d) { e, n in
        if n.role == "AXDockItem", string(e, "AXTitle") == args[1] {
            target = e
            return false
        }
        return true
    }
    guard let item = target else { die("no Dock item \(args[1])", 1) }
    guard press(item) else { die("AXPress on the Dock item failed", 1) }
    print("pressed")
case "extras" where args.count == 2:
    guard let bar = element(app(args[1]), "AXExtrasMenuBar") else { die("no menu bar extras", 1) }
    let items = elements(bar, "AXChildren").compactMap(geometry)
    guard !items.isEmpty else { die("no items in the menu bar extras", 1) }
    for r in items { print("\(Int(r.minX)),\(Int(r.minY))\t\(Int(r.width))x\(Int(r.height))") }
default:
    die("usage: ax trusted | ax text|focused|buttons|close|extras <pid> | ax press|state|menu <pid> <label> | ax dock <title>")
}
