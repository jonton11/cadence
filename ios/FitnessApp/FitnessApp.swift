import SwiftUI
import UIKit

enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "appearancePreference"

    var id: Self { self }

    var title: String {
        switch self {
        case .system:
            "System"
        case .light:
            "Light"
        case .dark:
            "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            nil
        case .light:
            .light
        case .dark:
            .dark
        }
    }
}

@main
struct FitnessApp: App {
    @AppStorage(AppearancePreference.storageKey)
    private var appearancePreference = AppearancePreference.system

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(appearancePreference.colorScheme)
                .tint(FitnessPalette.accent)
                .background(FitnessPalette.canvas.ignoresSafeArea())
        }
    }
}

enum FitnessPalette {
    static let canvas = adaptive(
        light: (0.953, 0.941, 0.910),
        dark: (0.090, 0.082, 0.071)
    )
    static let surface = adaptive(
        light: (0.988, 0.980, 0.961),
        dark: (0.141, 0.129, 0.110)
    )
    static let surfaceMuted = adaptive(
        light: (0.933, 0.914, 0.875),
        dark: (0.188, 0.173, 0.149)
    )
    static let line = adaptive(
        light: (0.867, 0.843, 0.796),
        dark: (0.290, 0.263, 0.224)
    )
    static let ink = adaptive(
        light: (0.110, 0.098, 0.082),
        dark: (0.953, 0.937, 0.902)
    )
    static let muted = adaptive(
        light: (0.420, 0.388, 0.337),
        dark: (0.710, 0.675, 0.612)
    )
    static let accent = Color(red: 0.365, green: 0.400, blue: 0.251)
    static let accentInk = Color(red: 0.965, green: 0.953, blue: 0.918)
    static let accentSoft = adaptive(
        light: (0.902, 0.914, 0.847),
        dark: (0.227, 0.247, 0.180)
    )
    static let danger = adaptive(
        light: (0.545, 0.227, 0.188),
        dark: (0.902, 0.635, 0.580)
    )

    private static func adaptive(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let channel = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: channel.0, green: channel.1, blue: channel.2, alpha: 1)
        })
    }
}

extension View {
    func fitnessChrome() -> some View {
        scrollContentBackground(.hidden)
            .background(FitnessPalette.canvas.ignoresSafeArea())
            .toolbarBackground(FitnessPalette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .tint(FitnessPalette.accent)
    }
}
