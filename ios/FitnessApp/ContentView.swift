import SwiftUI

enum EditorDestination<Record: Identifiable>: Identifiable {
    case create
    case edit(Record)

    var record: Record? {
        guard case let .edit(record) = self else { return nil }
        return record
    }

    var id: Record.ID? { record?.id }
}

private enum FitnessTab: Hashable {
    case home
    case workouts
    case exercises
    case history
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
            SignInView(viewModel: connectionSettings)
                .onAppear { selectedTab = .home }
        }
    }

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            HomeView(healthEnabled: healthSync.isEnabled, onShowWorkouts: { selectedTab = .workouts })
                .tag(FitnessTab.home)
                .tabItem {
                    Label("Home", systemImage: "house")
                }

            WorkoutTemplatesView()
                .tag(FitnessTab.workouts)
                .tabItem {
                    Label("Workouts", systemImage: "figure.strengthtraining.traditional")
                }

            ExercisesView(onShowWorkouts: { selectedTab = .workouts })
                .tag(FitnessTab.exercises)
                .tabItem {
                    Label("Exercises", systemImage: "list.bullet.rectangle")
                }

            WorkoutHistoryView()
                .tag(FitnessTab.history)
                .tabItem {
                    Label("History", systemImage: "clock.arrow.circlepath")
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
        .task(id: scenePhase) {
            if scenePhase == .active { await connectionSettings.refreshAccount() }
        }
        .task {
            await healthSync.syncIfEnabled()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { healthSync.pause(manual: false) }
            guard phase == .active else { return }
            Task {
                await healthSync.syncIfEnabled()
            }
        }
    }
}
