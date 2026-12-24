import CoreGraphics
let want = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) : nil
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where w["kCGWindowOwnerName"] as? String == "diskSpacer" && w["kCGWindowLayer"] as? Int == 0 && (want == nil || w["kCGWindowOwnerPID"] as? Int == want) { print(w["kCGWindowNumber"]!); break }
