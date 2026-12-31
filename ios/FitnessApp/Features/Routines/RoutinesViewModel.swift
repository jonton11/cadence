import Foundation

@MainActor
final class RoutinesViewModel: ObservableObject {
    @Published private var journal = RoutineJournal()
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var needsAttention = false
    @Published var errorMessage: String?

    var routines: [Routine] { journal.library.filter { !journal.isArchived($0) } }
    var archived: [Routine] { journal.library.filter(journal.isArchived) }
    func archiveTarget(_ id: UUID) -> Bool? { journal.archiveTargets?[id] }
    var pinned: Routine? { routines.first { $0.id == journal.pin } }
    var activeSessions: [RoutineSession] { journal.resumable(on: now()) }
    var recent: [RoutineSession] { journal.recent }
    var hasPending: Bool { journal.hasPending }
    var conflictedRoutines: [Routine] { journal.library.filter { journal.conflicts?[$0.id] != nil } }
    func conflict(_ id: UUID) -> Routine? { journal.conflicts?[id] }
    func hasStructureEdit(_ id: UUID) -> Bool { journal.edited?.contains(id) == true }
    func completedToday(_ routine: Routine) -> Bool { latestToday(routine) != nil }

    func displayName(for session: RoutineSession) -> String {
        routines.first { $0.id == session.routineID }?.name ?? session.routineName
    }

    func latestToday(_ routine: Routine) -> RoutineSession? {
        let day = now()
        return recent.first { session in
            guard session.routineID == routine.id, session.status == .completed,
                  let date = session.completedAt?.workoutHistoryDate else { return false }
            return Calendar.current.isDate(date, inSameDayAs: day)
        }
    }
    func isPending(_ id: UUID) -> Bool { journal.pending[id] != nil }

    private var refreshID: UUID?
    private var libraryRevision = 0
    private var sessionRevision = 0
    private var syncTask: Task<Void, Never>?
    private var readFailed = false
    private let renameRoutine: (Routine, String) async throws -> Routine
    private let archiveRoutine: (Routine, String?) async throws -> Routine
    private let saveRoutine: (Routine, Bool) async throws -> Routine
    private let library: LibrarySync
    private let listRoutines: () async throws -> [Routine]
    private let listActiveSessions: () async throws -> RoutineSessionPage
    private let startRoutineSession: (RoutineSessionStartPayload) async throws -> RoutineSession
    private let updateRoutineSessionItem: (UUID, RoutineSessionItemUpdatePayload) async throws -> RoutineSessionItem
    private let completeRoutineSession: (UUID, RoutineSessionCompletionPayload) async throws -> RoutineSession
    private let fetchSession: (UUID) async throws -> RoutineSession
    private let routineSessionStartStore: RoutineSessionStartStore
    private let store: RoutineJournalStore?
    private let now: () -> Date
    private let makeID: () -> UUID

    convenience init(apiClient: RoutineAPIClient = .live) {
        self.init(
            listRoutines: { try await apiClient.listRoutines() },
            listActiveSessions: { try await apiClient.listRoutineSessions(status: .active) },
            startRoutineSession: { try await apiClient.startRoutineSession(payload: $0) },
            updateRoutineSessionItem: { try await apiClient.updateRoutineSessionItem(id: $0, payload: $1) },
            completeRoutineSession: { try await apiClient.completeRoutineSession(id: $0, payload: $1) },
            routineSessionStartStore: .live,
            store: .live,
            archiveRoutine: { try await apiClient.archive($0, at: $1) },
            saveRoutine: { try await apiClient.save($0, creating: $1) },
            renameRoutine: { try await apiClient.rename($0, to: $1) },
            fetchSession: { try await apiClient.routineSession(id: $0) }
        )
    }

