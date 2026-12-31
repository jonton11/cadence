import Foundation

// Only fields owned by the routine participate in conflict detection. Exercise
// metadata and server timestamps can change independently of the routine.
struct RoutineDefinition: Encodable, Equatable {
    struct Item: Encodable, Equatable {
        let id: UUID
        let exercise_id: UUID
        let target_mode: RoutineTargetMode
        let sets: Int?
        let target_reps: Int?
        let target_duration_seconds: Int?
        let notes_override: String?
    }
    let name: String
    let notes: String?
    let items: [Item]
    var lock_version: Int?

    init(_ routine: Routine, version: Int? = nil) {
        name = routine.name
        notes = routine.notes
        lock_version = version
        items = routine.items.map {
            Item(id: $0.id, exercise_id: $0.exerciseID, target_mode: $0.targetMode, sets: $0.sets,
                 target_reps: $0.targetReps, target_duration_seconds: $0.targetDurationSeconds,
                 notes_override: $0.notesOverride)
        }
    }
}

struct RoutineAPIClient {
    private static let listTimeout: TimeInterval = 8
    private var configuration: APIConfiguration
    var session: URLSession

    static let live = RoutineAPIClient(
        configuration: .live,
        session: .fitness
    )

    init(baseURL: URL, session: URLSession, sessionCookie: String = "") {
        configuration = APIConfiguration(baseURL: baseURL, sessionCookie: sessionCookie)
        self.session = session
    }

    init(configuration: APIConfiguration, session: URLSession) {
        self.configuration = configuration
        self.session = session
    }

    func listRoutines() async throws -> [Routine] {
        var rows: [Routine] = []
        while true {
            let page: RoutineListEnvelope = try await request(
                path: "/api/v1/routines", method: "GET", timeout: Self.listTimeout, queryItems: [
                    URLQueryItem(name: "status", value: "all"), URLQueryItem(name: "limit", value: "100"),
                    URLQueryItem(name: "offset", value: String(rows.count))
                ])
            rows.append(contentsOf: page.routines)
            guard let total = page.meta?.total, rows.count < total else { return rows }
            guard !page.routines.isEmpty else { throw RoutineAPIError.invalidResponse }
        }
    }

    func archive(_ routine: Routine, at date: String?) async throws -> Routine {
        struct Response: Decodable { let routine: Routine }
        let path = "/api/v1/routines/\(routine.id)"
        let patch = ArchivePatch(archivedAt: date, lockVersion: routine.lockVersion)
        let response: Response
        do {
            response = try await request(path: path, method: "PATCH", body: ["routine": patch])
        } catch RoutineAPIError.requestFailed(statusCode: 409) {
            response = try await request(path: path, method: "GET", timeout: Self.listTimeout)
        }
        return response.routine
    }

    func save(_ routine: Routine, creating: Bool) async throws -> Routine {
        struct Save: Encodable {
            let client_id: UUID
            let routine: RoutineDefinition
        }
        struct Response: Decodable { let routine: Routine }
        let payload = Save(client_id: routine.id, routine: RoutineDefinition(routine, version: creating ? nil : routine.lockVersion))
        let result: Response
        do {
            result = try await request(path: "/api/v1/routines/offline", method: "POST", body: payload)
        } catch RoutineAPIError.requestFailed(statusCode: 409) {
            // A retry after a lost response can already be on the server.
            result = try await request(path: "/api/v1/routines/\(routine.id.uuidString)", method: "GET", timeout: Self.listTimeout)
        }
        guard result.routine.id == routine.id, result.routine.archivedAt == nil else { throw RoutineAPIError.invalidResponse }
        return result.routine
    }

    func rename(_ routine: Routine, to name: String) async throws -> Routine {
        struct Rename: Encodable {
            let name: String
            let lock_version: Int
        }
        struct Response: Decodable { let routine: Routine }
        let result: Response = try await request(
            path: "/api/v1/routines/\(routine.id.uuidString)", method: "PATCH",
            body: ["routine": Rename(name: name, lock_version: routine.lockVersion)]
        )
        guard result.routine.id == routine.id else { throw RoutineAPIError.invalidResponse }
        return result.routine
    }

