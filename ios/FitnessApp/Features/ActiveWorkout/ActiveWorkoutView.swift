import SwiftUI

struct ActiveWorkoutView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: ActiveWorkoutViewModel
    @State private var isConfirmingCancel = false
    @State private var isConfirmingSkip = false
    @State private var isShowingExerciseSwap = false
    @State private var isShowingNewExercise = false
    @State private var isLoggingSet = false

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

                    if viewModel.restEndsAt != nil {
                        RestPanel(viewModel: viewModel)
                    } else if let currentSet = viewModel.currentSet {
                        SetPrescriptionView(
                            eyebrow: "Set \(currentSet.position) of \(activeExercise.workoutSessionSets.count)",
                            loadText: prescriptionLoad(currentSet, loadType: activeExercise.selectedExercise.loadType).value,
                            loadUnit: prescriptionLoad(currentSet, loadType: activeExercise.selectedExercise.loadType).unit,
                            repsText: prescriptionReps(currentSet)
                        )

                        Button {
                            viewModel.resetLoggingDraft()
                            isLoggingSet = true
                        } label: {
                            Text("Log Set")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(FitnessFilledButtonStyle())
                    } else {
                        Text("All planned sets for this exercise have been logged.")
                            .font(.subheadline)
                            .foregroundStyle(FitnessPalette.muted)
                    }

                    SetResultList(viewModel: viewModel, exercise: activeExercise)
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
        .sheet(isPresented: $isLoggingSet) {
            LogSetSheet(viewModel: viewModel) {
                isLoggingSet = false
            }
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

    private func prescriptionLoad(
        _ set: WorkoutSessionSet,
        loadType: LoadType
    ) -> (value: String, unit: String?) {
        prescribedLoadText(set.plannedLoadValue, loadType: loadType)
    }

    private func prescriptionReps(_ set: WorkoutSessionSet) -> String {
        prescribedRepsText(min: set.targetRepMin, max: set.targetRepMax)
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

    private func elapsedLabel(at now: Date) -> String {
        guard let startedAt = viewModel.session.startedAt.fitnessTimestamp else {
            return "0:00:00"
        }

        let elapsed = max(Int(now.timeIntervalSince(startedAt).rounded()), 0)
        return String(format: "%d:%02d:%02d", elapsed / 3600, (elapsed % 3600) / 60, elapsed % 60)
    }
}

private struct SetPrescriptionView: View {
    let eyebrow: String
    let loadText: String
    let loadUnit: String?
    let repsText: String
    var prominent = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FitnessPalette.muted)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(loadText)
                    .font(prominent ? .largeTitle.weight(.semibold) : .title.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(FitnessPalette.ink)
                if let loadUnit {
                    Text(loadUnit)
                        .font(prominent ? .title3 : .body)
                        .foregroundStyle(FitnessPalette.muted)
                }
            }

            Text(repsText)
                .font(prominent ? .title2 : .title3)
                .foregroundStyle(FitnessPalette.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(eyebrow), \(loadText) \(loadUnit ?? ""), \(repsText)")
    }
}

private struct RestPanel: View {
    @ObservedObject var viewModel: ActiveWorkoutViewModel

    var body: some View {
        if let restEndsAt = viewModel.restEndsAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(Int(restEndsAt.timeIntervalSince(context.date).rounded()), 0)
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Rest")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FitnessPalette.muted)
                        Text(String(format: "%d:%02d", remaining / 60, remaining % 60))
                            .font(.largeTitle.monospacedDigit().weight(.semibold))
                            .foregroundStyle(FitnessPalette.ink)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Rest, \(remaining / 60) minutes and \(remaining % 60) seconds remaining")

                    Button("End rest") {
                        viewModel.dismissRest()
                    }
                    .buttonStyle(FitnessOutlineButtonStyle())

                    if let upcoming = viewModel.upcomingSetPrescription {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Up next")
                                .font(.caption.weight(.semibold))
                                .textCase(.uppercase)
                                .tracking(0.6)
                                .foregroundStyle(FitnessPalette.muted)

                            if upcoming.showsExerciseName {
                                Text(upcoming.exerciseName)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(FitnessPalette.ink)
                            }

                            let load = prescribedLoadText(upcoming.plannedLoadValue, loadType: upcoming.loadType)
                            SetPrescriptionView(
                                eyebrow: "Set \(upcoming.setPosition) of \(upcoming.setCount)",
                                loadText: load.value,
                                loadUnit: load.unit,
                                repsText: prescribedRepsText(min: upcoming.targetRepMin, max: upcoming.targetRepMax),
                                prominent: false
                            )
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(FitnessPalette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(FitnessPalette.line, lineWidth: 1)
                        }
                    }
                }
            }
            .task(id: restEndsAt) {
                let remaining = restEndsAt.timeIntervalSinceNow
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                }
                guard !Task.isCancelled, viewModel.restEndsAt == restEndsAt else {
                    return
                }
                viewModel.dismissRest()
            }
        }
    }
}

