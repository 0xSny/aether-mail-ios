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

    static let hairline = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.07)
    })

    static let brandGradient = LinearGradient(
        colors: [indigo, cyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    private static let avatarPalettes: [(Color, Color)] = [
        (Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255), Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)),
        (Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255), Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255)),
        (Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255), Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)),
        (Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255), Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)),
        (Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255), Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255)),
        (Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255), Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)),
        (Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255), Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)),
        (Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255), Color(red: 234 / 255, green: 179 / 255, blue: 8 / 255))
    ]

    static func avatarGradient(for seed: String) -> LinearGradient {
        let lower = seed.lowercased()
        var hash: UInt64 = 5381
        for byte in lower.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let pair = avatarPalettes[Int(hash % UInt64(avatarPalettes.count))]
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func attachmentStyle(for filename: String?, mimeType: String?) -> (icon: String, color: Color) {
        let ext = (filename as NSString?)?.pathExtension.lowercased() ?? ""
        let mime = mimeType?.lowercased() ?? ""
        if ext == "pdf" || mime.contains("pdf") {
            return ("doc.richtext.fill", .red)
        }
        if mime.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(ext) {
            return ("photo.fill", cyan)
        }
        if ["zip", "rar", "7z", "tar", "gz"].contains(ext) || mime.contains("zip") {
            return ("doc.zipper", .orange)
        }
        if ["xls", "xlsx", "csv", "numbers"].contains(ext) {
            return ("tablecells.fill", .green)
        }
        if ["doc", "docx", "pages", "txt", "md"].contains(ext) {
            return ("doc.text.fill", indigo)
        }
        return ("paperclip.circle.fill", indigo)
    }
}
