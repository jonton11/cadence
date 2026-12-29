import SwiftUI

struct ActiveWorkoutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var widgetRouter: HomeWidgetRouter
    @StateObject private var viewModel: ActiveWorkoutViewModel
    @State private var finishingEarly = false
    @State private var isConfirmingCancel = false
    @State private var isConfirmingSkip = false
    @State private var isShowingExerciseSwap = false
    @State private var isShowingNewExercise = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completionCount = 0
    @State private var entry: SetEntry?
    @State private var sessionDuringEntry: WorkoutSession?
    private let store: ActiveWorkoutStore

    init(
        session: WorkoutSession,
        workoutTemplate: WorkoutTemplate? = nil,
        store: ActiveWorkoutStore = .live
    ) {
        self.store = store
        _viewModel = StateObject(wrappedValue: ActiveWorkoutViewModel(
            session: session, workoutTemplate: workoutTemplate, store: store
        ))
    }

    var body: some View {
        WorkoutSheet(session: sessionDuringEntry ?? viewModel.session, store: store, onEntry: { selection in
            // Keep the tapped row in place until the sheet has finished dismissing.
            sessionDuringEntry = viewModel.session
            entry = selection
        }) {
            SessionProgress(session: viewModel.session, pending: viewModel.pendingSyncCount > 0, error: viewModel.errorMessage)
        } actions: { exercise in
            if exercise.hasRemainingSets {
                HStack(spacing: 0) {
                    if viewModel.canModify(exercise) {
                        Button {
                            viewModel.selectExercise(exercise)
                            isShowingExerciseSwap = true
                        } label: {
                            Label("Swap", systemImage: "arrow.left.arrow.right")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize()
                                .frame(minHeight: 44)
                        }
                        .accessibilityLabel("Swap \(exercise.selectedExercise.name)")
                    }
                    Menu {
                        exerciseActions(exercise)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Options for \(exercise.selectedExercise.name)")
                }
            } else {
                ExerciseCompletion(exercise: exercise)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if viewModel.isSessionComplete {
                SessionFinishButton(title: "Finish workout") {
                    Task { _ = await viewModel.finishWorkout() }
                }
            } else if let until = viewModel.restEndsAt {
                RestBar(until: until, end: viewModel.dismissRest)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Close workout")
            }
            ToolbarItem(placement: .principal) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 1) {
                        Text(viewModel.session.workoutTemplateName)
                            .font(.headline)
                            .lineLimit(1)
                        Text(elapsedLabel(at: context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(FitnessPalette.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ToolbarItem(placement: .primaryAction) { workoutMenu }
        }
        .fitnessChrome()
        .task(id: scenePhase) {
            if scenePhase == .active { await viewModel.retryPendingSync() }
        }
        .onChange(of: viewModel.session.status) { _, status in
            if status != .active { dismiss() }
        }
        .onAppear { widgetRouter.visibleWorkout = viewModel.session.id }
        .onDisappear {
            if widgetRouter.visibleWorkout == viewModel.session.id { widgetRouter.visibleWorkout = nil }
        }
        .onChange(of: widgetRouter.repsRequestedFor, initial: true) { _, request in
            guard request == viewModel.session.id else { return }
            widgetRouter.repsRequestedFor = nil
            // Never replace an open edit or present a second workout over this one.
            guard entry == nil, !isShowingExerciseSwap, !isShowingNewExercise,
                  !isConfirmingSkip, !isConfirmingCancel,
                  let next = SetEntry.next(in: viewModel.session, history: store.recentWorkouts()) else { return }
            sessionDuringEntry = viewModel.session
            entry = next
        }
        .sensoryFeedback(.impact(weight: .light), trigger: completionCount)
        .sheet(item: $entry, onDismiss: {
            if let before = sessionDuringEntry, viewModel.session.completedExercise(since: before) {
                completionCount += 1
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.32)) { sessionDuringEntry = nil }
            } else {
                sessionDuringEntry = nil
            }
        }) { selection in
            RepEntryView(entry: selection, error: { viewModel.errorMessage }) { reps, load in
                let saved: Bool
                if let reps {
                    saved = viewModel.record(set: selection.set, exerciseID: selection.exercise.id, reps: reps, load: load)
                } else {
                    saved = viewModel.clearSet(selection.set, exerciseID: selection.exercise.id)
                }
                if saved { Task { await viewModel.retryPendingSync() } }
                return saved
            }
        }
        .sheet(isPresented: $isShowingExerciseSwap) {
            WorkoutExerciseSubstitutionView(viewModel: viewModel)
        }
        .sheet(isPresented: $isShowingNewExercise) {
            NewWorkoutSubstituteView(startingLoadValue: nil, progressionIncrement: nil) { id, form, start, increment in
                await viewModel.addAndSelectSubstitute(
                    exerciseID: id, form: form, startingLoadValue: start, progressionIncrement: increment
                )
            }
        }
        .confirmationDialog(
            viewModel.selectedExercise?.selectedExercise.name ?? "Skip sets?",
            isPresented: $isConfirmingSkip,
            titleVisibility: .visible
        ) {
            Button(skipTitle(for: viewModel.selectedExercise), role: .destructive) {
                Task { _ = await viewModel.skipSelectedExercise() }
            }
        } message: {
            Text("Sets you already logged will be kept.")
        }
        .finishEarlyConfirmation($finishingEarly) {
            Task { _ = await viewModel.finishWorkout() }
        }
        .confirmationDialog("Cancel this workout?", isPresented: $isConfirmingCancel, titleVisibility: .visible) {
            Button("Cancel Workout", role: .destructive) {
                Task { _ = await viewModel.cancelWorkout() }
            }
        } message: {
            Text("Logged sets are preserved, but this workout will not affect progression.")
        }
    }

    @ViewBuilder
    private func exerciseActions(_ exercise: WorkoutSessionExercise) -> some View {
        Button {
            viewModel.selectExercise(exercise)
            isConfirmingSkip = true
        } label: { Label(skipTitle(for: exercise), systemImage: "forward.end") }
        if viewModel.canModify(exercise) {
            Button {
                viewModel.selectExercise(exercise)
                isShowingNewExercise = true
            } label: { Label("Add Exercise", systemImage: "plus.circle") }
        } else if exercise.workoutSessionSets.contains(where: { $0.completionState.isPerformed }) {
            Label("Swap unavailable after the first set", systemImage: "lock")
        }
    }

    private var workoutMenu: some View {
        Menu {
            if let selected = viewModel.session.trainingOrder.first, selected.hasRemainingSets {
                Section(selected.selectedExercise.name) { exerciseActions(selected) }
            }
            if !viewModel.isSessionComplete {
                Button("Finish early", systemImage: "checkmark.circle") { finishingEarly = true }
            }
            Button(role: .destructive) {
                isConfirmingCancel = true
            } label: { Label("Cancel Workout", systemImage: "xmark.circle") }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("Workout Actions")
    }

    private func elapsedLabel(at now: Date) -> String {
        guard let start = viewModel.session.startedAt.fitnessTimestamp else { return "0:00" }
        let elapsed = max(Int(now.timeIntervalSince(start)), 0)
        return String(format: "%d:%02d:%02d", elapsed / 3600, (elapsed / 60) % 60, elapsed % 60)
    }
}

private struct RestBar: View {
    let until: Date
    let end: () -> Void

    var body: some View {
        HStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(ceil(until.timeIntervalSince(context.date))))
                Label("Rest  " + String(format: "%d:%02d", remaining / 60, remaining % 60), systemImage: "timer")
                    .font(.headline.monospacedDigit())
            }
            Spacer()
            Button("End rest", action: end).frame(minHeight: 44)
        }
        .padding(.horizontal, 20).padding(.vertical, 6)
        .background(.regularMaterial)
        .task(id: until) {
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            if !Task.isCancelled { end() }
        }
    }
}

