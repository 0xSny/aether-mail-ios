import SwiftUI
import UIKit

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深空深色"
        case .light: return "纯净浅色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

enum AetherTheme {
    static let indigo = Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255)   // #6366f1
    static let cyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)      // #06b6d4

    static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 11 / 255, green: 15 / 255, blue: 25 / 255, alpha: 1)    // #0b0f19
            : UIColor(red: 246 / 255, green: 248 / 255, blue: 252 / 255, alpha: 1)
    })

    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 18 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)    // #121827
            : UIColor.white
    })

    static let elevatedSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 26 / 255, green: 34 / 255, blue: 54 / 255, alpha: 1)
            : UIColor(red: 238 / 255, green: 242 / 255, blue: 248 / 255, alpha: 1)
    })

    static let border = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.08)
    })

    static let brandGradient = LinearGradient(
        colors: [indigo, cyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