private struct LogSetSheet: View {
    @ObservedObject var viewModel: ActiveWorkoutViewModel
    let onSaved: () -> Void
    @State private var isOther = false
    @State private var otherReps = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let exercise = viewModel.selectedExercise, let currentSet = viewModel.currentSet {
                        Text("\(exercise.selectedExercise.name) · Set \(currentSet.position)")
                            .font(.subheadline)
                            .foregroundStyle(FitnessPalette.muted)

                        if exercise.selectedExercise.loadType.usesSteppedLoad {
                            loadEditor(for: currentSet, loadType: exercise.selectedExercise.loadType)
                        } else {
                            Text(exercise.selectedExercise.loadType.label)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(FitnessPalette.ink)
                        }

                        repChoices(for: currentSet)

                        if let errorMessage = viewModel.errorMessage {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(FitnessPalette.danger)
                        }

                        Button {
                            save()
                        } label: {
                            Text("Save Set")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(FitnessFilledButtonStyle())
                        .disabled(isSaving || !hasValidReps)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(FitnessPalette.canvas)
            .navigationTitle("Log Set")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(FitnessPalette.canvas)
    }

    private var hasValidReps: Bool {
        guard let reps = Int(viewModel.repDraft) else {
            return false
        }
        return reps > 0
    }

    private func loadEditor(for set: WorkoutSessionSet, loadType: LoadType) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Load")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(FitnessPalette.muted)

            HStack(spacing: 12) {
                StepperButton(systemName: "minus", label: "Decrease load") {
                    viewModel.adjustLoad(by: -1)
                }

                TextField("Load", text: $viewModel.loadDraft)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.center)
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(FitnessPalette.ink)
                    .frame(minHeight: FitnessControls.touch)

                StepperButton(systemName: "plus", label: "Increase load") {
                    viewModel.adjustLoad(by: 1)
                }
            }

            if let planned = set.plannedLoadValue {
                Text("Prescribed \(formatLoad(planned)) \(loadType.shortLabel)")
                    .font(.caption)
                    .foregroundStyle(FitnessPalette.muted)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func repChoices(for set: WorkoutSessionSet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reps")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(FitnessPalette.muted)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                if set.targetRepMin <= set.targetRepMax {
                    ForEach(set.targetRepMin...set.targetRepMax, id: \.self) { value in
                        repChip(
                            title: "\(value)",
                            selected: !isOther && viewModel.repDraft == "\(value)"
                        ) {
                            isOther = false
                            viewModel.repDraft = "\(value)"
                        }
                        .accessibilityLabel("\(value) repetitions")
                    }
                }

                repChip(title: "Other", selected: isOther) {
                    isOther = true
                    viewModel.repDraft = otherReps
                }
            }

            if isOther {
                TextField("Reps", text: $otherReps)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(FitnessPalette.ink)
                    .frame(minHeight: FitnessControls.touch)
                    .onChange(of: otherReps) { _, newValue in
                        viewModel.repDraft = newValue
                    }
            }
        }
    }

    private func repChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: FitnessControls.touch)
                .foregroundStyle(selected ? FitnessPalette.accentInk : FitnessPalette.ink)
                .background {
                    RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                        .fill(selected ? FitnessPalette.accent : FitnessPalette.surface)
                }
                .overlay {
                    if !selected {
                        RoundedRectangle(cornerRadius: FitnessControls.radius, style: .continuous)
                            .stroke(FitnessPalette.line, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        guard !isSaving else {
            return
        }
        isSaving = true
        Task {
            let didSave = await viewModel.saveCurrentSet()
            isSaving = false
            if didSave {
                onSaved()
            }
        }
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
                    isCurrent: set.id == viewModel.currentSet?.id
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

private func prescribedLoadText(_ planned: Double?, loadType: LoadType) -> (value: String, unit: String?) {
    if let planned {
        let unit = loadType.shortLabel
        return (formatLoad(planned), unit.isEmpty ? nil : unit)
    }
    if loadType == .bodyweight || loadType == .none {
        return (loadType.label, nil)
    }
    return ("—", nil)
}

private func prescribedRepsText(min: Int, max: Int) -> String {
    if min == max {
        return "\(min) reps"
    }
    return "\(min)–\(max) reps"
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
