import SwiftUI

struct RoutinesView: View {
    @ObservedObject var viewModel: RoutinesViewModel
    @State private var presentedSession: RoutineSession?
    @State private var editing: Routine?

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
                                renameButton(routine)
                                pinButton(routine)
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
                            VStack(alignment: .leading, spacing: 4) {
                                Text(routine.name)
                                    .font(.headline)
                                Text(viewModel.completedToday(routine) ? "✓ Completed today" : routine.itemCountLabel)
                                    .font(.subheadline)
                                    .foregroundStyle(FitnessPalette.muted)
                                if let notes = routine.notes {
                                    Text(notes)
                                        .font(.caption)
                                        .foregroundStyle(FitnessPalette.muted)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            renameButton(routine)
                            pinButton(routine)
                            Button(viewModel.completedToday(routine) ? "Repeat" : "Start") { presentedSession = viewModel.start(routine: routine) }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.borderless)
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityLabel((viewModel.completedToday(routine) ? "Repeat " : "Start ") + routine.name)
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

    private func renameButton(_ routine: Routine) -> some View {
        Button { editing = routine } label: {
            Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Rename \(routine.name)")
    }

    private func pinButton(_ routine: Routine) -> some View {
        let pinned = viewModel.pinned?.id == routine.id
        return Button {
            viewModel.togglePin(routine)
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(pinned ? "Unpin \(routine.name) from Home" : "Pin \(routine.name) to Home")
        .buttonStyle(.borderless)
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
            .navigationTitle(session.routineName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
        "\(items.count) \(items.count == 1 ? "item" : "items")"
    }
}

extension RoutineSession {
    var completedItemCount: Int {
        items.filter(\.isCompleted).count
    }
}
