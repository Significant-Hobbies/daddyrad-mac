import SwiftUI
import SaaSMakerUI
import AppKit

enum AppColors {
    static let canvas = adaptive(dark: NSColor(srgbRed: 0.106, green: 0.106, blue: 0.098, alpha: 1), light: NSColor(white: 0.98, alpha: 1))
    static let panel = adaptive(dark: NSColor(white: 0.12, alpha: 1), light: .white)
    static let ink = adaptive(dark: NSColor(white: 0.94, alpha: 1), light: NSColor(white: 0.08, alpha: 1))
    static let secondary = adaptive(dark: NSColor(white: 0.66, alpha: 1), light: NSColor(white: 0.34, alpha: 1))
    static let mint = adaptive(dark: NSColor(red: 0.42, green: 0.79, blue: 0.62, alpha: 1), light: NSColor(red: 0.08, green: 0.40, blue: 0.27, alpha: 1))
    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

private struct StorageAppearance: ViewModifier {
    @AppStorage("appearanceMode") private var appearance = "dark"
    var override: String?
    func body(content: Content) -> some View {
        let choice = override ?? appearance
        content.preferredColorScheme(choice == "system" ? nil : choice == "light" ? .light : .dark)
    }
}

/// Fleet typography and components with the Daddy-series canvas and evidence colors.
enum DaddyTheme {
    static let palette: SMPalette = {
        var palette = SMPalette.ink.dark.brand(
            AppColors.ink, foreground: .black
        )
        palette.background = AppColors.canvas
        palette.surface = AppColors.panel
        palette.card = AppColors.panel
        palette.foreground = AppColors.ink
        palette.primary = AppColors.ink
        palette.primaryForeground = AppColors.canvas
        palette.brand = AppColors.ink
        palette.brandForeground = AppColors.canvas
        palette.mutedForeground = AppColors.secondary
        palette.accent = palette.foreground.opacity(0.11)
        palette.border = AppColors.ink.opacity(0.10)
        palette.hairline = palette.border
        palette.input = palette.border
        palette.success = DaddyPalette.mint
        palette.warning = DaddyPalette.amber
        palette.destructive = DaddyPalette.coral
        palette.radius = 10
        palette.displayFont = "Georgia"
        palette.displayLowercase = false
        palette.uiLowercase = false
        palette.displayWeight = 600
        palette.displayTracking = -0.025
        return palette
    }()
}

private struct Panel: ViewModifier {
    func body(content: Content) -> some View {
        SMCard(padding: 0) { content }
    }
}

extension View {
    /// Apply the shared palette without its fatal SwiftPM resource accessor.
    func storageTheme(_ palette: SMPalette, appearance: String? = nil) -> some View {
        _ = StorageUIResources.loaded
        return environment(\.smPalette, palette)
            .tint(palette.brand)
            .foregroundStyle(palette.foreground)
            .font(.custom(palette.sansFont, size: 14, relativeTo: .body))
            .background(palette.background.ignoresSafeArea())
            .modifier(StorageAppearance(override: appearance))
    }

    /// Keep the caller's spacing and its single scroll surface.
    func storagePanel() -> some View { modifier(Panel()) }
}

/// Shared by the host window and the embedded storage workspace.
public enum Ember {
    public static let canvas = rgb(0x141414)
    public static let sidebar = rgb(0x1c1c1c)
    public static let panel = rgb(0x242424)
    public static let accent = rgb(0xffba76)
    public static let palette: SMPalette = {
        var p = SMPalette.ink.dark.brand(accent, foreground: canvas)
        p.background = canvas
        p.card = panel
        p.surface = panel
        p.foreground = rgb(0xf5f5f5)
        p.mutedForeground = rgb(0xbbbbbb)
        p.border = rgb(0x393939)
        p.hairline = p.border
        return p
    }()
    static let tiles: [[Color]] = [
        [rgb(0x167869), rgb(0x103c39)], [rgb(0xb05c30), rgb(0x65341e)],
        [rgb(0x356e99), rgb(0x1d394e)], [rgb(0x9c4740), rgb(0x542d25)],
        [rgb(0x58674a), rgb(0x303e2c)]
    ]
    private static func rgb(_ value: Int) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
