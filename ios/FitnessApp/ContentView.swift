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
            SignedInTabs(connectionSettings: connectionSettings, healthSync: healthSync)
        } else {
            SignInView(viewModel: connectionSettings)
        }
    }
}

private struct SignedInTabs: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var restDays = RestDayJournal()
    @State private var selectedTab = FitnessTab.home
    @StateObject private var routines = RoutinesViewModel()
    @ObservedObject var connectionSettings: ConnectionSettingsViewModel
    @ObservedObject var healthSync: HealthSyncViewModel

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(healthEnabled: healthSync.isEnabled, nutritionEnabled: healthSync.nutritionEnabled,
                     onShowWorkouts: { selectedTab = .workouts })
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
        .environmentObject(routines)
        .onDisappear {
            if !connectionSettings.hasCredentials { routines.stopSync() }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await routines.load() }
        }
        .toolbarBackground(FitnessPalette.canvas, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .task(id: scenePhase) {
            if scenePhase == .active { await connectionSettings.refreshAccount() }
        }
        .task {
            await healthSync.syncIfEnabled()
        }
        .environmentObject(restDays)
        .task(id: scenePhase) {
            if scenePhase == .active { await restDays.refreshRecent() }
        }
        .task(id: scenePhase == .active && restDays.hasPending) {
            guard scenePhase == .active else { return }
            await restDays.retryWhilePending()
        }
        .task(id: healthSync.waitingForServer && scenePhase == .active) {
            guard scenePhase == .active else { return }
            await healthSync.retryWhileWaiting()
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
