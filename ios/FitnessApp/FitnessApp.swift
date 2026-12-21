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
    @StateObject private var widgetRouter = HomeWidgetRouter()

    init() {
        DailyCheckIn.shared.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(widgetRouter: widgetRouter)
                .preferredColorScheme(appearancePreference.colorScheme)
                .tint(FitnessPalette.accent)
                .background(FitnessPalette.canvas.ignoresSafeArea())
                .onOpenURL(perform: widgetRouter.open)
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
    static let accent = adaptive(
        light: (0.345, 0.388, 0.224),
        dark: (0.769, 0.835, 0.565)
    )
    static let accentInk = adaptive(
        light: (0.988, 0.980, 0.961),
        dark: (0.110, 0.137, 0.067)
    )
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

enum FitnessControls {
    static let radius: CGFloat = 8
    static let stepperRadius: CGFloat = 6
    static let touch: CGFloat = 44
}

struct FitnessFilledButtonStyle: ButtonStyle {
    var compact = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(FitnessPalette.accentInk)
            .padding(.horizontal, compact ? 12 : 14)
            .frame(minHeight: compact ? 32 : FitnessControls.touch)
            .background {
                RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                    .fill(FitnessPalette.accent.opacity(configuration.isPressed ? 0.84 : 1))
            }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct FitnessOutlineButtonStyle: ButtonStyle {
    var quiet = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(quiet ? FitnessPalette.muted : FitnessPalette.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: FitnessControls.touch)
            .background {
                RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                    .fill(fill(isPressed: configuration.isPressed))
            }
            .overlay {
                RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                    .stroke(FitnessPalette.line, lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.45)
    }

    private func fill(isPressed: Bool) -> Color {
        if isPressed {
            return FitnessPalette.surfaceMuted
        }
        return quiet ? .clear : FitnessPalette.surface
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func fitnessBareBackground() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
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
