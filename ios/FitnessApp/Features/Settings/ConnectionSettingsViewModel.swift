import Foundation

@MainActor
final class ConnectionSettingsViewModel: ObservableObject {
    @Published var serverURL = ""
    @Published var email = ""
    @Published var password = ""
    @Published private(set) var hasCredentials = false
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?

    var onCredentialsChange: () -> Void = {}

    private let client: DeviceSessionAPIClient
    private let saveCredentials: (APICredentials) throws -> Void
    private let clearCredentials: () throws -> Void
    private let remember: (SessionUser) -> Void
    private let hasLocalWork: () throws -> Bool
    private var isRefreshing = false
    private var storedCredentials: APICredentials?
    private var boundServer: URL?
    private var owner: SessionUser?

    init(
        client: DeviceSessionAPIClient = .live,
        loadCredentials: () throws -> APICredentials? = APICredentialsStorage.load,
        saveCredentials: @escaping (APICredentials) throws -> Void = APICredentialsStorage.save,
        clearCredentials: @escaping () throws -> Void = APICredentialsStorage.clear,
        rememberedServer: URL? = APICredentialsStorage.rememberedServer,
        rememberedUser: SessionUser? = APICredentialsStorage.rememberedUser,
        remember: @escaping (SessionUser) -> Void = APICredentialsStorage.remember,
        hasLocalWork: @escaping () throws -> Bool = {
            try ActiveWorkoutStore.live.loadActive() != nil ||
                !ActiveWorkoutStore.live.pendingWorkouts().isEmpty ||
                RoutineSessionStartStore.live.load() != nil ||
                RoutineJournalStore.live.load().hasPending ||
                WorkoutConfigurationStore.live.load()?.hasPending == true
        }
    ) {
        self.client = client
        self.saveCredentials = saveCredentials
        self.clearCredentials = clearCredentials
        self.remember = remember
        self.hasLocalWork = hasLocalWork
        boundServer = rememberedServer
        owner = rememberedUser
        email = owner?.emailAddress ?? ""
        serverURL = rememberedServer?.absoluteString ?? ""
        do {
            if let credentials = try loadCredentials() {
                guard let url = APIConfiguration.normalizedServerURL(from: credentials.serverURL.absoluteString) else {
                    errorMessage = "Check the saved server address."
                    return
                }
                boundServer = url
                serverURL = url.absoluteString
                storedCredentials = APICredentials(serverURL: url, secret: credentials.secret)
                hasCredentials = true
            }
        } catch {
            errorMessage = "Couldn’t read your saved sign-in. Unlock this iPhone and try again."
        }
    }

    var canSubmit: Bool {
        !isBusy && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !password.isEmpty && !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func signIn() async {
        guard !isBusy, !hasCredentials else { return }
        errorMessage = nil
        notice = nil
        guard let server = APIConfiguration.normalizedServerURL(from: serverURL) else {
            errorMessage = "Enter an HTTPS server address. HTTP is only available on localhost."
            return
        }
        guard canSubmit else {
            errorMessage = "Enter your email and password."
            return
        }
        if let boundServer, server != boundServer {
            guard owner != nil else {
                errorMessage = "Sign in to the original server first to identify the owner of this journal."
                return
            }
            guard (try? hasLocalWork()) == false else {
                errorMessage = "Finish and sync workouts and routines on the original server before changing servers."
                return
            }
        }

        isBusy = true
        defer { isBusy = false }
        let result: DeviceSessionAPIClient.SignIn
        do {
            result = try await client.signIn(
                server: server,
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
        } catch DeviceSessionAPIClient.Failure.unauthorized {
            password = ""
            errorMessage = "Email or password is incorrect."
            return
        } catch DeviceSessionAPIClient.Failure.rateLimited {
            errorMessage = "Too many attempts. Try again in a minute."
            return
        } catch {
            errorMessage = "Couldn’t sign in. Check the server address and your connection."
            return
        }

        password = ""
        let credentials = result.credentials
        if let owner, owner.id != result.user.id {
            errorMessage = "This journal belongs to a different account. Sign in with the original account."
            try? await client.revoke(credentials)
            return
        }
        do {
            try saveCredentials(credentials)
        } catch {
            errorMessage = "Couldn’t save your sign-in securely. Try again."
            try? await client.revoke(credentials)
            return
        }
        storedCredentials = credentials
        boundServer = server
        serverURL = server.absoluteString
        identify(result.user)
        onCredentialsChange()
        hasCredentials = true
    }

    // Refresh the profile of an existing installation without gating offline training on a request.
    func refreshAccount() async {
        guard let credentials = storedCredentials, !isBusy, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            if case .legacyToken = credentials.secret {
                let login = try await client.exchange(credentials)
                guard credentials == storedCredentials, !isBusy else {
                    try? await client.revoke(login.credentials)
                    return
                }
                guard owner == nil || owner?.id == login.user.id else {
                    disconnect(message: "This account doesn’t match the saved journal.")
                    try? await client.revoke(login.credentials)
                    return
                }
                do {
                    try saveCredentials(login.credentials)
                } catch {
                    disconnect(message: "Couldn’t save your session. Sign in again to resume your journal.")
                    try? await client.revoke(login.credentials)
                    return
                }
                storedCredentials = login.credentials
                identify(login.user)
                return
            }
            let user = try await client.profile(credentials)
            guard credentials == storedCredentials, !isBusy else { return }
            if let owner, owner.id != user.id {
                disconnect(message: "This account doesn’t match the saved journal.")
                return
            }
            identify(user)
        } catch DeviceSessionAPIClient.Failure.unauthorized {
            guard credentials == storedCredentials, !isBusy else { return }
            disconnect(message: "Your session expired. Sign in again to resume your journal.")
        } catch {
            // An unreachable server does not mean this session was revoked.
        }
    }

    func signOut() async {
        guard let credentials = storedCredentials, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        disconnect(message: nil)
        guard !hasCredentials else { return }
        do {
            try await client.revoke(credentials)
        } catch {
            notice = "Signed out on this iPhone. The server couldn’t confirm revocation."
        }
    }

    private func disconnect(message: String?) {
        do {
            try clearCredentials()
        } catch {
            errorMessage = "Couldn’t remove your saved sign-in. Try again."
            return
        }
        DailyCheckIn.shared.signOut()
        HomeWidgetPublisher.clearShared()
        storedCredentials = nil
        password = ""
        errorMessage = nil
        notice = message
        onCredentialsChange()
        hasCredentials = false
    }

    private func identify(_ user: SessionUser) {
        owner = user
        email = user.emailAddress
        remember(user)
    }
}
