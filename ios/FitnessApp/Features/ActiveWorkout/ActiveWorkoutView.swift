import SwiftUI

struct ActiveWorkoutView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: ActiveWorkoutViewModel
    @State private var isConfirmingCancel = false
    @State private var isConfirmingSkip = false
    @State private var isShowingExerciseSwap = false
    @State private var isShowingNewExercise = false
    @State private var isSavingSet = false

    init(
        session: WorkoutSession,
        workoutTemplate: WorkoutTemplate? = nil,
        store: ActiveWorkoutStore = .live
    ) {
        _viewModel = StateObject(
            wrappedValue: ActiveWorkoutViewModel(
                session: session,
                workoutTemplate: workoutTemplate,
                store: store
            )
        )
    }

    var body: some View {
        ScrollView {
            if let activeExercise {
                VStack(alignment: .leading, spacing: 20) {
                    statusBanners
                    exerciseSwitcher
                    exerciseHeading(activeExercise)
                    sessionControls

                    if viewModel.currentSet != nil {
                        LoadRepEditor(viewModel: viewModel, exercise: activeExercise)
                    } else {
                        Text("All planned sets for this exercise have been logged.")
                            .font(.subheadline)
                            .foregroundStyle(FitnessPalette.muted)
                    }

                    if viewModel.restEndsAt != nil {
                        RestTimerBanner(viewModel: viewModel, restSeconds: activeExercise.restSeconds)
                    }

                    SetResultList(viewModel: viewModel, exercise: activeExercise)

                    if viewModel.currentSet != nil {
                        Button {
                            saveCurrentSet()
                        } label: {
                            Label("Complete Set", systemImage: "checkmark")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(FitnessFilledButtonStyle())
                        .disabled(isSavingSet)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("This workout has no exercises.")
                    .font(.subheadline)
                    .foregroundStyle(FitnessPalette.muted)
                    .padding(20)
            }
        }
        .background(FitnessPalette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("Close workout")
            }

            ToolbarItem(placement: .principal) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 1) {
                        Text(viewModel.session.workoutTemplateName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(elapsedLabel(at: context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(FitnessPalette.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task {
                        _ = await viewModel.finishWorkout()
                    }
                } label: {
                    Text("Finish")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FitnessPalette.accentInk)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 76, minHeight: 32)
                        .background(
                            FitnessPalette.accent,
                            in: RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                        )
                        .opacity(viewModel.session.status == .active ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.session.status != .active)
            }
            .fitnessBareBackground()

            ToolbarItem(placement: .primaryAction) {
                workoutMenu
            }
        }
        .fitnessChrome()
        .task {
            await viewModel.retryPendingSync()
        }
        .sheet(isPresented: $isShowingExerciseSwap) {
            WorkoutExerciseSubstitutionView(viewModel: viewModel)
        }
        .sheet(isPresented: $isShowingNewExercise) {
            NewWorkoutSubstituteView(
                startingLoadValue: nil,
                progressionIncrement: nil
            ) { exerciseID, form, startingLoadValue, progressionIncrement in
                await viewModel.addAndSelectSubstitute(
                    exerciseID: exerciseID,
                    form: form,
                    startingLoadValue: startingLoadValue,
                    progressionIncrement: progressionIncrement
                )
            }
        }
        .confirmationDialog(
            skipConfirmationTitle,
            isPresented: $isConfirmingSkip,
            titleVisibility: .visible
        ) {
            Button("Skip Exercise", role: .destructive) {
                Task {
                    _ = await viewModel.skipSelectedExercise()
                }
            }
        } message: {
            Text("Completed sets are preserved. Remaining sets will be marked not performed.")
        }
        .confirmationDialog(
            "Cancel this workout?",
            isPresented: $isConfirmingCancel,
            titleVisibility: .visible
        ) {
            Button("Cancel Workout", role: .destructive) {
                Task {
                    let didCancel = await viewModel.cancelWorkout()
                    if didCancel && viewModel.pendingSyncCount == 0 {
                        dismiss()
                    }
                }
            }
        } message: {
            Text("Logged sets are preserved, but this workout will not affect progression.")
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if viewModel.pendingSyncCount > 0 {
            Label(
                "\(viewModel.pendingSyncCount) \(viewModel.pendingSyncCount == 1 ? "sync" : "syncs") pending",
                systemImage: "arrow.triangle.2.circlepath"
            )
            .font(.subheadline)
            .foregroundStyle(FitnessPalette.muted)
        }

        if viewModel.syncIssueCount > 0 {
            Label(
                "\(viewModel.syncIssueCount) set \(viewModel.syncIssueCount == 1 ? "sync issue" : "sync issues")",
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline)
            .foregroundStyle(FitnessPalette.danger)
        }

        if let errorMessage = viewModel.errorMessage {
            Text(errorMessage)
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.danger)
        }
    }

    private var exerciseSwitcher: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Exercises")
                .font(.caption)
                .foregroundStyle(FitnessPalette.muted)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(orderedExercises) { exercise in
                        let isSelected = exercise.id == viewModel.selectedExercise?.id
                        Button {
                            viewModel.selectExercise(exercise)
                        } label: {
                            Text(exercise.selectedExercise.name)
                                .font(.subheadline)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .lineLimit(1)
                                .overlay(alignment: .bottom) {
                                    if isSelected {
                                        Rectangle()
                                            .fill(FitnessPalette.accent)
                                            .frame(height: 1)
                                            .offset(y: 4)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isSelected ? FitnessPalette.ink : FitnessPalette.muted)
                        .frame(minHeight: FitnessControls.touch)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func exerciseHeading(_ exercise: WorkoutSessionExercise) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Exercise \(exercisePosition(for: exercise)) of \(orderedExercises.count)")
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)

            Text(exercise.selectedExercise.name)
                .font(.title.weight(.semibold))
                .foregroundStyle(FitnessPalette.ink)
                .fixedSize(horizontal: false, vertical: true)

            Text(exerciseSubtitle(exercise))
                .font(.subheadline)
                .foregroundStyle(FitnessPalette.muted)
        }
    }

    private var sessionControls: some View {
        HStack(spacing: 8) {
            Button {
                isShowingExerciseSwap = true
            } label: {
                Label("Substitute", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.medium))
            }
            .disabled(!viewModel.canModifySelectedExercise || viewModel.substitutionOptions.isEmpty)

            Button {
                isConfirmingSkip = true
            } label: {
                Label("Skip exercise", systemImage: "forward.end")
                    .font(.subheadline.weight(.medium))
            }
            .disabled(viewModel.currentSet == nil)
        }
        .buttonStyle(FitnessOutlineButtonStyle(quiet: true))
    }

    private var workoutMenu: some View {
        Menu {
            Button {
                isConfirmingSkip = true
            } label: {
                Label("Skip Exercise", systemImage: "forward.end")
            }
            .disabled(viewModel.session.status != .active || viewModel.currentSet == nil)

            Button {
                isShowingExerciseSwap = true
            } label: {
                Label("Swap Exercise", systemImage: "arrow.left.arrow.right")
            }
            .disabled(!viewModel.canModifySelectedExercise || viewModel.substitutionOptions.isEmpty)

            Button {
                isShowingNewExercise = true
            } label: {
                Label("Add Exercise", systemImage: "plus.circle")
            }
            .disabled(!viewModel.canModifySelectedExercise)

            Button(role: .destructive) {
                isConfirmingCancel = true
            } label: {
                Label("Cancel Workout", systemImage: "xmark.circle")
            }
            .disabled(viewModel.session.status != .active)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Workout Actions")
    }

    private var orderedExercises: [WorkoutSessionExercise] {
        viewModel.session.exercises.sorted { $0.position < $1.position }
    }

    private var activeExercise: WorkoutSessionExercise? {
        viewModel.selectedExercise ?? orderedExercises.first
    }

    private func exercisePosition(for exercise: WorkoutSessionExercise) -> Int {
        (orderedExercises.firstIndex { $0.id == exercise.id } ?? 0) + 1
    }

    private func exerciseSubtitle(_ exercise: WorkoutSessionExercise) -> String {
        var parts: [String] = []
        if exercise.label != exercise.selectedExercise.name {
            parts.append(exercise.label)
        }
        if exercise.selectedExercise.loadType != .none {
            parts.append(exercise.selectedExercise.loadType.label)
        }
        let completed = viewModel.completedSetCount(for: exercise)
        parts.append("\(completed) of \(exercise.workoutSessionSets.count) sets logged")
        return parts.joined(separator: " · ")
    }

    private var skipConfirmationTitle: String {
        let name = activeExercise?.selectedExercise.name ?? "this exercise"
        return "Skip \(name)?"
    }

    private func saveCurrentSet() {
        guard !isSavingSet else {
            return
        }

        isSavingSet = true
        Task {
            _ = await viewModel.saveCurrentSet()
            isSavingSet = false
        }
    }

    private func elapsedLabel(at now: Date) -> String {
        guard let startedAt = viewModel.session.startedAt.fitnessTimestamp else {
            return "0:00:00"
        }

        let elapsed = max(Int(now.timeIntervalSince(startedAt).rounded()), 0)
        return String(format: "%d:%02d:%02d", elapsed / 3600, (elapsed % 3600) / 60, elapsed % 60)
    }
}

private struct LoadRepEditor: View {
    private static let stepperGap: CGFloat = 12
    private static let columnGap: CGFloat = 8

    @ObservedObject var viewModel: ActiveWorkoutViewModel
    let exercise: WorkoutSessionExercise
    @ScaledMetric(relativeTo: .caption) private var textColumnMinWidth: CGFloat = 72

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                loadCard
                repsCard
            }

            VStack(alignment: .leading, spacing: 10) {
                loadCard
                repsCard
            }
        }
    }

    private var loadCard: some View {
        Group {
            if exercise.selectedExercise.loadType.usesSteppedLoad {
                metricCard(
                    title: "Load",
                    caption: loadCaption,
                    controlsOnLeading: true,
                    value: $viewModel.loadDraft,
                    keyboard: .decimalPad,
                    decrementLabel: "Decrease load",
                    incrementLabel: "Increase load",
                    decrement: { viewModel.adjustLoad(by: -1) },
                    increment: { viewModel.adjustLoad(by: 1) }
                )
            } else {
                valueCard(title: "Load") {
                    Text(exercise.selectedExercise.loadType.label)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(FitnessPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: FitnessControls.touch, alignment: .leading)

                    TextField("Load", text: $viewModel.loadDraft)
                        .keyboardType(.decimalPad)
                        .font(.body.monospacedDigit())
                }
            }
        }
    }

    private var repsCard: some View {
        metricCard(
            title: "Reps",
            caption: repsCaption,
            controlsOnLeading: false,
            value: $viewModel.repDraft,
            keyboard: .numberPad,
            decrementLabel: "Decrease reps",
            incrementLabel: "Increase reps",
            decrement: { viewModel.decrementReps() },
            increment: { viewModel.incrementReps() }
        )
    }

    private func metricCard(
        title: String,
        caption: String,
        controlsOnLeading: Bool,
        value: Binding<String>,
        keyboard: UIKeyboardType,
        decrementLabel: String,
        incrementLabel: String,
        decrement: @escaping () -> Void,
        increment: @escaping () -> Void
    ) -> some View {
        let textAlignment: Alignment = controlsOnLeading ? .leading : .trailing
        let columnAlignment: HorizontalAlignment = controlsOnLeading ? .leading : .trailing
        let controlSpan = FitnessControls.touch * 2 + Self.stepperGap

        return HStack(alignment: .center, spacing: Self.columnGap) {
            if controlsOnLeading {
                controlColumn(
                    incrementLabel: incrementLabel,
                    decrementLabel: decrementLabel,
                    increment: increment,
                    decrement: decrement
                )
            }

            VStack(alignment: columnAlignment, spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FitnessPalette.muted)
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .frame(maxWidth: .infinity, alignment: textAlignment)

                TextField(title, text: value)
                    .keyboardType(keyboard)
                    .multilineTextAlignment(controlsOnLeading ? .leading : .trailing)
                    .font(.largeTitle.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(FitnessPalette.ink)
                    .frame(maxWidth: .infinity, minHeight: FitnessControls.touch, alignment: textAlignment)

                Text(caption)
                    .font(.caption)
                    .foregroundStyle(FitnessPalette.muted)
                    .multilineTextAlignment(controlsOnLeading ? .leading : .trailing)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: textAlignment)
            }
            .frame(
                minWidth: textColumnMinWidth,
                maxWidth: .infinity,
                minHeight: controlSpan,
                alignment: textAlignment
            )

            if !controlsOnLeading {
                controlColumn(
                    incrementLabel: incrementLabel,
                    decrementLabel: decrementLabel,
                    increment: increment,
                    decrement: decrement
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(FitnessPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(FitnessPalette.line, lineWidth: 1)
        }
    }

    private func controlColumn(
        incrementLabel: String,
        decrementLabel: String,
        increment: @escaping () -> Void,
        decrement: @escaping () -> Void
    ) -> some View {
        VStack(spacing: Self.stepperGap) {
            StepperButton(systemName: "plus", label: incrementLabel, action: increment)
            StepperButton(systemName: "minus", label: decrementLabel, action: decrement)
        }
    }

    private func valueCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(FitnessPalette.muted)
                .textCase(.uppercase)
                .tracking(0.6)

            content()
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(FitnessPalette.line, lineWidth: 1)
        }
    }

    private var loadCaption: String {
        guard let planned = viewModel.currentSet?.plannedLoadValue else {
            return exercise.selectedExercise.loadType.shortLabel
        }

        return "Planned \(formatLoad(planned)) \(exercise.selectedExercise.loadType.shortLabel)"
    }

    private var repsCaption: String {
        guard let currentSet = viewModel.currentSet else {
            return "Logged reps"
        }

        if currentSet.targetRepMin == currentSet.targetRepMax {
            return "Target \(currentSet.targetRepMin)"
        }

        return "Target \(currentSet.targetRepMin)–\(currentSet.targetRepMax)"
    }
}

