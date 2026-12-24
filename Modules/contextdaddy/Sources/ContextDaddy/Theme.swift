import AppKit
import ContextCore
import SwiftUI
import SaaSMakerUI

enum DaddyTheme {
    static let canvas = Color(red: 0.106, green: 0.106, blue: 0.098)
    static let panel = Color(white: 0.12)
    static let raised = Color(white: 0.14)
    static let ink = Color(white: 0.94)
    static let line = Color.white.opacity(0.12)
    static let muted = Color(white: 0.66)
    static let mint = DaddyPalette.mint
    static let blue = DaddyPalette.blue
    static let amber = DaddyPalette.amber
    static let coral = DaddyPalette.coral

    /// Daddy identity over the library's dark preset; evidence keeps its own roles.
    static let palette: SMPalette = {
        var palette = SMPalette.ink.dark.brand(ink, foreground: .black)
        palette.background = canvas
        palette.surface = panel
        palette.card = panel
        palette.foreground = ink
        palette.mutedForeground = muted
        palette.border = line
        palette.hairline = line
        palette.success = mint
        palette.warning = amber
        palette.destructive = coral
        palette.radius = 10
        palette.sansFont = "Figtree"
        palette.displayFont = "Georgia"
        palette.accent = palette.foreground.opacity(0.11)
        palette.input = line
        palette.displayWeight = 600
        palette.displayTracking = -0.025
        palette.textFont = palette.sansFont
        return palette
    }()

    static func type(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Figtree", size: size).weight(weight)
    }

    static func heading(_ size: CGFloat) -> Font {
        size >= 27 ? .custom("Georgia", size: size) : type(size, .semibold)
    }

    static func color(for quality: EvidenceQuality) -> Color {
        switch quality {
        case .measured: mint
        case .derived: blue
        case .estimated, .partial: amber
        case .unavailable: muted
        }
    }

    static func color(for mode: InvocationMode) -> Color {
        switch mode {
        case .automatic: mint
        case .manualOnly: amber
        case .modelOnly: blue
        case .disabled: coral
        case .unsupported, .unverified: muted
        }
    }

    static func color(for pressure: AIContextPressure) -> Color {
        switch pressure {
        case .light: mint
        case .elevated: amber
        case .heavy: coral
        }
    }
}

struct Panel<Content: View>: View {
    let padding: CGFloat
    @ViewBuilder let content: Content

    init(padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        SMCard(padding: padding) { content }
    }
}


enum ContextDoodleTopic: Int {
    case overview = 0
    case explore = 1
    case applications = 2
    case sources = 3
    case projects = 4
    case telemetry = 5
    case cleanup = 6
    case thanks = 7
    case skills = 8
}

private enum ContextArtLoader {
    static func image(named name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return NSImage(contentsOf: sourceRoot.appendingPathComponent("Assets/\(name).png"))
    }
}

struct ContextDoodleArt: View {
    let topic: ContextDoodleTopic
    private static let image = ContextArtLoader.image(named: "PageDoodles")

    var body: some View {
        GeometryReader { geometry in
            if let image = Self.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: geometry.size.width * 3, height: geometry.size.height * 3)
                    .offset(
                        x: -CGFloat(topic.rawValue % 3) * geometry.size.width,
                        y: -CGFloat(topic.rawValue / 3) * geometry.size.height
                    )
            }
        }
        .clipped()
        .blendMode(.lighten)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func appIcon() -> NSImage? {
        guard let sheet = image else { return nil }
        let tile = NSSize(width: sheet.size.width / 3, height: sheet.size.height / 3)
        let icon = NSImage(size: NSSize(width: 512, height: 512))
        icon.lockFocus()
        sheet.draw(
            in: NSRect(x: 0, y: 0, width: 512, height: 512),
            from: NSRect(x: tile.width * 2, y: 0, width: tile.width, height: tile.height),
            operation: .sourceOver,
            fraction: 1
        )
        icon.unlockFocus()
        return icon
    }
}

struct ContextHeroArt: View {
    private static let image = ContextArtLoader.image(named: "AIContext")

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable().scaledToFit().blendMode(.lighten)
            } else {
                ContextDoodleArt(topic: .skills)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct EvidenceBadge: View {
    let quality: EvidenceQuality

    var body: some View {
        SemanticStatusPill(text: quality.rawValue.lowercased(), color: DaddyTheme.color(for: quality))
            .accessibilityLabel(quality.rawValue.uppercased())
    }
}

struct PolicyBadge: View {
    let policy: SkillRuntimePolicy

    var body: some View {
        SemanticStatusPill(
            text: policy.mode == .automatic && !policy.explicit ? "auto · default" : policy.mode.rawValue.lowercased(),
            color: DaddyTheme.color(for: policy.mode)
        )
        .accessibilityLabel(policy.mode == .automatic && !policy.explicit ? "Auto · default" : policy.mode.rawValue)
        .help(policy.reason)
    }
}

/// SMStatusPill has no derived/blue tone. Supply the exact evidence color
/// without changing the branded palette for neighboring content.
private struct SemanticStatusPill: View {
    @Environment(\.smPalette) private var palette
    let text: String
    let color: Color

    var body: some View {
        var evidencePalette = palette
        evidencePalette.brand = color
        return SMStatusPill(text, tone: .brand)
            .environment(\.smPalette, evidencePalette)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Use packaged fonts when available; missing optional fonts must not trap.
    func contextTheme(_ palette: SMPalette, setsWindowAppearance: Bool = true) -> some View {
        _ = ContextUIResources.loaded
        return environment(\.smPalette, palette)
            .tint(palette.brand)
            .foregroundStyle(palette.foreground)
            .font(.custom(palette.sansFont, size: 14, relativeTo: .body))
            .background(palette.background.ignoresSafeArea())
            .preferredColorScheme(setsWindowAppearance ? (palette.isDark ? .dark : .light) : nil)
    }
}