    func listRoutineSessions(
        status: RoutineSessionStatus,
        limit: Int = 50,
        offset: Int = 0
    ) async throws -> RoutineSessionPage {
        let envelope: RoutineSessionListEnvelope = try await request(
            path: "/api/v1/routine_sessions",
            method: "GET",
            timeout: status == .active ? Self.listTimeout : nil,
            queryItems: [
                URLQueryItem(name: "status", value: status.rawValue),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "offset", value: String(offset))
            ]
        )

        return RoutineSessionPage(
            sessions: envelope.routineSessions,
            limit: envelope.meta.limit,
            offset: envelope.meta.offset,
            total: envelope.meta.total
        )
    }

    func routineSession(id: UUID) async throws -> RoutineSession {
        let envelope: RoutineSessionEnvelope = try await request(
            path: "/api/v1/routine_sessions/\(id.uuidString)", method: "GET", timeout: Self.listTimeout
        )
        return envelope.routineSession
    }

    func startRoutineSession(payload: RoutineSessionStartPayload) async throws -> RoutineSession {
        let envelope: RoutineSessionEnvelope = try await request(
            path: "/api/v1/routine_sessions",
            method: "POST",
            body: RoutineSessionRequestEnvelope(routineSession: payload)
        )

        return envelope.routineSession
    }

    func updateRoutineSessionItem(
        id: UUID,
        payload: RoutineSessionItemUpdatePayload
    ) async throws -> RoutineSessionItem {
        let envelope: RoutineSessionItemEnvelope = try await request(
            path: "/api/v1/routine_session_items/\(id.uuidString)",
            method: "PATCH",
            body: RoutineSessionItemRequestEnvelope(routineSessionItem: payload)
        )

        return envelope.routineSessionItem
    }

    func completeRoutineSession(
        id: UUID,
        payload: RoutineSessionCompletionPayload
    ) async throws -> RoutineSession {
        let envelope: RoutineSessionEnvelope = try await request(
            path: "/api/v1/routine_sessions/\(id.uuidString)",
            method: "PATCH",
            body: RoutineSessionRequestEnvelope(routineSession: payload)
        )

        return envelope.routineSession
    }

    private func request<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        timeout: TimeInterval? = nil,
        queryItems: [URLQueryItem] = [],
        body: Body? = Optional<String>.none
    ) async throws -> Response {
        var request = try configuration.makeRequest(path: path, queryItems: queryItems)
        request.httpMethod = method
        if method != "GET" { request.timeoutInterval = Self.listTimeout }
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RoutineAPIError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw RoutineAPIError.requestFailed(statusCode: httpResponse.statusCode)
        }

        return try JSONDecoder().decode(Response.self, from: data)
    }
}

enum RoutineAPIError: Error, Equatable {
    case invalidResponse
    case requestFailed(statusCode: Int)
}

struct RoutineSessionPage: Equatable {
    var sessions: [RoutineSession]
    var limit: Int
    var offset: Int
    var total: Int

    var nextOffset: Int {
        offset + sessions.count
    }

    var hasNextPage: Bool {
        !sessions.isEmpty && nextOffset < total
    }
}

struct RoutineSessionStartPayload: Codable, Equatable {
    var id: UUID
    var routineID: UUID
    var startedAt: String
    var items: [RoutineSessionItemStartPayload]
    var routineName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case routineID = "routine_id"
        case startedAt = "started_at"
        case routineName = "routine_name"
        case items
    }
}

