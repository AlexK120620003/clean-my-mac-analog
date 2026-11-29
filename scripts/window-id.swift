// Prints the window number of the main CleanAnalog window (for screencapture -l).
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let windows = list.filter { ($0["kCGWindowOwnerName"] as? String) == "CleanAnalog" && ($0["kCGWindowLayer"] as? Int) == 0 }
let main = windows.max { (($0["kCGWindowBounds"] as? [String: Double])?["Width"] ?? 0) < (($1["kCGWindowBounds"] as? [String: Double])?["Width"] ?? 0) }
print(main?["kCGWindowNumber"] as? Int ?? 0)
