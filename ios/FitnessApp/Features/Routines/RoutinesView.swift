import SwiftUI

struct RoutinesView: View {
    @ObservedObject var viewModel: RoutinesViewModel
    @State private var presentedSession: RoutineSession?
    @State private var editing: Routine?
    @State private var daily: DailyRoute?

    private var isEmpty: Bool {
        viewModel.routines.isEmpty && viewModel.activeSessions.isEmpty
    }

    var body: some View {
        List {
            ForEach(viewModel.nameConflicts) { routine in
                Section("Choose a routine name") {
                    Button("Keep iPhone · " + routine.name) { viewModel.resolveName(routine.id, keepLocal: true) }
                    Button("Use Mac · " + (viewModel.serverName(routine.id) ?? "")) {
                        viewModel.resolveName(routine.id, keepLocal: false)
                    }
                }
            }
            if viewModel.hasPending {
                Label(viewModel.needsAttention ? "Routine sync needs attention. Pull to retry." : "Saved on iPhone · Sync pending",
                      systemImage: viewModel.needsAttention ? "exclamationmark.triangle" : "icloud.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let error = viewModel.loadError, isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Button("Try again") { Task { await viewModel.load() } }
                } footer: {
                    Text("Connect to your server once to download routines for offline use.")
                }
            }
            if !isEmpty && viewModel.loadError != nil && !viewModel.hasPending {
                Button("Showing saved routines · Retry") { Task { await viewModel.load() } }
                    .font(.subheadline)
            }
            if let errorMessage = viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            if !viewModel.activeSessions.isEmpty {
                Section("In progress") {
                    ForEach(viewModel.activeSessions) { session in
                        HStack {
                            Button {
                                presentedSession = session
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(viewModel.routines.first { $0.id == session.routineID }?.name ?? session.routineName)
                                        .font(.headline)
                                        .foregroundStyle(FitnessPalette.ink)
                                    Text(session.progressLabel)
                                        .font(.subheadline)
                                        .foregroundStyle(FitnessPalette.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if let routine = viewModel.routines.first(where: { $0.id == session.routineID }) {
                                options(routine)
                            }
                            Button("Resume") { presentedSession = session }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.borderless)
                                .frame(minHeight: 44)
                        }
                    }
                }
            }

            let available = viewModel.routines.filter { viewModel.active(for: $0) == nil }
            if !available.isEmpty {
                Section("Available") {
                    ForEach(available) { routine in
                        HStack {
                            DailyRoutineRow(viewModel: viewModel, routine: routine, route: $daily)
                            options(routine)
                        }
                    }
                }
            }
        }
        .overlay {
            if isEmpty && viewModel.loadError == nil && viewModel.errorMessage == nil {
                if viewModel.hasLoaded {
                    ContentUnavailableView(
                        "No Routines Yet",
                        systemImage: "checklist",
                        description: Text("Create a routine from the web app to get started.")
                    )
                    .allowsHitTesting(false)
                } else {
                    ProgressView("Loading routines…")
                        .accessibilityLabel("Loading routines")
                }
            }
        }
        .toolbar {
            if viewModel.isLoading && (!isEmpty || viewModel.hasLoaded) {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView().accessibilityLabel("Updating routines")
                }
            }
        }
        .navigationTitle("Routines")
        .navigationBarTitleDisplayMode(.inline)
        .fitnessChrome()
        .refreshable {
            await viewModel.load()
        }
        .task {
            await viewModel.load()
        }
        .sheet(item: $daily) { route in
            DailySheet(viewModel: viewModel, route: route)
        }
        .sheet(item: $editing) { routine in
            RenameRoutine(viewModel: viewModel, routine: routine, name: routine.name)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $presentedSession) { session in
            NavigationStack {
                ActiveRoutineView(
                    viewModel: viewModel,
                    sessionID: session.id
                )
            }
        }
    }