extension RoutineSessionStartPayload {
    init?(snapshot: RoutineSession) {
        guard let routineID = snapshot.routineID else { return nil }
        var rows: [RoutineSessionItemStartPayload] = []
        for item in snapshot.items {
            guard let link = item.routineItemID, let exercise = item.exerciseID else { return nil }
            rows.append(.init(id: item.id, routineItemID: link, exerciseID: exercise,
                              exerciseName: item.exerciseName, targetMode: item.targetMode,
                              sets: item.sets, targetReps: item.targetReps,
                              targetDurationSeconds: item.targetDurationSeconds, notes: item.notes,
                              loadType: item.loadType ?? item.setResults?.values.first?.unit))
        }
        self.init(id: snapshot.id, routineID: routineID, startedAt: snapshot.startedAt,
                  items: rows, routineName: snapshot.routineName)
    }
}

struct RoutineSessionItemStartPayload: Codable, Equatable {
    var id: UUID
    var routineItemID: UUID
    var exerciseID: UUID?
    var exerciseName: String?
    var targetMode: RoutineTargetMode?
    var sets: Int?
    var targetReps: Int?
    var targetDurationSeconds: Int?
    var notes: String?
    var loadType: LoadType?

    enum CodingKeys: String, CodingKey {
        case id
        case routineItemID = "routine_item_id"
        case exerciseID = "exercise_id"
        case exerciseName = "exercise_name"
        case targetMode = "target_mode"
        case sets, notes
        case targetReps = "target_reps"
        case targetDurationSeconds = "target_duration_seconds"
        case loadType = "load_type"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        // Rails maps session item IDs by the literal PostgreSQL UUID string.
        try values.encode(routineItemID.uuidString.lowercased(), forKey: .routineItemID)
        try values.encodeIfPresent(exerciseID, forKey: .exerciseID)
        try values.encodeIfPresent(exerciseName, forKey: .exerciseName)
        try values.encodeIfPresent(targetMode, forKey: .targetMode)
        try values.encodeIfPresent(sets, forKey: .sets)
        try values.encodeIfPresent(targetReps, forKey: .targetReps)
        try values.encodeIfPresent(targetDurationSeconds, forKey: .targetDurationSeconds)
        try values.encodeIfPresent(notes, forKey: .notes)
        try values.encodeIfPresent(loadType, forKey: .loadType)
    }
}

struct RoutineSessionItemUpdatePayload: Codable, Equatable {
    var completed: Bool
    var completedAt: String?
    var lockVersion: Int
    var setResults: [String: RoutineSetResult]?

    enum CodingKeys: String, CodingKey {
        case completed
        case completedAt = "completed_at"
        case setResults = "set_results"
        case lockVersion = "lock_version"
    }
}

struct RoutineSessionCompletionPayload: Codable, Equatable {
    var status: RoutineSessionStatus
    var completedAt: String
    var lockVersion: Int

    enum CodingKeys: String, CodingKey {
        case status
        case completedAt = "completed_at"
        case lockVersion = "lock_version"
    }
}

private struct RoutineListEnvelope: Decodable {
    var routines: [Routine]
    var meta: RoutinePaginationMeta?
}

private struct RoutineSessionListEnvelope: Decodable {
    var routineSessions: [RoutineSession]
    var meta: RoutinePaginationMeta

    enum CodingKeys: String, CodingKey {
        case routineSessions = "routine_sessions"
        case meta
    }
}

private struct RoutinePaginationMeta: Decodable {
    var limit: Int
    var offset: Int
    var total: Int
}

private struct RoutineSessionEnvelope: Decodable {
    var routineSession: RoutineSession

    enum CodingKeys: String, CodingKey {
        case routineSession = "routine_session"
    }
}

private struct RoutineSessionItemEnvelope: Decodable {
    var routineSessionItem: RoutineSessionItem

    enum CodingKeys: String, CodingKey {
        case routineSessionItem = "routine_session_item"
    }
}

private struct RoutineSessionRequestEnvelope<Payload: Encodable>: Encodable {
    var routineSession: Payload

    enum CodingKeys: String, CodingKey {
        case routineSession = "routine_session"
    }
}

private struct RoutineSessionItemRequestEnvelope: Encodable {
    var routineSessionItem: RoutineSessionItemUpdatePayload

    enum CodingKeys: String, CodingKey {
        case routineSessionItem = "routine_session_item"
    }
}
