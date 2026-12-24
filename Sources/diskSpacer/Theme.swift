import SwiftUI
import AppKit
import DiskCore

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light) }
    }
}

/// Colours follow printed land-use maps: water blues for media, fields and earth for things that grow back,
/// built-up greys for apps. Colour always means file kind, except `clear` and `caution`.
enum Theme {
    static let action = Color(nsColor: .pair(0x17659B, 0x4BA3DB))
    static let clear = Color(nsColor: .pair(0x2B7A4B, 0x62BD85))
    static let caution = Color(nsColor: .pair(0x9A6200, 0xE3AC4A))
    static let paper = NSColor.pair(0xEDEFEC, 0x1D2022)
    static let frame = [NSColor.pair(0xDDE1DD, 0x2B2F32), .pair(0xCFD5D0, 0x363B3F), .pair(0xC2C9C4, 0x42484C)]
    static let ink = NSColor.pair(0x1C2422, 0xE9ECEA)

    static func color(_ k: Kind) -> NSColor {
        switch k {
        case .video: .pair(0x2C6A9E, 0x3F82B9)
        case .image: .pair(0x77AECF, 0x74AFD2)
        case .audio: .pair(0x3F9490, 0x4AA39E)
        case .document: .pair(0xCB7C8D, 0xCE8293)
        case .code: .pair(0x5B8F5A, 0x6CA36A)
        case .dependency: .pair(0xD8B04C, 0xD3AC4D)
        case .build: .pair(0xB88F62, 0xB78F66)
        case .git: .pair(0xB4583F, 0xC2684F)
        case .data: .pair(0x6F6791, 0x8980B0)
        case .archive: .pair(0x97994A, 0xA2A455)
        case .app: .pair(0x77838C, 0x838F98)
        case .other: .pair(0xA9AFAB, 0x6D7472)
        }
    }

    static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight).width(.expanded).monospacedDigit() }
}

struct KindSwatch: View {
    let kind: Kind
    var body: some View { RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: Theme.color(kind))).frame(width: 10, height: 10) }
}

/// The same diagonal hatch the map uses for land that can be cleared.
struct Hatch: Shape {
    var gap: CGFloat = 5
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = -r.height
        while x < r.width { p.move(to: CGPoint(x: x, y: r.height)); p.addLine(to: CGPoint(x: x + r.height, y: 0)); x += gap }
        return p
    }
}

struct HatchSwatch: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: Theme.color(.dependency)))
            .overlay(Hatch(gap: 4).stroke(Color(nsColor: Theme.ink).opacity(0.75), lineWidth: 1.2)).clipShape(RoundedRectangle(cornerRadius: 2))
            .frame(width: 18, height: 12)
    }
}

enum When {
    static func short(_ t: Int32) -> String {
        guard t > 0 else { return "–" }
        return Date(timeIntervalSince1970: Double(t)).formatted(.dateTime.day().month(.abbreviated).year())
    }
    static func ago(_ t: Int32) -> String {
        guard t > 0 else { return "unknown" }
        let days = Int(Date().timeIntervalSince1970 - Double(t)) / 86400
        switch days {
        case ..<1: return "today"
        case 1: return "yesterday"
        case ..<31: return "\(days) days ago"
        case ..<61: return "last month"
        case ..<365: return "\(days / 30) months ago"
        default: return days < 730 ? "over a year ago" : "\(days / 365) years ago"
        }
    }
}

func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(Fmt.count(n)) \(n == 1 ? one : many ?? one + "s")" }
