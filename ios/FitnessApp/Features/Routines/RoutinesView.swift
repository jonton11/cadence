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

    private var session: RoutineSession? {
        viewModel.activeSessions.first { $0.id == sessionID }
    }

    var body: some View {
        Group {
            if let session {
                List {
                    if let errorMessage = viewModel.errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(session.progressLabel)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if viewModel.isPending(session.id) {
                                Label("Saved on iPhone", systemImage: "iphone")
                                    .font(.caption)
                                    .foregroundStyle(FitnessPalette.muted)
                            }
                        }
                        ProgressView(
                            value: Double(session.loggedSets),
                            total: Double(max(session.totalSets, 1))
                        )
                    }
                    .padding(.vertical, 6)

                    ForEach(session.items.sorted { $0.position < $1.position }) { item in
                        if item.usesSets {
                            Section {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.exerciseName).font(.headline)
                                    if let notes = item.notes { Text(notes).foregroundStyle(FitnessPalette.muted) }
                                }
                                ForEach(1...item.setCount, id: \.self) { number in
                                    RoutineSetRow(item: item, number: number) { value in
                                        viewModel.record(value, set: number, itemID: item.id, in: session.id)
                                    }
                                }
                            }
                        } else {
                            Button {
                                viewModel.toggle(itemID: item.id, in: session.id)
                            } label: {
                                RoutineChecklistRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                "\(item.isCompleted ? "Mark incomplete" : "Mark complete") \(item.exerciseName)"
                            )
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Button {
                        if viewModel.complete(sessionID: session.id) { dismiss() }
                    } label: {
                        Text("Finish Routine")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FitnessFilledButtonStyle())
                    .disabled(!session.items.allSatisfy(\.isCompleted))
                    .padding()
                    .background(.bar)
                }
                .fitnessChrome()
                .navigationTitle(session.routineName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "Routine Unavailable",
                    systemImage: "checklist",
                    description: Text("This routine is no longer active.")
                )
            }
        }
    }
}

private struct RoutineSetRow: View {
    let item: RoutineSessionItem
    let number: Int
    let save: (Int?) -> Void
    @State private var editing = false
    @State private var draft = ""

    private var value: Int? { item.setResults?[String(number)] }
    private var valid: Bool { Int(draft).map { $0 >= 0 && $0 <= Int32.max } ?? false }

    private func edit() {
        draft = (value ?? item.target).map(String.init) ?? ""
        editing = true
    }

    var body: some View {
        HStack {
            Text("Set \(number)")
            Spacer()
            Button(action: edit) {
                Text((value ?? item.target).map { "\($0) \(item.unit)" } ?? "Enter \(item.unit)")
                    .fontWeight(.semibold)
                    .frame(minWidth: 86, minHeight: 44)
                    .background(FitnessPalette.canvas, in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("Edit set \(number), \((value ?? item.target).map(String.init) ?? "no") \(item.unit)")
            Button {
                if value != nil { save(nil) }
                else if let target = item.target { save(target) }
                else { edit() }
            } label: {
                Image(systemName: value == nil ? "circle" : "checkmark.circle.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(value == nil ? "Log set \(number)" : "Clear set \(number)")
        }
        .buttonStyle(.borderless)
        .tint(FitnessPalette.accent)
        .alert("Set \(number) · \(item.unit)", isPresented: $editing) {
            TextField(item.unit, text: $draft).keyboardType(.numberPad)
            Button("Save") { if valid { save(Int(draft)) } }.disabled(!valid)
            if value != nil { Button("Clear", role: .destructive) { save(nil) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct RoutineChecklistRow: View {
    let item: RoutineSessionItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(item.isCompleted ? FitnessPalette.accent : FitnessPalette.muted)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.exerciseName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .strikethrough(item.isCompleted)

                Text(item.targetSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let notes = item.notes {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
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
