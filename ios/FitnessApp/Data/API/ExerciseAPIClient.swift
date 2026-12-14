import Foundation

struct ExerciseAPIClient {
    private var configuration: APIConfiguration
    var session: URLSession

    static let live = ExerciseAPIClient(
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

    func listExercises() async throws -> [Exercise] {
        var exercises: [Exercise] = []
        while true {
            let page: ExerciseListEnvelope = try await request(
                path: "/api/v1/exercises",
                method: "GET",
                queryItems: [
                    URLQueryItem(name: "limit", value: "100"),
                    URLQueryItem(name: "offset", value: String(exercises.count))
                ]
            )
            exercises.append(contentsOf: page.exercises)
            guard let total = page.meta?.total, exercises.count < total else { return exercises }
            guard !page.exercises.isEmpty else { throw ExerciseAPIError.requestFailed }
        }
    }

    func createExercise(_ payload: ExercisePayload) async throws -> Exercise {
        let envelope: ExerciseEnvelope = try await request(
            path: "/api/v1/exercises",
            method: "POST",
            body: ExerciseRequestEnvelope(exercise: payload)
        )

        return envelope.exercise
    }

    func updateExercise(id: UUID, payload: ExercisePayload) async throws -> Exercise {
        let envelope: ExerciseEnvelope = try await request(
            path: "/api/v1/exercises/\(id.uuidString)",
            method: "PATCH",
            body: ExerciseRequestEnvelope(exercise: payload)
        )

        return envelope.exercise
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

        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw ExerciseAPIError.requestFailed
        }

        return try JSONDecoder().decode(Response.self, from: data)
    }
}

enum ExerciseAPIError: Error {
    case requestFailed
}

private struct ExerciseListEnvelope: Decodable {
    var exercises: [Exercise]
    var meta: Pagination?

    struct Pagination: Decodable {
        var total: Int
    }
}

private struct ExerciseEnvelope: Decodable {
    var exercise: Exercise
}

private struct ExerciseRequestEnvelope: Encodable {
    var exercise: ExercisePayload
}
