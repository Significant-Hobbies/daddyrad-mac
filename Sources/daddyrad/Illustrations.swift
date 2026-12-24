import AppKit
import SwiftUI

enum Journal {
    static let paper = Color(red: 0.106, green: 0.106, blue: 0.098)
    static let cream = Color(red: 0.97, green: 0.93, blue: 0.82)
    static let green = Color(red: 0.62, green: 0.87, blue: 0.70)
    static let muted = Color(red: 0.75, green: 0.74, blue: 0.69)
    static let rule = cream.opacity(0.18)

    static func heading(_ size: CGFloat) -> Font { .custom("Georgia", size: size) }
    static func label(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .semibold, design: .monospaced))
            .tracking(1.2).foregroundStyle(green)
    }
}

enum Illustration: Hashable {
    case cart, kite, tea, stars, garden, sketch(Int)

    static func daily(on date: Date, calendar: Calendar = .current) -> Self {
        let week: [Self] = [.tea, .kite, .sketch(1), .garden, .stars, .sketch(7), .cart]
        return week[calendar.component(.weekday, from: date) - 1]
    }

    static func scene(for tool: Destination) -> Self {
        switch tool.workspace {
        case .overview: return .cart
        case .network: return .kite
        case .agents:
            switch tool.key {
            case "skills", "plugins": return .sketch(8)
            case "memory", "files": return .sketch(3)
            case "projects": return .sketch(4)
            case "cleanup": return .sketch(6)
            default: return .sketch(5)
            }
        case .browser:
            switch tool.key {
            case "attention": return .tea
            case "history", "tabs": return .sketch(3)
            case "router": return .kite
            case "dashboard": return .sketch(5)
            default: return .sketch(0)
            }
        case .storage:
            switch tool.key {
            case "cleanup", "easy-move": return .cart
            case "projects", "worktrees", "history": return .sketch(4)
            case "applications", "app-data": return .sketch(2)
            case "drive-monitoring", "developer": return .sketch(0)
            case "ai-sessions", "agent-access": return .sketch(8)
            case "duplicates": return .sketch(3)
            default: return .sketch(1)
            }
        case .performance:
            switch tool.key {
            case "thermals": return .tea
            case "memory", "processes": return .sketch(0)
            case "agents": return .sketch(8)
            case "ports": return .kite
            case "culprits", "diagnose": return .sketch(1)
            case "alerts": return .stars
            default: return .sketch(5)
            }
        }
    }
}

struct JournalArt: View {
    let scene: Illustration
    private static let sprites = artwork("PageDoodles")
    private static let cart = artwork("Welcome")

    private static func artwork(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") { return NSImage(contentsOf: url) }
        #if DEBUG
        // SwiftPM previews run without the storage assets copied by package.py.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: root.appendingPathComponent("Modules/storagedaddy/Assets/\(name).png"))
        #else
        return nil
        #endif
    }
    private static let drawings: [Illustration: NSImage] = {
        var result = [Illustration: NSImage]()
        for (key, name) in [(Illustration.tea, "Tea"), (.kite, "Kite"), (.garden, "Garden"), (.stars, "Stars")] {
            result[key] = Bundle.module.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:))
        }
        return result
    }()

    var body: some View {
        GeometryReader { bounds in
            let size = bounds.size
            if case .sketch(let index) = scene, let image = Self.sprites {
                let side = min(size.width, size.height * 1.16)
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: side * 3, height: side * 3)
                    .offset(x: -CGFloat(index % 3) * side, y: -CGFloat(index / 3) * side)
                    .frame(width: side, height: side, alignment: .topLeading).clipped()
                    .position(x: size.width / 2, y: size.height / 2)
            } else if let image = (scene == .cart ? Self.cart : Self.drawings[scene]) ?? Self.drawings[.tea] {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size.width, height: size.height)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .blendMode(.lighten).allowsHitTesting(false).accessibilityHidden(true)
    }
}