    init(
        listRoutines: @escaping () async throws -> [Routine],
        listActiveSessions: @escaping () async throws -> RoutineSessionPage,
        startRoutineSession: @escaping (RoutineSessionStartPayload) async throws -> RoutineSession,
        updateRoutineSessionItem: @escaping (UUID, RoutineSessionItemUpdatePayload) async throws -> RoutineSessionItem,
        completeRoutineSession: @escaping (UUID, RoutineSessionCompletionPayload) async throws -> RoutineSession,
        routineSessionStartStore: RoutineSessionStartStore,
        store: RoutineJournalStore? = nil,
        library: LibrarySync = .shared,
        archiveRoutine: @escaping (Routine, String?) async throws -> Routine = { _, _ in throw RoutineAPIError.invalidResponse },
        saveRoutine: @escaping (Routine, Bool) async throws -> Routine = { _, _ in throw RoutineAPIError.invalidResponse },
        renameRoutine: @escaping (Routine, String) async throws -> Routine = { _, _ in throw RoutineAPIError.invalidResponse },
        fetchSession: @escaping (UUID) async throws -> RoutineSession = { _ in throw RoutineAPIError.invalidResponse },
        now: @escaping () -> Date = Date.init,
        makeID: @escaping () -> UUID = UUID.init
    ) {
        self.library = library
        self.archiveRoutine = archiveRoutine
        self.saveRoutine = saveRoutine
        self.renameRoutine = renameRoutine
        self.listRoutines = listRoutines
        self.listActiveSessions = listActiveSessions
        self.startRoutineSession = startRoutineSession
        self.updateRoutineSessionItem = updateRoutineSessionItem
        self.completeRoutineSession = completeRoutineSession
        self.routineSessionStartStore = routineSessionStartStore
        self.store = store
        self.fetchSession = fetchSession
        self.now = now
        self.makeID = makeID
        restore()
    }

    private func restore() {
        do {
            journal = try store?.load() ?? RoutineJournal()
            readFailed = false
        } catch {
            readFailed = true
            errorMessage = "Couldn’t open saved routines. Please retry."
        }
    }

    @discardableResult
    private func commit(_ change: (inout RoutineJournal) -> Void) -> Bool {
        guard !readFailed else { return false }
        var next = journal
        change(&next)
        do {
            try store?.save(next)
            journal = next
            return true
        } catch {
            errorMessage = "Couldn’t save this change on your iPhone. Try again."
            return false
        }
    }