private struct RestTimerBanner: View {
    @ObservedObject var viewModel: ActiveWorkoutViewModel
    let restSeconds: Int

    var body: some View {
        if let restEndsAt = viewModel.restEndsAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(restText(restEndsAt: restEndsAt, now: context.date))
                            .font(.title.monospacedDigit().weight(.semibold))
                        Text("Rest · \(plannedRestLabel)")
                            .font(.subheadline)
                    }

                    Spacer(minLength: 8)

                    Button("Skip rest") {
                        viewModel.dismissRest()
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(FitnessPalette.accentInk.opacity(0.16))
                    .foregroundStyle(FitnessPalette.accentInk)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .foregroundStyle(FitnessPalette.accentInk)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FitnessPalette.accent)
                .clipShape(RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var plannedRestLabel: String {
        String(format: "%d:%02d", restSeconds / 60, restSeconds % 60)
    }

    private func restText(restEndsAt: Date, now: Date) -> String {
        let remainingSeconds = max(Int(restEndsAt.timeIntervalSince(now).rounded()), 0)
        return String(format: "%d:%02d", remainingSeconds / 60, remainingSeconds % 60)
    }
}

private struct SetResultList: View {
    @ObservedObject var viewModel: ActiveWorkoutViewModel
    let exercise: WorkoutSessionExercise

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Set")
                    .frame(width: 56, alignment: .leading)
                Text("Load")
                Spacer()
                Text("Reps")
                    .frame(width: 72, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(FitnessPalette.muted)
            .padding(.bottom, 4)

            ForEach(orderedSets) { set in
                Rectangle()
                    .fill(FitnessPalette.line)
                    .frame(height: 1)
                SetResultRow(
                    workoutSet: set,
                    loadType: exercise.selectedExercise.loadType,
                    isCurrent: set.id == viewModel.currentSet?.id,
                    loadDraft: viewModel.loadDraft,
                    repDraft: viewModel.repDraft
                )
            }
        }
    }