struct WorkoutPreview: View {
    let template: WorkoutTemplate
    let canStart: Bool
    var allowsEditing = true
    let start: () -> Void
    let edit: () -> Void
    @State private var preview: WorkoutSession?

    var body: some View {
        ZStack {
            if let preview {
                WorkoutSheet(session: preview, store: .live, onEntry: nil) {
                    Text(template.summary)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(FitnessPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } actions: { _ in EmptyView() }
                .safeAreaInset(edge: .bottom) {
                    if canStart {
                        Button(action: start) {
                            Text("Start workout").font(.headline).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(FitnessFilledButtonStyle())
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(FitnessPalette.canvas)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(template.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if allowsEditing { Button("Edit", action: edit) }
        }
        .task(id: template) {
            preview = try? WorkoutSessionDraft(template: template).session
        }
    }
}

extension WorkoutSession {
    func completedExercise(since previous: WorkoutSession) -> Bool {
        guard id == previous.id else { return false }
        let pending = Set(previous.exercises.filter(\.hasRemainingSets).map(\.id))
        return exercises.contains { row in
            pending.contains(row.id) && !row.workoutSessionSets.isEmpty &&
                row.workoutSessionSets.allSatisfy { $0.completionState.isPerformed }
        }
    }
}

extension View {
    func finishEarlyConfirmation(_ presented: Binding<Bool>, action: @escaping () -> Void) -> some View {
        confirmationDialog("Finish early?", isPresented: presented, titleVisibility: .visible) {
            Button("Finish early", action: action)
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Your logged sets will be kept. Everything remaining will be marked skipped.")
        }
    }
}

struct SessionFinishButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(FitnessFilledButtonStyle())
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(FitnessPalette.canvas)
    }
}

struct ExerciseCompletion: View {
    let exercise: WorkoutSessionExercise
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if exercise.workoutSessionSets.allSatisfy({ $0.completionState.isPerformed }) {
                CompletionMark()
                    .transition(reduceMotion ? .identity : .scale(scale: 0.8).combined(with: .opacity))
            } else {
                Text(exercise.workoutSessionSets.contains { $0.completionState.isPerformed } ? "Partial" : "Skipped")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(FitnessPalette.accent)
    }
}

struct SessionProgress: View {
    let session: WorkoutSession
    let pending: Bool
    let error: String?

    var body: some View {
        let sets = session.exercises.flatMap(\.workoutSessionSets)
        let logged = sets.filter { $0.completionState.isPerformed }.count
        let skipped = sets.filter { $0.completionState == .notPerformed }.count
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("\(logged) of \(sets.count) sets")
                    .fontWeight(.semibold)
                if skipped > 0 { Text("· \(skipped) skipped") }
                Spacer()
                if pending {
                    Label("Saved on iPhone", systemImage: "icloud.slash")
                        .font(.caption.weight(.medium))
                        .accessibilityHint("Changes are waiting to sync")
                }
            }
            .font(.subheadline)
            ProgressView(value: Double(logged + skipped), total: Double(max(1, sets.count)))
                .tint(FitnessPalette.accent)
            if let message = error {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(FitnessPalette.danger)
            }
        }
        .padding(.horizontal, 4)
    }

}

struct WorkoutSheet<Header: View, Actions: View>: View {
    let session: WorkoutSession
    let store: ActiveWorkoutStore
    var routineItems: [RoutineSessionItem] = []
    var routineHistory: [RoutineSession]? = nil
    var toggle: ((UUID) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onEntry: ((SetEntry) -> Void)?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let actions: (WorkoutSessionExercise) -> Actions
    @State private var history = RecentWorkouts()
    @State private var timedHistory = RecentWorkouts()

    private func reloadHistory() {
        let routines = routineHistory ?? (try? RoutineJournalStore.live.load().recent) ?? []
        history = store.recentWorkouts().including(routines, timed: false)
        timedHistory = RecentWorkouts().including(routines, timed: true)
    }

    var body: some View {
        let exercises = onEntry == nil ? session.exercises.sorted { $0.position < $1.position } : session.trainingOrder
        let remaining = exercises.filter(\.hasRemainingSets)
        let reps = history
        let seconds = timedHistory
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 16) {
                    header().id("progress")
                    ForEach(exercises) { exercise in
                        let item = routineItems.first { $0.id == exercise.id }
                        ExerciseTable(
                            item: item, toggle: toggle,
                            exercise: exercise,
                            reviewing: session.status == .completed,
                            isCurrent: exercise.id == remaining.first?.id,
                            previous: (item?.targetMode == .duration ? seconds : reps)
                                .performances(for: exercise, before: session),
                            onEntry: onEntry,
                            actions: actions(exercise)
                        )
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .animation(reduceMotion ? nil : .default, value: exercises.map(\.id))
            }
            .onChange(of: remaining.map(\.id)) { old, new in
                guard onEntry != nil, !new.isEmpty else { return }
                withAnimation(reduceMotion ? nil : .default) {
                    if let reopened = new.first(where: { !old.contains($0) }), reopened != new.first {
                        scroll.scrollTo(reopened, anchor: .top)
                    } else {
                        scroll.scrollTo("progress", anchor: .top)
                    }
                }
            }
        }
        .background(FitnessPalette.canvas)
        .task {
            reloadHistory()
            await store.refreshRecentWorkouts()
            reloadHistory()
        }
    }
}

private struct ExerciseTable<Actions: View>: View {
    let item: RoutineSessionItem?
    let toggle: ((UUID) -> Void)?
    private var timed: Bool { item?.targetMode == .duration }
    private var measure: String { timed ? "Sec" : "Reps" }
    let exercise: WorkoutSessionExercise
    let reviewing: Bool
    let isCurrent: Bool
    let previous: [RecentWorkouts.Performance]
    let onEntry: ((SetEntry) -> Void)?
    let actions: Actions
    @State private var expanded = false

    private var sets: [WorkoutSessionSet] { exercise.workoutSessionSets.sorted { $0.position < $1.position } }
    private var type: LoadType { exercise.selectedExercise.loadType }
    private var hasWeight: Bool { type.hasLoad }
    private var resting: String {
        let seconds = exercise.restSeconds
        if seconds == 0 { return "No rest" }
        if seconds % 60 == 0 { return "\(seconds / 60) min rest" }
        if seconds < 60 { return "\(seconds) sec rest" }
        return String(format: "%d:%02d rest", seconds / 60, seconds % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(exercise.selectedExercise.name)
                        .font(.headline)
                        .foregroundStyle(FitnessPalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    if reviewing && exercise.label != exercise.selectedExercise.name {
                        Text("Planned as \(exercise.label)").font(.caption).foregroundStyle(FitnessPalette.muted)
                    }
                    if let detail = item == nil ? resting : item?.notes {
                        Text(detail).font(.subheadline).foregroundStyle(FitnessPalette.muted)
                    }
                }
                Spacer(minLength: 0)
                actions
            }
            .padding(.bottom, 12)
            if let item, !item.usesSets {
                if let toggle {
                    Button(item.isCompleted ? "Clear" : "Mark complete") { toggle(item.id) }
                        .frame(minHeight: 44)
                } else {
                    Text(item.targetSummary).foregroundStyle(FitnessPalette.muted)
                }
            } else {
                Grid(horizontalSpacing: 5, verticalSpacing: 0) {
                    GridRow {
                        column("Set")
                        column("Target")
                        column("Last time")
                        if onEntry != nil || reviewing { column(measure) }
                        if hasWeight { column(type.shortLabel) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FitnessPalette.muted)
                    .padding(.bottom, 6)
                    ForEach(sets) { set in
                        Divider().gridCellUnsizedAxes(.horizontal)
                        setRow(set)
                    }
                }
                .monospacedDigit()
            }
            if let last = previous.first, item?.usesSets != false {
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("Last trained " + day(last.date))
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.footnote.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Show recent sessions")
                if expanded {
                    ForEach(Array(previous.enumerated()), id: \.offset) { _, performance in
                        HStack(alignment: .top) {
                            Text(day(performance.date)).fontWeight(.medium)
                            Spacer()
                            Text(performance.exercise.workoutSessionSets.sorted { $0.position < $1.position }
                                .filter { $0.completionState.isPerformed }
                                .map { resultText($0) }.joined(separator: "  ·  "))
                                .multilineTextAlignment(.trailing)
                        }
                        .font(.footnote.monospacedDigit())
                        .padding(.bottom, 9)
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 15)
        .padding(.bottom, 6)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 17))
    }

    private func column(_ label: String) -> some View {
        Text(label).frame(maxWidth: .infinity)
    }

    private func day(_ value: String) -> String {
        value.fitnessTimestamp?.formatted(.dateTime.month(.abbreviated).day()) ?? String(value.prefix(10))
    }

    private func resultText(_ result: WorkoutSessionSet?) -> String {
        guard let result, let reps = result.actualReps else { return "—" }
        guard hasWeight, let weight = result.actualLoadValue else { return "\(reps)" }
        return "\(reps) × \(formatLoad(weight))"
    }

    private func setRow(_ set: WorkoutSessionSet) -> some View {
        let index = exercise.setNumber(for: set)
        let warm = set.setType == .warmup
        let last = previous.first?.result(for: set, in: exercise)
        let selection = SetEntry(exercise: exercise, set: set, last: last)
        let label = selection.label
        let load = reviewing ? set.actualLoadValue : selection.weight
        let skipped = set.completionState == .notPerformed
        let complete = set.completionState.isPerformed
        let next = isCurrent && sets.first { $0.completionState == .pending }?.id == set.id
        let range = set.targetRepMin == set.targetRepMax ? "\(set.targetRepMin)" : "\(set.targetRepMin)–\(set.targetRepMax)"
        let target = "\(exercise.selectedExercise.name), \(label)"
        let weight = load.map(formatLoad) ?? "—"
        let previousText = resultText(last)
        return GridRow {
            Text(warm ? "W\(index)" : "\(index)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(warm ? FitnessPalette.muted : FitnessPalette.ink)
                .accessibilityLabel(label)
            Text(set.targetRepMin == 0 ? "—" : timed ? range + "s" : range)
                .accessibilityLabel("Target \(range) \(measure)")
            Text(previousText)
                .foregroundStyle(FitnessPalette.muted)
                .lineLimit(1).minimumScaleFactor(0.76)
                .accessibilityLabel("Last time \(previousText)")
            if let onEntry {
                if skipped {
                    Text("Skipped").font(.caption2).foregroundStyle(FitnessPalette.muted)
                } else {
                    Button {
                        onEntry(selection)
                    } label: {
                        Text(set.actualReps.map(String.init) ?? "—")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(next ? FitnessPalette.accent : complete ? FitnessPalette.accentSoft : FitnessPalette.surfaceMuted,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .foregroundStyle(next ? FitnessPalette.accentInk : FitnessPalette.ink)
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(measure) for \(target)")
                    .accessibilityValue(set.actualReps.map(String.init) ?? "Empty")
                }
            } else if reviewing {
                if skipped {
                    Text("Skipped").font(.caption2).foregroundStyle(FitnessPalette.muted)
                } else {
                    HStack(spacing: 2) {
                        Text(set.actualReps.map(String.init) ?? "—").fontWeight(.semibold)
                        if set.completionState == .attemptedButTargetNotMet {
                            Image(systemName: "exclamationmark.circle").font(.caption)
                                .foregroundStyle(.orange).accessibilityLabel("Target not met")
                        }
                    }
                }
            }
            if hasWeight {
                if let onEntry, !skipped {
                    Button {
                        onEntry(SetEntry(exercise: exercise, set: set, last: last, editLoad: true))
                    } label: {
                        Text(weight).frame(minWidth: 44, minHeight: 46).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Weight for \(target)")
                    .accessibilityValue("\(weight) \(type.label)")
                } else {
                    Text(skipped ? "—" : weight)
                }
            }
        }
        .font(.subheadline)
        .padding(.vertical, onEntry == nil ? 10 : 0)
    }
}

struct SetEntry: Identifiable {
    let exercise: WorkoutSessionExercise
    let set: WorkoutSessionSet
    let label: String
    let weight: Double?
    let editLoad: Bool
    var id: UUID { self.set.id }

    init(exercise: WorkoutSessionExercise, set: WorkoutSessionSet, last: WorkoutSessionSet?, editLoad: Bool = false) {
        self.exercise = exercise
        self.set = set
        self.editLoad = editLoad
        let index = exercise.setNumber(for: set)
        label = set.setType == .warmup ? "Warm-up \(index)" : "Set \(index)"
        weight = set.completionState.isPerformed ? set.actualLoadValue : set.plannedLoadValue ?? last?.actualLoadValue
    }

    static func next(in session: WorkoutSession, history: @autoclosure () -> RecentWorkouts) -> SetEntry? {
        guard session.status == .active,
              let exercise = session.trainingOrder.first(where: \.hasRemainingSets),
              let set = exercise.workoutSessionSets.filter({ $0.completionState == .pending })
                .min(by: { $0.position < $1.position }) else { return nil }
        let last = set.plannedLoadValue == nil && exercise.selectedExercise.loadType.hasLoad
            ? history().performances(for: exercise, before: session).first?.result(for: set, in: exercise)
            : nil
        return SetEntry(exercise: exercise, set: set, last: last)
    }

    var widgetTarget: HomeWidgetSnapshot.NextSet {
        let type = exercise.selectedExercise.loadType
        return .init(
            exercise: exercise.selectedExercise.name,
            label: label,
            reps: prescribedRepsText(min: set.targetRepMin, max: set.targetRepMax),
            load: type.hasLoad ? weight.map { "\(formatLoad($0)) \(type.shortLabel)" } : nil
        )
    }
}

struct RepEntryView: View {
    let entry: SetEntry
    var timed = false
    let error: () -> String?
    let save: (Int?, Double?) -> Bool
    private var measure: String { timed ? "seconds" : "reps" }
    @Environment(\.dismiss) private var dismiss
    @State private var weight = ""
    @State private var reps = ""
    @State private var custom = false
    @State private var message: String?
    @State private var saved = false
    @FocusState private var field: Input?
    private enum Input { case load, reps }

    private var type: LoadType { entry.exercise.selectedExercise.loadType }
    private var targetLabel: String {
        timed ? "\(entry.set.targetRepMin) sec" : prescribedRepsText(min: entry.set.targetRepMin, max: entry.set.targetRepMax)
    }
    private var choices: [Int] {
        let lower = entry.set.targetRepMin
        let upper = entry.set.targetRepMax
        let start = max(1, upper - lower >= 5 ? upper - 5 : upper - 4)
        return Array(start..<(start + 6))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.exercise.selectedExercise.name).font(.headline)
                        Text(entry.set.targetRepMin == 0 ? entry.label : "\(entry.label) · \(targetLabel)")
                            .font(.subheadline).foregroundStyle(FitnessPalette.muted)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("Close entry")
                }
                if let message {
                    Text(message).foregroundStyle(FitnessPalette.danger).font(.footnote)
                }
                if type.hasLoad {
                    HStack {
                        Text("Weight").font(.subheadline.weight(.medium))
                        Spacer()
                        TextField(
                            "Set weight", text: $weight,
                            prompt: Text(entry.weight.map(formatLoad) ?? "—").foregroundColor(FitnessPalette.ink)
                        )
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .focused($field, equals: .load)
                            .accessibilityLabel("Set weight")
                            .padding(.horizontal, 12)
                            .frame(width: 110, height: 44)
                            .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                        Text(type.shortLabel).foregroundStyle(FitnessPalette.muted)
                    }
                }
                if custom {
                    HStack {
                        TextField(measure.capitalized, text: $reps).keyboardType(.numberPad)
                            .focused($field, equals: .reps)
                            .accessibilityLabel(measure.capitalized)
                            .onAppear { field = .reps }
                            .padding(.horizontal, 14).frame(height: 48)
                            .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                        Button("Log \(measure)") {
                            if let count = Int(reps) { commit(count) }
                        }
                        .disabled(Int(reps).map { $0 < 0 || $0 > Int32.max } ?? true)
                            .buttonStyle(FitnessFilledButtonStyle())
                    }
                } else {
                    HStack {
                        Text(entry.set.completionState.isPerformed ? "Change \(measure)" : "Tap \(measure) to log")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button {
                            custom = true
                        } label: {
                            Text("Other").frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .padding(.vertical, -10)
                    }
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { value in
                            let inRange = (entry.set.targetRepMin...entry.set.targetRepMax).contains(value)
                            Button { commit(value) } label: {
                                Text("\(value)").font(.title3.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 54)
                                    .background(inRange ? FitnessPalette.accent : FitnessPalette.surfaceMuted,
                                                in: RoundedRectangle(cornerRadius: 11))
                                    .foregroundStyle(inRange ? FitnessPalette.accentInk : FitnessPalette.ink)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("\(value) \(measure)")
                        }
                    }
                }
                if entry.set.setType == .working && !custom {
                    Button("Failed attempt · 0 \(measure)") { commit(0) }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                if entry.set.completionState.isPerformed {
                    Button(role: .destructive) {
                        submit(save(nil, nil))
                    } label: {
                        Label("Clear set", systemImage: "eraser")
                            .font(.body.weight(.medium))
                            .foregroundStyle(FitnessPalette.danger)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Remove the recorded \(measure) and weight and return this set to the workout.")
                }
            }
            .padding(20)
        }
        .background(FitnessPalette.canvas)
        .presentationDetents([.height((entry.set.completionState.isPerformed ? 355 : 310) + (entry.set.setType == .working ? 54 : 0)), .medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            if entry.editLoad { field = .load }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { field = nil }
            }
        }
    }

    private func commit(_ reps: Int) {
        // The existing load is the default. Typing replaces it without deleting digits first.
        var load = type.hasLoad ? entry.weight : nil
        if type.hasLoad && !weight.isEmpty {
            let input = weight.replacingOccurrences(of: ",", with: ".")
            guard let value = Double(input), value.isFinite, input.allSatisfy({ $0.isNumber || $0 == "." }),
                  input.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first?.count ?? 0 <= 2 else {
                message = "Use a weight with up to two decimal places."
                return
            }
            load = value
        }
        submit(save(reps, load))
    }

    private func submit(_ save: @autoclosure () -> Bool) {
        guard !saved else { return }
        guard save() else {
            message = error() ?? "Could not save set."
            return
        }
        saved = true
        dismiss()
    }
}

private func prescribedRepsText(min: Int, max: Int) -> String {
    if min == max {
        return "\(min) reps"
    }
    return "\(min)–\(max) reps"
}

private func formatLoad(_ value: Double) -> String {
    value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
}

extension LoadType {
    var shortLabel: String {
        switch self {
        case .lb:
            "lb"
        case .kg:
            "kg"
        case .machineStack:
            "stack"
        case .plateCount:
            "plates"
        case .bodyweight:
            "bodyweight"
        case .bodyweightPlusAdded:
            "added"
        case .assisted:
            "assisted"
        case .none:
            ""
        }
    }

    var hasLoad: Bool {
        switch self {
        case .none, .bodyweight:
            false
        default:
            true
        }
    }
}

private extension String {
    var fitnessTimestamp: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: self) {
            return date
        }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: self)
    }
}

func skipTitle(for exercise: WorkoutSessionExercise?) -> String {
    guard let sets = exercise?.workoutSessionSets,
          sets.contains(where: { $0.completionState.isPerformed }) else { return "Skip exercise" }
    return sets.filter { $0.completionState == .pending }.count == 1 ? "Skip remaining set" : "Skip remaining sets"
}