    func save(_ draft: Routine, editing original: Routine?) async -> String? {
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == true ? nil : trimmed
        }
        var updated = draft
        updated.notes = clean(draft.notes)
        for i in updated.items.indices {
            updated.items[i].position = i + 1
            updated.items[i].notesOverride = clean(updated.items[i].notesOverride)
        }
        updated.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.name.isEmpty, !updated.items.isEmpty else { return "Enter a name and add an exercise." }
        guard conflict(draft.id) == nil else { return "Review the conflicting change in Routines before editing." }
        let current = routines.first { $0.id == draft.id }
        guard current.map({ RoutineDefinition($0) }) == original.map({ RoutineDefinition($0) }) else {
            return "This routine changed. Reopen it to see the latest version."
        }
        if let current {
            updated.lockVersion = current.lockVersion
            var renamed = current
            renamed.name = updated.name
            if RoutineDefinition(renamed) == RoutineDefinition(updated) && !hasStructureEdit(updated.id) {
                return await rename(current, to: updated.name)
            }
        }
        updated.updatedAt = now().apiTimestamp
        guard commit({ state in
            if let current { state.freezeSessions(beforeEditing: current) }
            state.library.removeAll { $0.id == updated.id }
            state.library.append(updated)
            state.sortLibrary()
            state.renamed?.remove(updated.id)
            state.edited = (state.edited ?? []).union([updated.id])
            if current == nil { state.created = (state.created ?? []).union([updated.id]) }
        }) else { return "Couldn’t save the routine on this iPhone." }
        libraryRevision += 1
        scheduleSync()
        return nil
    }

    func rename(_ routine: Routine, to draft: String) async -> String? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Enter a routine name." }
        guard name != routine.name else { return nil }
        guard let index = journal.library.firstIndex(of: routine) else {
            return "The routine changed. Reopen it to see the latest version."
        }
        guard commit({ state in
            state.library[index].name = name
            state.renamed = (state.renamed ?? []).union([routine.id])
            state.sortLibrary()
        }) else { return "Couldn’t save the name on this iPhone." }
        libraryRevision += 1
        scheduleSync()
        return nil
    }

    func resolveConflict(_ id: UUID, keepLocal: Bool) {
        guard let remote = journal.conflicts?[id], let index = journal.library.firstIndex(where: { $0.id == id }) else { return }
        let name = journal.library[index].name
        guard commit({ state in
            if keepLocal && state.edited?.contains(id) == true {
                state.library[index].lockVersion = remote.lockVersion
            } else {
                state.library[index] = remote
                if keepLocal {
                    if state.renamed?.contains(id) == true { state.library[index].name = name }
                } else {
                    state.archiveTargets?[id] = nil
                    state.renamed?.remove(id)
                    state.edited?.remove(id)
                }
            }
            state.created?.remove(id)
            state.conflicts?[id] = nil
            state.sortLibrary()
        }) else { return }
        libraryRevision += 1
        scheduleSync()
    }

    private func syncNewExercises(_ ids: Set<UUID>) async throws {
        func hasMissingExercises() throws -> Bool {
            try library.snapshot().exerciseChanges?.contains { $0.isNew && ids.contains($0.exercise.id) } == true
        }
        if try hasMissingExercises() {
            await library.retry()
            if try hasMissingExercises() { throw RoutineAPIError.invalidResponse }
        }
    }

    private func uploadDefinition(_ routine: Routine) async throws {
        try await syncNewExercises(Set(routine.items.map(\.exerciseID)))
        let remote = try await saveRoutine(routine, journal.created?.contains(routine.id) == true)
        try Task.checkCancellation()
        guard remote.id == routine.id, remote.archivedAt == nil,
              let index = journal.library.firstIndex(where: { $0.id == routine.id }) else { throw RoutineAPIError.invalidResponse }
        let saved = RoutineDefinition(remote)
        guard commit({ state in
            state.created?.remove(routine.id)
            if saved == RoutineDefinition(state.library[index]) {
                state.library[index] = remote
                state.edited?.remove(routine.id)
            } else if saved == RoutineDefinition(routine) {
                // Advance the version without losing a second edit made during upload.
                state.library[index].lockVersion = remote.lockVersion
            } else {
                if state.conflicts == nil { state.conflicts = [:] }
                state.conflicts?[routine.id] = remote
            }
            state.sortLibrary()
        }) else { throw RoutineAPIError.invalidResponse }
        libraryRevision += 1
    }

    private func uploadName(_ routine: Routine) async throws {
        let remote: Routine
        do {
            remote = try await renameRoutine(routine, routine.name)
        } catch RoutineAPIError.requestFailed(statusCode: 409) {
            guard let latest = try await listRoutines().first(where: { $0.id == routine.id }) else {
                throw RoutineAPIError.invalidResponse
            }
            remote = latest
        }
        try Task.checkCancellation()
        guard remote.id == routine.id, let index = journal.library.firstIndex(where: { $0.id == routine.id }) else {
            throw RoutineAPIError.invalidResponse
        }
        let current = journal.library[index].name
        guard commit({ state in
            if state.edited?.contains(routine.id) == true {
                if RoutineDefinition(remote) == RoutineDefinition(routine) {
                    state.library[index].lockVersion = remote.lockVersion
                }
            } else if remote.name == current {
                state.library[index] = remote
                state.renamed?.remove(routine.id)
            } else if remote.name == routine.name {
                // A newer local edit arrived during this request.
                state.library[index] = remote
                state.library[index].name = current
            } else {
                if state.conflicts == nil { state.conflicts = [:] }
                state.conflicts?[routine.id] = remote
            }
            state.sortLibrary()
        }) else { throw RoutineAPIError.invalidResponse }
        libraryRevision += 1
    }

    func setArchived(_ archived: Bool, routine: Routine) {
        guard let current = journal.library.first(where: { $0.id == routine.id }),
              journal.isArchived(current) != archived, conflict(current.id) == nil else { return }
        guard commit({ state in
            if archived {
                state.freezeSessions(beforeEditing: current)
                if state.pin == current.id { state.pin = nil }
            }
            if state.archiveTargets == nil { state.archiveTargets = [:] }
            state.archiveTargets?[current.id] = archived
        }) else { return }
        libraryRevision += 1
        scheduleSync()
    }

    private func uploadArchive(_ routine: Routine, archived: Bool) async throws {
        let id = routine.id
        let remote = try await archiveRoutine(routine, archived ? now().apiTimestamp : nil)
        try Task.checkCancellation()
        guard remote.id == id, let index = journal.library.firstIndex(where: { $0.id == id }),
              commit({ state in
                  if (remote.archivedAt != nil) != archived {
                      if state.conflicts == nil { state.conflicts = [:] }
                      state.conflicts?[id] = remote
                      return
                  }
                  if state.pendingDefinitions.contains(id) {
                      state.library[index].lockVersion = remote.lockVersion
                      state.library[index].archivedAt = remote.archivedAt
                  } else {
                      state.library[index] = remote
                      state.sortLibrary()
                  }
                  if state.archiveTargets?[id] == archived { state.archiveTargets?[id] = nil }
              }) else { throw RoutineAPIError.invalidResponse }
        libraryRevision += 1
    }

    func togglePin(_ routine: Routine) {
        guard !journal.isArchived(routine) else { return }
        commit { $0.pin = $0.pin == routine.id ? nil : routine.id }
    }

    func load() async {
        if readFailed { restore() }
        guard !readFailed else { return }
        let id = UUID()
        refreshID = id
        isLoading = true
        loadError = nil
        errorMessage = nil
        scheduleSync()

        async let available = refreshRoutines(id)
        async let active = refreshSessions(id)
        let results = await (available, active)
        guard id == refreshID else { return }
        defer { isLoading = false }
        guard !Task.isCancelled else { return }

        switch results {
        case (true, true): hasLoaded = true
        case (false, true): loadError = "Couldn’t refresh available routines."
        case (true, false): loadError = "Couldn’t refresh routines in progress."
        case (false, false): loadError = "Couldn’t refresh routines."
        }
    }

    private func refreshRoutines(_ id: UUID) async -> Bool {
        do {
            let revision = libraryRevision
            let available = try await listRoutines()
            guard revision == libraryRevision else { return true }
            guard id == refreshID, !Task.isCancelled else { return false }
            return commit { state in
                let pending = state.pendingDefinitions.union((state.archiveTargets ?? [:]).keys)
                state.library = available.filter { !pending.contains($0.id) } +
                    state.library.filter { pending.contains($0.id) }
                state.sortLibrary()
                if !state.library.contains(where: { $0.id == state.pin && !state.isArchived($0) }) { state.pin = nil }
            }
        } catch {
            return false
        }
    }

    private func refreshSessions(_ id: UUID) async -> Bool {
        let revision = sessionRevision
        do {
            let page = try await listActiveSessions()
            guard id == refreshID, !Task.isCancelled else { return false }
            guard sessionRevision == revision else { return true }
            guard commit({ state in
                let pending = state.pending
                state.sessions = state.sessions.filter { pending[$0.id] != nil } +
                    page.sessions.filter { pending[$0.id] == nil }
            }) else { return false }
            if let legacy = try routineSessionStartStore.load(),
               page.sessions.contains(where: { $0.id == legacy.id }) {
                try routineSessionStartStore.clear()
            }
            return true
        } catch {
            return false
        }
    }

    func active(for routine: Routine) -> RoutineSession? {
        activeSessions.first { $0.routineID == routine.id }
    }

    func start(routine: Routine) -> RoutineSession? {
        if let existing = active(for: routine) { return existing }
        guard !journal.isArchived(journal.library.first { $0.id == routine.id } ?? routine) else { return nil }
        errorMessage = nil
        let legacy: RoutineSessionStartPayload?
        do {
            legacy = try routineSessionStartStore.load()
        } catch {
            errorMessage = "Couldn’t read your previous routine start."
            return nil
        }
        let items = routine.items.sorted { $0.position < $1.position }
        let recovering = legacy?.routineID == routine.id ? legacy : nil
        let id = recovering?.id ?? makeID()
        let time = recovering?.startedAt ?? now().apiTimestamp
        let rows = items.map { item in
            item.sessionRow(id: recovering?.items.first { $0.routineItemID == item.id }?.id ?? makeID())
        }
        let session = RoutineSession(
            id: id, routineID: routine.id, routineName: routine.name, status: .active,
            startedAt: time, items: rows, createdAt: time, updatedAt: time, lockVersion: 0
        )
        guard let payload = RoutineSessionStartPayload(snapshot: session) else { return nil }
        guard commit({ state in
            state.sessions.insert(session, at: 0)
            state.pending[id] = [.start(payload)]
        }) else { return nil }
        if recovering != nil { try? routineSessionStartStore.clear() }
        sessionRevision += 1
        scheduleSync()
        return session
    }

    func record(_ selection: SetEntry, reps: Int?, load: Double?, in sessionID: UUID) -> Bool {
        let exercise = selection.exercise
        let set = selection.set
        guard let session = activeSessions.first(where: { $0.id == sessionID }),
              let current = session.workout(in: journal.library).exercises.first(where: { $0.id == exercise.id }),
              current.selectedExercise == exercise.selectedExercise,
              let row = current.workoutSessionSets.first(where: { $0.id == set.id }),
              row.actualReps == set.actualReps, row.actualLoadValue == set.actualLoadValue,
              row.completionState == set.completionState, row.targetRepMin == set.targetRepMin else {
            errorMessage = "This set changed. Reopen it to continue."
            return false
        }
        return record(reps, load: load, unit: exercise.selectedExercise.loadType,
                      set: set.position, itemID: exercise.id, in: sessionID)
    }

    @discardableResult
    func record(_ value: Int?, load: Double? = nil, unit: LoadType = .none, set: Int, itemID: UUID, in sessionID: UUID) -> Bool {
        guard let index = journal.sessions.firstIndex(where: { $0.id == sessionID && $0.status == .active }),
              let row = journal.sessions[index].items.firstIndex(where: { $0.id == itemID }) else { return false }
        let item = journal.sessions[index].items[row]
        guard item.usesSets, (1...item.setCount).contains(set),
              (0...Int(Int32.max)).contains(value ?? 0) else { return false }
        var results = item.setResults ?? [:]
        guard load.map({ $0.isFinite && (0...99_999_999.99).contains($0) && unit.hasLoad }) ?? true,
              results.values.allSatisfy({ $0.unit == unit }) else {
            errorMessage = "Check the exercise weight and unit."
            return false
        }
        let result = value.map { RoutineSetResult(value: $0, load: load, unit: unit) }
        guard results[String(set)] != result else { return true }
        results[String(set)] = result
        return save(results, sessionID: sessionID, index: index, row: row)
    }

    func skipRemaining(_ exercise: WorkoutSessionExercise, in sessionID: UUID) {
        guard let index = journal.sessions.firstIndex(where: { $0.id == sessionID && $0.status == .active }),
              let row = journal.sessions[index].items.firstIndex(where: { $0.id == exercise.id }) else { return }
        let item = journal.sessions[index].items[row]
        guard item.usesSets, !item.isCompleted else { return }
        var results = item.setResults ?? [:]
        let unit = results.values.first?.unit ?? exercise.selectedExercise.loadType
        for number in 1...item.setCount where results[String(number)] == nil {
            results[String(number)] = RoutineSetResult(value: nil, load: nil, unit: unit)
        }
        _ = save(results, sessionID: sessionID, index: index, row: row)
    }

    private func save(_ results: [String: RoutineSetResult], sessionID: UUID, index: Int, row: Int) -> Bool {
        let item = journal.sessions[index].items[row]
        let itemID = item.id
        let time = results.count == item.setCount ? now().apiTimestamp : nil
        errorMessage = nil
        guard commit({ state in
            state.sessions[index].items[row].setResults = results
            state.sessions[index].items[row].completedAt = time
            state.pending[sessionID, default: []].append(.check(itemID, completedAt: time, results: results))
        }) else { return false }
        sessionRevision += 1
        scheduleSync()
        return true
    }

    func toggle(itemID: UUID, in sessionID: UUID) {
        guard let index = journal.sessions.firstIndex(where: { $0.id == sessionID && $0.status == .active }),
              let row = journal.sessions[index].items.firstIndex(where: { $0.id == itemID }) else { return }
        errorMessage = nil
        let time = journal.sessions[index].items[row].isCompleted ? nil : now().apiTimestamp
        guard commit({ state in
            state.sessions[index].items[row].completedAt = time
            state.pending[sessionID, default: []].append(.check(itemID, completedAt: time))
        }) else { return }
        sessionRevision += 1
        scheduleSync()
    }

    func complete(sessionID: UUID) -> Bool {
        guard let index = journal.sessions.firstIndex(where: { $0.id == sessionID && $0.status == .active }),
              journal.sessions[index].items.allSatisfy(\.isCompleted) else { return false }
        errorMessage = nil
        let time = now().apiTimestamp
        guard commit({ state in
            state.sessions[index].status = .completed
            state.sessions[index].completedAt = time
            state.pending[sessionID, default: []].append(.finish(time))
            state.recent.insert(state.sessions[index], at: 0)
        }) else { return false }
        sessionRevision += 1
        scheduleSync()
        return true
    }

    func stopSync() {
        refreshID = nil
        syncTask?.cancel()
    }

    private func scheduleSync() {
        guard syncTask == nil, hasPending else { return }
        syncTask = Task { await drain() }
    }

    func sync() async {
        scheduleSync()
        await syncTask?.value
    }

    private func hasPendingStart(_ id: UUID) -> Bool {
        journal.sessions.contains { session in
            guard session.routineID == id else { return false }
            if case .start = journal.pending[session.id]?.first { return true }
            return false
        }
    }

    // Restoring, logging and archiving again offline still requires a restore
    // before Rails can accept the intervening definition or session start.
    private func needsRestore(_ routine: Routine) -> Bool {
        guard let target = archiveTarget(routine.id) else { return false }
        return !target || (routine.archivedAt != nil &&
            (journal.pendingDefinitions.contains(routine.id) || hasPendingStart(routine.id)))
    }

    // Serialize writes, but never hold the UI open for a network request.
    private func drain() async {
        defer { syncTask = nil }
        var failed = Set<UUID>()
        needsAttention = false
        var failedDefinitions = Set<UUID>()
        // Restore before editing or starting. Create before attempting either status change.
        while !Task.isCancelled, let routine = journal.library.first(where: {
            (journal.pendingDefinitions.contains($0.id) || needsRestore($0)) &&
                conflict($0.id) == nil && !failedDefinitions.contains($0.id)
        }) {
            do {
                if needsRestore(routine) && journal.created?.contains(routine.id) != true {
                    try await uploadArchive(routine, archived: false)
                } else if hasStructureEdit(routine.id) { try await uploadDefinition(routine) }
                else { try await uploadName(routine) }
            } catch is URLError {
                return
            } catch {
                failedDefinitions.insert(routine.id)
                needsAttention = true
            }
        }
        while !Task.isCancelled, let id = journal.sessions.reversed().first(where: {
            journal.pending[$0.id] != nil && !failed.contains($0.id) &&
                $0.routineID.map { id in
                    journal.created?.contains(id) == true ||
                        journal.library.first(where: { $0.id == id }).map(needsRestore) == true
                } != true
        })?.id, let change = journal.pending[id]?.first {
            do {
                try await upload(change, for: id)
            } catch is URLError {
                return
            } catch {
                failed.insert(id)
                needsAttention = true
            }
        }
        // Rails requires an active definition for queued session starts.
        for routine in journal.library where !Task.isCancelled && archiveTarget(routine.id) == true {
            guard conflict(routine.id) == nil, !journal.pendingDefinitions.contains(routine.id),
                  !hasPendingStart(routine.id) else { continue }
            do { try await uploadArchive(routine, archived: true) }
            catch is URLError { return }
            catch { needsAttention = true }
        }
    }

    private func upload(_ change: RoutineJournal.Change, for id: UUID) async throws {
        guard let session = journal.sessions.first(where: { $0.id == id }) else {
            throw RoutineAPIError.invalidResponse
        }
        var acknowledged: RoutineSessionItem?
        switch change {
        case .start(let payload):
            // A new exercise may have been removed from the plan after logging.
            if payload.routineName != nil {
                try await syncNewExercises(Set(payload.items.compactMap(\.exerciseID)))
            }
            let remote = try await startRoutineSession(payload)
            guard remote.id == id, remote.routineID == session.routineID, remote.status == .active,
                  remote.items.count == session.items.count,
                  zip(remote.items, session.items).allSatisfy({ $0.sameMovement(as: $1, snapshot: payload.routineName != nil) }),
                  zip(remote.items, session.items).allSatisfy({ $0.sameTargets(as: $1) }) ||
                    journal.canReplayChecklist(session, onto: remote) else {
                throw RoutineAPIError.invalidResponse
            }
        case .check(let itemID, let time, let results):
            guard let item = session.items.first(where: { $0.id == itemID }) else {
                throw RoutineAPIError.invalidResponse
            }
            let payload = RoutineSessionItemUpdatePayload(
                completed: time != nil, completedAt: time, lockVersion: item.lockVersion, setResults: results
            )
            do {
                acknowledged = try await updateRoutineSessionItem(itemID, payload)
            } catch RoutineAPIError.requestFailed(statusCode: 409) {
                // A lost response can leave this exact write committed on Rails.
                let remote = try await fetchSession(id)
                guard remote.status == .active, let row = remote.items.first(where: { $0.id == itemID }),
                      row.lockVersion == item.lockVersion + 1, row.completedAt == time else {
                    throw RoutineAPIError.invalidResponse
                }
                acknowledged = row
            }
            guard acknowledged?.id == itemID, acknowledged?.setResults == results else { throw RoutineAPIError.invalidResponse }
        case .finish(let time):
            let payload = RoutineSessionCompletionPayload(status: .completed, completedAt: time, lockVersion: session.lockVersion)
            let remote: RoutineSession
            do {
                remote = try await completeRoutineSession(id, payload)
            } catch RoutineAPIError.requestFailed(statusCode: 422) {
                remote = try await fetchSession(id)
                guard remote.completedAt == time else { throw RoutineAPIError.invalidResponse }
            }
            guard remote.id == id, remote.status == .completed else { throw RoutineAPIError.invalidResponse }
        }

        try Task.checkCancellation()
        // Use the latest local state. More taps may have arrived during the request.
        guard commit({ state in
            state.pending[id]?.removeFirst()
            if state.pending[id]?.isEmpty == true { state.pending[id] = nil }
            if let acknowledged, let i = state.sessions.firstIndex(where: { $0.id == id }),
               let j = state.sessions[i].items.firstIndex(where: { $0.id == acknowledged.id }) {
                state.sessions[i].items[j].lockVersion = acknowledged.lockVersion
                if state.pending[id] == nil { state.sessions[i].items[j] = acknowledged }
            }
            if case .finish = change {
                state.sessions.removeAll { $0.id == id }
                let pending = state.pending
                state.recent = state.recent.enumerated().compactMap { index, entry in
                    index < 25 || pending[entry.id] != nil ? entry : nil
                }
            }
        }) else { throw RoutineAPIError.invalidResponse }
        sessionRevision += 1
    }
}

