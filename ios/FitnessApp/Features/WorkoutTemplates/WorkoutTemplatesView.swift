import SwiftUI

struct WorkoutTemplatesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var library = LibrarySync.shared
    @StateObject private var viewModel = WorkoutTemplatesViewModel()
    @EnvironmentObject private var routines: RoutinesViewModel
    @State private var editor: EditorDestination<WorkoutTemplate>?
    @State private var reordering = false
    @State private var reviewing = false
    @State private var path: [UUID] = []
    @State private var completed: [WorkoutSession] = []
    @State private var repeatPlan: WorkoutTemplate?
    @State private var result: WorkoutSession?
    @State private var activeWorkoutSession: WorkoutSession?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage).foregroundStyle(FitnessPalette.danger)
                }

                if let change = viewModel.conflict {
                    let name = conflictName(change)
                    if case .save(let edit) = change.action, edit.workout_template.lockVersion == nil {
                        Text("Couldn’t sync \(name). Check its exercises and save again.").font(.subheadline)
                    } else {
                        Button { reviewing = true } label: {
                            Label("Review changes to \(name)", systemImage: "exclamationmark.triangle")
                        }
                        .confirmationDialog("Replace iPhone edits to \(name) with the Mac version?",
                                            isPresented: $reviewing, titleVisibility: .visible) {
                            Button("Use Mac version", role: .destructive) { Task { await viewModel.useMac(change) } }
                            Button("Keep on iPhone", role: .cancel) {}
                        } message: {
                            Text("Keeping your edits pauses workout plan sync. Logged workouts stay on this iPhone either way.")
                        }
                    }
                } else if viewModel.waitingForSync {
                    Label("Saved on iPhone · Waiting to sync", systemImage: "icloud.slash")
                        .font(.subheadline).foregroundStyle(FitnessPalette.muted)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                if let activeSession = viewModel.activeSession {
                    Section("In progress") {
                        Button {
                            activeWorkoutSession = activeSession
                        } label: {
                            Label("Resume \(activeSession.workoutTemplateName)", systemImage: "play.fill")
                        }
                    }
                }

                if viewModel.templates.isEmpty && viewModel.archived.isEmpty {
                    EmptyWorkoutsView(status: viewModel.libraryStatus, create: createWorkout) {
                        Task { await viewModel.load() }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } else if !viewModel.templates.isEmpty {
                    Section {
                        ForEach(viewModel.templates) { template in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    workoutRow(template)
                                    if let archived = template.archivedExercise {
                                        Text("Archived exercise · \(archived.name)")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                LibraryMenu(name: template.name, archive: { viewModel.setArchived(true, template: template) }) {
                                    Button("Edit workout", systemImage: "pencil") { editor = .edit(template) }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Saved workouts")
                            Spacer()
                            if viewModel.templates.count > 1 {
                                Button("Reorder") { reordering = true }
                                    .accessibilityLabel("Reorder workouts")
                            }
                        }
                    }
                }

                ArchiveSection(rows: viewModel.archived, name: \.name) { viewModel.setArchived(false, template: $0) }

                Section {
                    NavigationLink {
                        RoutinesView(viewModel: routines)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Routines").font(.headline)
                                Text("Mobility and rehab exercises")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "checklist")
                        }
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let template = viewModel.templates.first(where: { $0.id == id }) {
                    WorkoutPreview(template: template, canStart: viewModel.activeSession == nil) {
                        Task {
                            if let session = await viewModel.startWorkout(template: template) {
                                activeWorkoutSession = session
                            }
                        }
                    } edit: {
                        editor = .edit(template)
                    }
                }
            }
            .navigationTitle("Workouts")
            .navigationBarTitleDisplayMode(.inline)
            .fitnessChrome()
            .toolbar {
                if !viewModel.templates.isEmpty || !viewModel.archived.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New", action: createWorkout)
                            .accessibilityLabel("Create workout")
                    }
                }
            }
            .onChange(of: library.revision) { _, _ in viewModel.reloadLibrary() }
            .refreshable {
                await viewModel.load()
                loadResults()
            }
            .onAppear { loadResults() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                loadResults()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                loadResults()
                await viewModel.load()
                loadResults()
            }
            .sheet(item: $result, onDismiss: {
                guard let plan = repeatPlan else { return }
                repeatPlan = nil
                Task { activeWorkoutSession = await viewModel.startWorkout(template: plan) }
            }) { session in
                NavigationStack {
                    WorkoutResult(session: session, plans: viewModel.templates, canRepeat: viewModel.activeSession == nil) {
                        repeatPlan = $0
                    }
                        .toolbar {
                            Button("Close") { result = nil }
                            Button("View plan") {
                                result = nil
                                path.append(session.workoutTemplateID)
                            }
                        }
                }
            }
            .sheet(isPresented: $reordering) {
                WorkoutOrderView(viewModel: viewModel, workouts: viewModel.templates)
            }
            .sheet(item: $editor) { destination in
                WorkoutTemplateFormView(template: destination.record, viewModel: viewModel)
            }
            .sheet(item: $activeWorkoutSession, onDismiss: {
                loadResults()
                viewModel.refreshActiveSession()
                path.removeAll()
            }) { session in
                NavigationStack {
                    ActiveWorkoutView(session: session, workoutTemplate: viewModel.activeWorkoutTemplate)
                }
            }
        }
    }

    private func conflictName(_ change: PlanChange) -> String {
        switch change.action {
        case .order: "workout order"
        case .archive(let row, _): (viewModel.templates + viewModel.archived).first { $0.id == row.id }?.name ?? "workout"
        case .save(let edit): edit.workout_template.name
        }
    }

    private func createWorkout() {
        editor = .create
    }

    private func loadResults() {
        completed = ActiveWorkoutStore.live.recentWorkouts().sessions.finished(on: .now)
    }

    @ViewBuilder
    private func workoutRow(_ template: WorkoutTemplate) -> some View {
        if viewModel.activeSession?.workoutTemplateID != template.id,
           let session = completed.first(where: { $0.workoutTemplateID == template.id }) {
            CompletedRow(title: template.name, detail: session.historySummary) { result = session }
        } else {
            planRow(template)
        }
    }

    private func planRow(_ template: WorkoutTemplate) -> some View {
        HStack(spacing: 12) {
            Button {
                if template.canStart {
                    path.append(template.id)
                } else {
                    editor = .edit(template)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(template.name).font(.headline).foregroundStyle(FitnessPalette.ink)
                    Text(template.canStart ? template.summary : "Add exercises to finish setup")
                        .font(.subheadline)
                        .foregroundStyle(FitnessPalette.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint(template.canStart ? "Preview workout" : "Edit workout")
            if template.canStart && viewModel.activeSession == nil {
                Button("Start") {
                    Task { activeWorkoutSession = await viewModel.startWorkout(template: template) }
                }
                .buttonStyle(FitnessFilledButtonStyle())
                .disabled(viewModel.startingTemplateID != nil)
                .accessibilityLabel("Start \(template.name)")
            }
        }
    }
}

extension WorkoutTemplate {
    var archivedExercise: TemplateExerciseSummary? {
        for slot in slots {
            if slot.defaultExercise.archivedAt != nil { return slot.defaultExercise }
            if let option = slot.exerciseOptions.first(where: { $0.exercise.archivedAt != nil }) { return option.exercise }
        }
        return nil
    }

    var summary: String {
        let sets = slots.reduce(0) { $0 + $1.setPrescriptions.count }
        return "\(slots.count) \(slots.count == 1 ? "exercise" : "exercises") · \(sets) \(sets == 1 ? "set" : "sets")"
    }
}

struct EmptyWorkoutsView: View {
    let status: WorkoutTemplatesViewModel.LibraryStatus
    let create: () -> Void
    let retry: () -> Void

    var body: some View {
        switch status {
        case .loading:
            ProgressView("Loading workouts…")
                .frame(maxWidth: .infinity, minHeight: 150)
        case .ready:
            SetupCard(
                icon: "figure.strengthtraining.traditional",
                title: "Your first workout",
                detail: "Add exercises and choose your sets and reps. Save the workout to train with it anytime, even offline.",
                actionTitle: "Create workout",
                action: create
            )
        case .offline:
            SetupCard(
                icon: "wifi.slash",
                title: "No workouts on this phone",
                detail: "Create a workout here or pull down to refresh when you reconnect.",
                actionTitle: "Create workout",
                action: create
            )
        }
    }
}

struct SetupCard: View {
    let icon: String
    let title: String
    let detail: String
    let actionTitle: String
    var actionIcon = "plus"
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(FitnessPalette.accent)
                .frame(width: 54, height: 54)
                .background(FitnessPalette.accentSoft, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(FitnessPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.body)
                .foregroundStyle(FitnessPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Label(actionTitle, systemImage: actionIcon)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(FitnessFilledButtonStyle())
            .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).stroke(FitnessPalette.line, lineWidth: 1)
        }
    }
}

private struct WorkoutOrderView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: WorkoutTemplatesViewModel
    @State var workouts: [WorkoutTemplate]
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).foregroundStyle(FitnessPalette.danger)
                }
                ForEach(workouts) { template in
                    Text(template.name)
                }
                .onMove { source, destination in
                    workouts.move(fromOffsets: source, toOffset: destination)
                }
            }
            .environment(\.editMode, .constant(.active))
            .disabled(saving)
            .navigationTitle("Reorder workouts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task { await save() }
                    }
                    .disabled(saving || workouts.map(\.id) == viewModel.templates.map(\.id))
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() async {
        defer { saving = false }
        do {
            try await viewModel.saveOrder(workouts)
            dismiss()
        } catch WorkoutTemplateAPIError.rejected(statusCode: 409) {
            error = "Workouts changed. Cancel and pull down to refresh before reordering."
        } catch {
            self.error = "Couldn’t confirm the order. Check your connection and try again."
        }
    }
}