    private func options(_ routine: Routine) -> some View {
        let selected = viewModel.pinned?.id == routine.id
        return Menu {
            Button("Rename", systemImage: "pencil") { editing = routine }
            Button(selected ? "Remove from Today" : (viewModel.pinned == nil ? "Add to Today" : "Replace daily routine"),
                   systemImage: selected ? "calendar.badge.minus" : "calendar.badge.plus") {
                viewModel.togglePin(routine)
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Options for \(routine.name)")
    }
}

// Inspecting a routine must never create a session, even after a finish.
struct DailyRoutineRow: View {
    @ObservedObject var viewModel: RoutinesViewModel
    let routine: Routine
    @Binding var route: DailyRoute?

    private var active: RoutineSession? { viewModel.active(for: routine) }
    private var finished: RoutineSession? { viewModel.latestToday(routine) }

    var body: some View {
        if active == nil, let finished {
            CompletedRow(title: finished.routineName, detail: finished.resultSummary) {
                route = DailyRoute(routine: routine)
            }
        } else {
            HStack(spacing: 10) {
                Button {
                    route = DailyRoute(routine: routine, sessionID: active?.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(routine.name).font(.headline).foregroundStyle(FitnessPalette.ink)
                        Text(active?.progressLabel ?? routine.itemCountLabel)
                            .font(.subheadline).foregroundStyle(FitnessPalette.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button(active == nil ? "Start" : "Resume") {
                    if let session = viewModel.start(routine: routine) {
                        route = DailyRoute(routine: routine, sessionID: session.id)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .buttonStyle(.borderless)
                .tint(FitnessPalette.accent)
            }
        }
    }
}

struct DailyRoute: Identifiable {
    let routine: Routine
    var sessionID: UUID?
    var id: UUID { routine.id }
}

struct DailySheet: View {
    @ObservedObject var viewModel: RoutinesViewModel
    let route: DailyRoute
    @State private var started: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let routine = route.routine
        let finished = viewModel.latestToday(routine)
        NavigationStack {
            if let sessionID = started ?? route.sessionID {
                ActiveRoutineView(viewModel: viewModel, sessionID: sessionID)
            } else {
                Group {
                    if let finished {
                        RoutineHistoryDetailView(session: finished, recent: viewModel.recent)
                    } else {
                        let snapshot = routine.preview()
                        WorkoutSheet(session: snapshot.workout(in: [routine]), store: .live,
                                     routineItems: snapshot.items, routineHistory: viewModel.recent, onEntry: nil) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(routine.itemCountLabel)
                                if let notes = routine.notes { Text(notes) }
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FitnessPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } actions: { _ in EmptyView() }
                        .navigationTitle(routine.name)
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .fitnessChrome()
                .toolbar { Button("Close") { dismiss() } }
                .safeAreaInset(edge: .bottom) {
                    VStack {
                        if let error = viewModel.errorMessage { Text(error).foregroundStyle(.red) }
                        SessionFinishButton(title: finished == nil ? "Start routine" : "Repeat", action: start)
                    }
                }
            }
        }
    }

    private func start() {
        guard let latest = viewModel.routines.first(where: { $0.id == route.id }), latest == route.routine else {
            viewModel.errorMessage = "The routine changed. Close and reopen it before starting."
            return
        }
        started = viewModel.start(routine: latest)?.id
    }
}

private struct RenameRoutine: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: RoutinesViewModel
    let routine: Routine
    @State var name: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Routine name", text: $name)
                        .focused($focused)
                        .disabled(saving)
                } footer: {
                    Text(error ?? "Saves on this iPhone and syncs when connected. Past sessions keep their original name.")
                }
            }
            .fitnessChrome()
            .navigationTitle("Rename routine")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { focused = true }
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving = true
                        Task {
                            error = await viewModel.rename(routine, to: name)
                            saving = false
                            if error == nil { dismiss() }
                        }
                    }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct ActiveRoutineView: View {
    @ObservedObject var viewModel: RoutinesViewModel
    let sessionID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entry: SetEntry?
    @State private var before: WorkoutSession?
    @State private var finishingEarly = false
    @State private var skipping: WorkoutSessionExercise?
    @State private var completionCount = 0

    var body: some View {
        if let session = viewModel.activeSessions.first(where: { $0.id == sessionID }) {
            let workout = session.workout(in: viewModel.routines)
            WorkoutSheet(session: before ?? workout, store: .live, routineItems: session.items,
                         routineHistory: viewModel.recent, toggle: { viewModel.toggle(itemID: $0, in: sessionID) },
                         onEntry: { selection in
                             before = workout
                             entry = selection
                         }) {
                SessionProgress(session: workout, pending: viewModel.isPending(sessionID), error: viewModel.errorMessage)
            } actions: { exercise in
                if !exercise.hasRemainingSets {
                    ExerciseCompletion(exercise: exercise)
                } else if session.items.first(where: { $0.id == exercise.id })?.usesSets == true {
                    Menu {
                        Button(skipTitle(for: exercise), systemImage: "forward.end") { skipping = exercise }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Options for \(exercise.selectedExercise.name)")
                }
            }
            .confirmationDialog(skipping?.selectedExercise.name ?? "Skip sets?",
                                isPresented: Binding(get: { skipping != nil }, set: { if !$0 { skipping = nil } }),
                                titleVisibility: .visible, presenting: skipping) { exercise in
                Button(skipTitle(for: exercise), role: .destructive) {
                    viewModel.skipRemaining(exercise, in: sessionID)
                }
            } message: { _ in
                Text("Sets you already logged will be kept.")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.items.allSatisfy(\.isCompleted) {
                    SessionFinishButton(title: "Finish routine") {
                        if viewModel.complete(sessionID: sessionID) { dismiss() }
                    }
                }
            }
            .finishEarlyConfirmation($finishingEarly) {
                if viewModel.complete(sessionID: sessionID, skippingRemaining: true) { dismiss() }
            }
            .navigationTitle(session.routineName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !session.items.allSatisfy(\.isCompleted) {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Finish early", systemImage: "checkmark.circle") { finishingEarly = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Routine actions")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Close routine")
                }
            }
            .fitnessChrome()
            .sensoryFeedback(.impact(weight: .light), trigger: completionCount)
            .sheet(item: $entry, onDismiss: {
                if let before, workout.completedExercise(since: before) {
                    completionCount += 1
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.32)) { self.before = nil }
                } else {
                    before = nil
                }
            }) { selection in
                let item = session.items.first { $0.id == selection.exercise.id }
                RepEntryView(entry: selection, timed: item?.targetMode == .duration,
                             error: { viewModel.errorMessage }) { reps, load in
                    viewModel.record(selection, reps: reps, load: load, in: sessionID)
                }
            }
        } else {
            ContentUnavailableView("Routine Unavailable", systemImage: "checklist")
        }
    }
}

extension RoutineSessionItem {
    var targetSummary: String {
        switch targetMode {
        case .completionOnly:
            "Complete once"
        case .reps:
            countTarget(unit: "reps", value: targetReps)
        case .duration:
            countTarget(unit: "sec", value: targetDurationSeconds)
        case .loadOptional:
            "\(countTarget(unit: "reps", value: targetReps)) - load optional"
        }
    }

    private func countTarget(unit: String, value: Int?) -> String {
        let target = value.map { "\($0) \(unit)" } ?? unit.capitalized
        guard let sets else {
            return target
        }

        return "\(sets) x \(target)"
    }
}

extension Routine {
    var itemCountLabel: String {
        let count = items.reduce(0) { $0 + ($1.targetMode == .completionOnly ? 1 : ($1.sets ?? 1)) }
        let exercises = "\(items.count) \(items.count == 1 ? "exercise" : "exercises")"
        return count == items.count ? exercises : "\(exercises) · \(count) sets"
    }
}

extension RoutineSession {
    var completedItemCount: Int {
        items.filter(\.isCompleted).count
    }
}