private extension RoutineSessionItem {
    func sameMovement(as other: Self, snapshot: Bool) -> Bool {
        id == other.id && (routineItemID == other.routineItemID || (snapshot && routineItemID == nil)) &&
            exerciseID == other.exerciseID && position == other.position &&
            (loadType == nil || other.loadType == nil || loadType == other.loadType)
    }

    func sameTargets(as other: Self) -> Bool {
        targetMode == other.targetMode && sets == other.sets &&
            targetReps == other.targetReps && targetDurationSeconds == other.targetDurationSeconds
    }
}

private extension RoutineJournal {
    // Older journals only stored IDs in the start request and read units from
    // the library. Preserve those sessions before replacing their definition.
    mutating func freezeSessions(beforeEditing routine: Routine) {
        for i in sessions.indices where sessions[i].routineID == routine.id {
            let id = sessions[i].id
            if sessions[i].status == .active {
                for j in sessions[i].items.indices where sessions[i].items[j].loadType == nil {
                    let row = sessions[i].items[j]
                    sessions[i].items[j].loadType = row.setResults?.values.first?.unit ??
                        routine.items.first { $0.exerciseID == row.exerciseID }?.exercise.loadType
                }
            }
            if case .start(let request) = pending[id]?.first, request.routineName == nil,
               let snapshot = RoutineSessionStartPayload(snapshot: sessions[i]) {
                pending[id]?[0] = .start(snapshot)
            }
        }
    }

    // Rails snapshots the current targets at start. A finished legacy checklist
    // can still replay its original timestamps onto the same untouched movements.
    func canReplayChecklist(_ local: RoutineSession, onto remote: RoutineSession) -> Bool {
        guard local.status == .completed, local.routineID != nil,
              remote.lockVersion == 0, local.lockVersion == 0, remote.completedAt == nil,
              let changes = pending[local.id], case .finish(let end) = changes.last,
              end == local.completedAt else { return false }

        var checks: [UUID: String] = [:]
        for change in changes.dropFirst().dropLast() {
            guard case .check(let id, let time?, nil) = change, checks[id] == nil else { return false }
            checks[id] = time
        }
        return checks.count == local.items.count && zip(local.items, remote.items).allSatisfy { item, server in
            item.routineItemID != nil && item.exerciseID != nil && item.targetMode == .completionOnly &&
                item.sets == nil && item.targetReps == nil && item.targetDurationSeconds == nil &&
                item.isCompleted && item.completedAt == checks[item.id] && item.setResults == nil &&
                server.targetMode == .reps && !server.isCompleted && server.setResults == nil &&
                server.lockVersion == 0 && item.lockVersion == 0
        }
    }

    mutating func sortLibrary() {
        library.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
