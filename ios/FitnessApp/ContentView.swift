import SwiftUI

private enum FitnessTab: Hashable {
    case home
    case workouts
    case history
    case exercises
    case settings
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = FitnessTab.home

    @StateObject private var connectionSettings: ConnectionSettingsViewModel
    @StateObject private var healthSync: HealthSyncViewModel

    init(
        connectionSettings: ConnectionSettingsViewModel = ConnectionSettingsViewModel(),
        healthSync: HealthSyncViewModel = HealthSyncViewModel()
    ) {
        connectionSettings.onCredentialsChange = {
            healthSync.resetForCredentialChange()
        }
        _connectionSettings = StateObject(wrappedValue: connectionSettings)
        _healthSync = StateObject(wrappedValue: healthSync)
    }

    var body: some View {
        if connectionSettings.hasCredentials {
            mainTabs
        } else {
            NavigationStack {
                ConnectionSettingsView(
                    viewModel: connectionSettings,
                    isRequired: true,
                    healthSyncViewModel: healthSync
                )
            }
        }
    }

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            HomeView(onShowHistory: { selectedTab = .history })
                .tag(FitnessTab.home)
                .tabItem {
                    Label("Home", systemImage: "house")
                }

            WorkoutTemplatesView()
                .tag(FitnessTab.workouts)
                .tabItem {
                    Label("Workouts", systemImage: "figure.strengthtraining.traditional")
                }

            WorkoutHistoryView()
                .tag(FitnessTab.history)
                .tabItem {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }

            ExercisesView()
                .tag(FitnessTab.exercises)
                .tabItem {
                    Label("Exercises", systemImage: "list.bullet.rectangle")
                }

            NavigationStack {
                ConnectionSettingsView(
                    viewModel: connectionSettings,
                    healthSyncViewModel: healthSync
                )
            }
            .tag(FitnessTab.settings)
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .toolbarBackground(FitnessPalette.canvas, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .task {
            await healthSync.syncIfEnabled()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else {
                return
            }
            Task {
                await healthSync.syncIfEnabled()
            }
        }
    }
}
