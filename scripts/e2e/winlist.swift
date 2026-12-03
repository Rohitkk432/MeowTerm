// Lists on-screen windows front to back: owner pid, window number, layer, bounds, owner name.
// Read only; it posts nothing. usage: winlist [pid]
import CoreGraphics
import Foundation
let want = CommandLine.arguments.count > 1 ? Int32(CommandLine.arguments[1]) : nil
let list = CGWindowListCopyWindowInfo((CommandLine.arguments.count > 2 ? [.optionAll] : [.optionOnScreenOnly]), kCGNullWindowID) as? [[String: Any]] ?? []
for (z, w) in list.enumerated() {
    let pid = (w[kCGWindowOwnerPID as String] as? Int32) ?? 0
    if let want = want, want != pid { continue }
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print("\(z)\t\(pid)\t\(w[kCGWindowNumber as String] ?? 0)\t\(w[kCGWindowLayer as String] ?? 0)\t\(b["X"] ?? 0)\t\(b["Y"] ?? 0)\t\(b["Width"] ?? 0)\t\(b["Height"] ?? 0)\t\(w[kCGWindowOwnerName as String] ?? "")\t\(w[kCGWindowName as String] ?? "")")
}
