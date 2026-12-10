import Foundation
import Observation
import SwiftUI

// MARK: - Theme (batch 31, 0.6.0)
//
// Runtime theme colour + appearance. Before this batch the accent was
// a fixed asset (AccentColor #E9552D, forced again by XMGOApp's root
// .tint); every Color.accentColor use site already resolves through
// the environment accent, so switching the root .tint to this store's
// colour re-themes the whole app with no per-view changes. The
// splash keeps its own fixed SplashOrange asset — it is brand art,
// not UI chrome.

// MARK: - Theme colour

/// The six switchable accent colours. Orange is the original brand
/// colour (splash orange #E9552D) and the default for fresh installs;
/// the others are the same saturation family so cards, rings and
/// progress bars keep working at every choice.
enum ThemeColor: String, CaseIterable, Identifiable {
    case orange
    case red
    case blue
    case green
    case purple
    case pink

    var id: String { rawValue }

    var name: String {
        switch self {
        case .orange: return "橙色"
        case .red: return "红色"
        case .blue: return "蓝色"
        case .green: return "绿色"
        case .purple: return "紫色"
        case .pink: return "玫红"
        }
    }

    private var hex: String {
        switch self {
        case .orange: return "E9552D"
        case .red: return "E53935"
        case .blue: return "2E7CF6"
        case .green: return "1FA47A"
        case .purple: return "7C5CFC"
        case .pink: return "E84393"
        }
    }

    var color: Color {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        return Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255)
    }
}

// MARK: - Appearance

/// Light / dark override. System means "no override" — the root view
/// passes nil to .preferredColorScheme and the device setting wins.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Store

/// Observable, UserDefaults-backed theme store, created once in
/// XMGOApp and injected at the root. Selection methods (not didSet)
/// persist, matching PlaybackSettingsStore — a didSet observer does
/// not mix reliably with the @Observable macro's generated accessors.
@MainActor
@Observable
final class ThemeStore {
    private(set) var theme: ThemeColor
    private(set) var appearance: AppAppearance

    @ObservationIgnored private let defaults: UserDefaults

    private static let themeKey = "xmgo.themeColor.v1"
    private static let appearanceKey = "xmgo.appearance.v1"

    /// The colour the root view tints with.
    var accent: Color { theme.color }

    /// The scheme the root view forces; nil follows the system.
    var preferredColorScheme: ColorScheme? { appearance.colorScheme }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.themeKey),
           let value = ThemeColor(rawValue: raw) {
            theme = value
        } else {
            theme = .orange
        }
        if let raw = defaults.string(forKey: Self.appearanceKey),
           let value = AppAppearance(rawValue: raw) {
            appearance = value
        } else {
            appearance = .system
        }
    }

    func selectTheme(_ value: ThemeColor) {
        theme = value
        defaults.set(value.rawValue, forKey: Self.themeKey)
    }

    func selectAppearance(_ value: AppAppearance) {
        appearance = value
        defaults.set(value.rawValue, forKey: Self.appearanceKey)
    }
}

// MARK: - Per-view appearance

/// Applies the runtime appearance override inside this view's own
/// hierarchy. A sheet / full-screen cover presented from the root
/// does not re-apply the root view's .preferredColorScheme after it
/// is already on screen (the account sheet stayed dark while the
/// home behind it had already turned light), so every presented
/// root carries its own copy and follows live changes.
extension View {
    func xmgoAppearance() -> some View {
        modifier(XmgoAppearanceModifier())
    }
}

private struct XmgoAppearanceModifier: ViewModifier {
    @Environment(ThemeStore.self) private var themeStore

    func body(content: Content) -> some View {
        content.preferredColorScheme(themeStore.preferredColorScheme)
    }
}
