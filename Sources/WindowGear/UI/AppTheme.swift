import AppKit
import SwiftUI

enum AppearanceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    static let userDefaultsKey = "com.sunshow.windowgear.appearanceMode"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var menuTitle: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色模式"
        case .dark: return "深色模式"
        }
    }

    var iconSymbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func resolvedIsDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .system: return systemIsDark
        case .light: return false
        case .dark: return true
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AppearanceMode {
        guard let raw = defaults.string(forKey: userDefaultsKey),
              let mode = AppearanceMode(rawValue: raw) else {
            return .system
        }
        return mode
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.userDefaultsKey)
    }

    @MainActor
    static func detectSystemIsDark() -> Bool {
        if let app = NSApp, app.appearance == nil {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

struct ThemePalette: Equatable, Sendable {
    let isDark: Bool

    static let dark = ThemePalette(isDark: true)
    static let light = ThemePalette(isDark: false)

    static func forAppearance(_ appearance: NSAppearance?) -> ThemePalette {
        let dark = appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? .dark : .light
    }

    var colorScheme: ColorScheme {
        isDark ? .dark : .light
    }

    // MARK: - AppKit Chrome & Custom NSView Surfaces

    var nsSidebarAndRailBackground: NSColor {
        isDark
            ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.99)
            : NSColor(calibratedRed: 0.945, green: 0.950, blue: 0.962, alpha: 0.99)
    }

    var nsTabBarBackground: NSColor {
        isDark
            ? NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.17, alpha: 0.99)
            : NSColor(calibratedRed: 0.965, green: 0.968, blue: 0.978, alpha: 0.99)
    }

    var nsViewportOverlayBackground: NSColor {
        isDark
            ? NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.98)
            : NSColor(calibratedRed: 0.976, green: 0.980, blue: 0.988, alpha: 0.99)
    }

    var nsPromptCardBackground: NSColor {
        isDark
            ? NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 0.98)
            : NSColor(calibratedRed: 0.992, green: 0.994, blue: 1.0, alpha: 0.99)
    }

    var nsMatteBackground: NSColor {
        isDark
            ? NSColor(calibratedRed: 0.075, green: 0.082, blue: 0.098, alpha: 0.99)
            : NSColor(calibratedRed: 0.905, green: 0.914, blue: 0.930, alpha: 0.99)
    }

    var nsRailSeam: NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.13)
    }

    var nsMatteSeam: NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.10)
    }

    var nsOuterPerimeterBorder: NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.18)
    }

    var nsOverflowPillForeground: NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.14, alpha: 0.95)
    }

    func nsOverflowPillBackground(isHovered: Bool) -> NSColor {
        if isDark {
            return NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.38 : 0.22)
        } else {
            return NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.24 : 0.14)
        }
    }

    // MARK: - SwiftUI Surfaces

    var sidebarBackground: Color {
        Color(nsColor: nsSidebarAndRailBackground)
    }

    var tabBarBackground: Color {
        Color(nsColor: nsTabBarBackground)
    }

    var overlayBackground: Color {
        Color(nsColor: nsViewportOverlayBackground)
    }

    var promptBackground: Color {
        Color(nsColor: nsPromptCardBackground)
    }

    var cardBackground: Color {
        isDark ? Color.white.opacity(0.045) : Color.white
    }

    var cardBorder: Color {
        isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.085)
    }

    var secondaryCardBackground: Color {
        isDark ? Color.white.opacity(0.035) : Color.white.opacity(0.82)
    }

    var secondaryCardBorder: Color {
        isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.075)
    }

    var subtleRowFill: Color {
        isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035)
    }

    var segmentedTrackFill: Color {
        isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.055)
    }

    var controlFill: Color {
        isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.055)
    }

    var elevatedControlFill: Color {
        isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.095)
    }

    var inputBackground: Color {
        isDark ? Color.white.opacity(0.065) : Color.white
    }

    var inputBorder: Color {
        isDark ? Color.white.opacity(0.115) : Color.black.opacity(0.14)
    }

    var recessedBoxBackground: Color {
        isDark ? Color.black.opacity(0.26) : Color.black.opacity(0.035)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    var chromeBorder: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.11)
    }

    var neutralBadgeFill: Color {
        isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.08)
    }

    var collapsedBadgeFill: Color {
        isDark
            ? Color(red: 0.26, green: 0.28, blue: 0.33)
            : Color(red: 0.44, green: 0.48, blue: 0.55)
    }

    func sidebarRowFill(isSelected: Bool) -> Color {
        if isSelected {
            return Color.accentColor.opacity(isDark ? 0.26 : 0.14)
        }
        return isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.03)
    }

    func sidebarRowBorder(isSelected: Bool) -> Color {
        isSelected ? Color.accentColor.opacity(isDark ? 0.72 : 0.52) : Color.clear
    }

    func tabItemFill(isActive: Bool) -> Color {
        if isActive {
            return isDark ? Color.white.opacity(0.16) : Color.white
        }
        return isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.045)
    }

    func tabItemBorder(isActive: Bool) -> Color {
        if isActive {
            return Color.accentColor.opacity(isDark ? 0.80 : 0.65)
        }
        return isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.085)
    }

    // MARK: - Typography & Icon Foregrounds

    var primaryText: Color {
        isDark ? Color.white : Color(red: 0.09, green: 0.11, blue: 0.14)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.82) : Color(red: 0.18, green: 0.21, blue: 0.27)
    }

    var mutedText: Color {
        isDark ? Color.white.opacity(0.58) : Color(red: 0.33, green: 0.37, blue: 0.44)
    }

    var tertiaryText: Color {
        isDark ? Color.white.opacity(0.40) : Color(red: 0.46, green: 0.50, blue: 0.57)
    }

    var disabledText: Color {
        isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.22)
    }

    var onAccentText: Color {
        Color.white
    }

    // MARK: - Semantic Accents & Tints

    var infoAccent: Color {
        isDark ? Color.cyan : Color(red: 0.02, green: 0.47, blue: 0.68)
    }

    var infoBadgeFill: Color {
        isDark ? Color.cyan.opacity(0.16) : Color(red: 0.02, green: 0.50, blue: 0.72).opacity(0.13)
    }

    var infoBorder: Color {
        isDark ? Color.cyan.opacity(0.35) : Color(red: 0.02, green: 0.50, blue: 0.72).opacity(0.32)
    }

    var successAccent: Color {
        isDark ? Color.green : Color(red: 0.08, green: 0.55, blue: 0.24)
    }

    var successBadgeFill: Color {
        isDark ? Color.green.opacity(0.15) : Color(red: 0.08, green: 0.55, blue: 0.24).opacity(0.13)
    }

    var warningAccent: Color {
        isDark ? Color.orange : Color(red: 0.78, green: 0.40, blue: 0.02)
    }

    var warningBadgeFill: Color {
        isDark ? Color.orange.opacity(0.15) : Color(red: 0.85, green: 0.45, blue: 0.04).opacity(0.13)
    }

    var purpleAccent: Color {
        isDark ? Color.purple.opacity(0.92) : Color(red: 0.50, green: 0.22, blue: 0.78)
    }

    var dangerAccent: Color {
        isDark ? Color.red.opacity(0.92) : Color(red: 0.80, green: 0.16, blue: 0.18)
    }

    var accentTintFill: Color {
        Color.accentColor.opacity(isDark ? 0.20 : 0.12)
    }

    var accentStrongTintFill: Color {
        Color.accentColor.opacity(isDark ? 0.32 : 0.15)
    }
}
