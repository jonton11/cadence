import Foundation

struct WorkoutTemplateAPIClient {
    private var configuration: APIConfiguration
    var session: URLSession

    static let live = WorkoutTemplateAPIClient(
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

    func listWorkoutTemplates() async throws -> [WorkoutTemplate] {
        var rows: [WorkoutTemplate] = []
        while true {
            let page: WorkoutTemplateListEnvelope = try await request(
                path: "/api/v1/workout_templates", method: "GET", queryItems: [
                    URLQueryItem(name: "status", value: "all"), URLQueryItem(name: "limit", value: "100"),
                    URLQueryItem(name: "offset", value: String(rows.count))
                ])
            rows.append(contentsOf: page.workoutTemplates)
            guard let total = page.meta?.total, rows.count < total else { return rows }
            guard !page.workoutTemplates.isEmpty else { throw WorkoutTemplateAPIError.requestFailed }
        }
    }

    func uploadPlan(_ action: PlanChange.Action) async throws -> [WorkoutTemplate] {
        switch action {
        case .archive(let row, let date):
            let path = "/api/v1/workout_templates/\(row.id)"
            let patch = ArchivePatch(archivedAt: date, lockVersion: row.lock_version)
            let response: WorkoutTemplateEnvelope
            do {
                response = try await request(path: path, method: "PATCH", body: ["workout_template": patch])
            } catch WorkoutTemplateAPIError.rejected(statusCode: 409) {
                response = try await request(path: path, method: "GET")
            }
            guard response.workoutTemplate.id == row.id, (response.workoutTemplate.archivedAt == nil) == (date == nil)
            else { throw WorkoutTemplateAPIError.rejected(statusCode: 409) }
            return [response.workoutTemplate]
        case .save(let edit):
            do {
                let envelope: WorkoutTemplateEnvelope = try await request(
                    path: "/api/v1/workout_templates/offline", method: "POST", body: edit
                )
                guard envelope.workoutTemplate.id == edit.client_id else { throw WorkoutTemplateAPIError.requestFailed }
                return [envelope.workoutTemplate]
            } catch WorkoutTemplateAPIError.rejected(statusCode: 409) {
                let current: WorkoutTemplateEnvelope = try await request(
                    path: "/api/v1/workout_templates/\(edit.client_id)", method: "GET"
                )
                guard edit.matches(current.workoutTemplate) else { throw WorkoutTemplateAPIError.rejected(statusCode: 409) }
                return [current.workoutTemplate]
            }
        case .order(let rows):
            struct Entry: Encodable { var id: String; var lock_version: Int }
            let entries = rows.map { Entry(id: $0.id.uuidString.lowercased(), lock_version: $0.lock_version) }
            do {
                let envelope: WorkoutTemplateListEnvelope = try await request(
                    path: "/api/v1/workout_templates/reorder", method: "PATCH", body: ["workout_templates": entries]
                )
                return envelope.workoutTemplates
            } catch WorkoutTemplateAPIError.rejected(statusCode: 409) {
                let current = try await listWorkoutTemplates().filter { $0.archivedAt == nil }
                guard current.map(\.id) == rows.map(\.id) else { throw WorkoutTemplateAPIError.rejected(statusCode: 409) }
                return current
            }
        }
    }

    func getWorkoutSuggestion() async throws -> WorkoutSuggestion? {
        var request = try configuration.makeRequest(path: "/api/v1/workout_suggestion")
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw WorkoutTemplateAPIError.requestFailed
        }

        if httpResponse.statusCode == 204 {
            return nil
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw WorkoutTemplateAPIError.requestFailed
        }

        let envelope = try JSONDecoder().decode(WorkoutSuggestionEnvelope.self, from: data)
        return envelope.workoutSuggestion
    }

    func createWorkoutTemplate(_ payload: WorkoutTemplatePayload) async throws -> WorkoutTemplate {
        let envelope: WorkoutTemplateEnvelope = try await request(
            path: "/api/v1/workout_templates",
            method: "POST",
            body: WorkoutTemplateRequestEnvelope(workoutTemplate: payload)
        )

        return envelope.workoutTemplate
    }

    func updateWorkoutTemplate(id: UUID, payload: WorkoutTemplatePayload) async throws -> WorkoutTemplate {
        let envelope: WorkoutTemplateEnvelope = try await request(
            path: "/api/v1/workout_templates/\(id.uuidString)",
            method: "PATCH",
            body: WorkoutTemplateRequestEnvelope(workoutTemplate: payload)
        )

        return envelope.workoutTemplate
    }

    func createExerciseOption(
        _ payload: WorkoutTemplateExerciseOptionCreatePayload
    ) async throws -> WorkoutTemplateExerciseOption {
        let envelope: WorkoutTemplateExerciseOptionEnvelope = try await request(
            path: "/api/v1/workout_template_exercise_options",
            method: "POST",
            body: WorkoutTemplateExerciseOptionRequestEnvelope(
                workoutTemplateExerciseOption: payload
            )
        )

        return envelope.workoutTemplateExerciseOption
    }

    private func request<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = [],
        body: Body? = Optional<String>.none
    ) async throws -> Response {
        var request = try configuration.makeRequest(path: path, queryItems: queryItems)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw WorkoutTemplateAPIError.requestFailed
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw WorkoutTemplateAPIError.rejected(statusCode: httpResponse.statusCode)
        }

        return try JSONDecoder().decode(Response.self, from: data)
    }
}

enum WorkoutTemplateAPIError: Error {
    case requestFailed
    case rejected(statusCode: Int)
}

private struct WorkoutTemplateListEnvelope: Decodable {
    var workoutTemplates: [WorkoutTemplate]
    struct Pagination: Decodable { let total: Int }
    var meta: Pagination?

    enum CodingKeys: String, CodingKey {
        case workoutTemplates = "workout_templates"
        case meta
    }
}

private struct WorkoutTemplateEnvelope: Decodable {
    var workoutTemplate: WorkoutTemplate

    enum CodingKeys: String, CodingKey {
        case workoutTemplate = "workout_template"
    }
}

private struct WorkoutSuggestionEnvelope: Decodable {
    var workoutSuggestion: WorkoutSuggestion

    enum CodingKeys: String, CodingKey {
        case workoutSuggestion = "workout_suggestion"
    }
}

private struct WorkoutTemplateRequestEnvelope: Encodable {
    var workoutTemplate: WorkoutTemplatePayload

    enum CodingKeys: String, CodingKey {
        case workoutTemplate = "workout_template"
    }
}

struct WorkoutTemplateExerciseOptionCreatePayload: Codable, Equatable {
    var workoutTemplateSlotID: UUID
    var exerciseID: UUID?
    var exercise: ExercisePayload?
    var startingLoadValue: Double?
    var progressionIncrement: Double?

    enum CodingKeys: String, CodingKey {
        case workoutTemplateSlotID = "workout_template_slot_id"
        case exerciseID = "exercise_id"
        case exercise
        case startingLoadValue = "starting_load_value"
        case progressionIncrement = "progression_increment"
    }
}

private struct WorkoutTemplateExerciseOptionRequestEnvelope: Encodable {
    var workoutTemplateExerciseOption: WorkoutTemplateExerciseOptionCreatePayload

    enum CodingKeys: String, CodingKey {
        case workoutTemplateExerciseOption = "workout_template_exercise_option"
    }
}

private struct WorkoutTemplateExerciseOptionEnvelope: Decodable {
    var workoutTemplateExerciseOption: WorkoutTemplateExerciseOption

    enum CodingKeys: String, CodingKey {
        case workoutTemplateExerciseOption = "workout_template_exercise_option"
    }
}