    private var orderedSets: [WorkoutSessionSet] {
        exercise.workoutSessionSets.sorted { $0.position < $1.position }
    }
}

private struct SetResultRow: View {
    let workoutSet: WorkoutSessionSet
    let loadType: LoadType
    let isCurrent: Bool
    let loadDraft: String
    let repDraft: String

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusColor)
                    .frame(width: 18)
                Text("\(workoutSet.position)")
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .monospacedDigit()
            }
            .frame(width: 56, alignment: .leading)

            Text(loadText)
                .font(.body.monospacedDigit())
                .foregroundStyle(isUpcoming ? FitnessPalette.muted : FitnessPalette.ink)

            Spacer(minLength: 8)

            Text(repsText)
                .font(.body.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isUpcoming ? FitnessPalette.muted : FitnessPalette.ink)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .background(isCurrent ? FitnessPalette.accentSoft : Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Set \(workoutSet.position), \(loadText), \(repsText)")
    }

    private var isUpcoming: Bool {
        workoutSet.completionState == .pending && !isCurrent
    }

    private var statusIcon: String {
        if workoutSet.completionState == .notPerformed {
            return "minus.circle"
        }
        if workoutSet.completionState.isPerformed {
            return "checkmark.circle.fill"
        }
        return isCurrent ? "circle.inset.filled" : "circle"
    }

    private var statusColor: Color {
        if workoutSet.completionState.isPerformed || isCurrent {
            return FitnessPalette.accent
        }
        return FitnessPalette.muted
    }

    private var loadText: String {
        if isCurrent {
            let trimmed = loadDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return plannedLoadText
            }
            return "\(trimmed) \(loadType.shortLabel)".trimmingCharacters(in: .whitespaces)
        }

        if workoutSet.completionState.isPerformed, let actual = workoutSet.actualLoadValue {
            return "\(formatLoad(actual)) \(loadType.shortLabel)".trimmingCharacters(in: .whitespaces)
        }

        if workoutSet.completionState == .notPerformed {
            return "—"
        }

        return plannedLoadText
    }

    private var plannedLoadText: String {
        if let planned = workoutSet.plannedLoadValue {
            return "\(formatLoad(planned)) \(loadType.shortLabel)".trimmingCharacters(in: .whitespaces)
        }
        if loadType == .bodyweight || loadType == .none {
            return loadType.label
        }
        return "—"
    }

    private var repsText: String {
        if isCurrent, !repDraft.isEmpty {
            return repDraft
        }
        if workoutSet.completionState == .notPerformed {
            return "Skipped"
        }
        if workoutSet.completionState.isPerformed, let reps = workoutSet.actualReps {
            return "\(reps)"
        }
        if workoutSet.targetRepMin == workoutSet.targetRepMax {
            return "\(workoutSet.targetRepMin)"
        }
        return "\(workoutSet.targetRepMin)–\(workoutSet.targetRepMax)"
    }
}

private struct StepperButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(FitnessPalette.surfaceMuted)
                .foregroundStyle(FitnessPalette.ink)
                .clipShape(RoundedRectangle(cornerRadius: FitnessControls.stepperRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private func formatLoad(_ value: Double) -> String {
    let rounded = (value * 100).rounded() / 100
    if rounded.rounded() == rounded {
        return String(Int(rounded))
    }

    var text = String(format: "%.2f", rounded)
    while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) {
        text.removeLast()
    }
    return text
}

private extension LoadType {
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

    var usesSteppedLoad: Bool {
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
