import AuthenticationServices
import GitHubAuth
import GitHubAPI
import OSLog
import SwiftUI

struct ConnectionPage: View {
    @Environment(\.webAuthenticationSession) private var webSession
    @State private var isConnecting = false
    @State private var status: String?
    @State private var identity: GitHubIdentity?
    @State private var credential: SavedGitHubCredential?
    @State private var library: ProjectLibrary?
    @State private var sessionManager: GitHubSessionManager?
    @State private var initialRestoreStarted = false
    @State private var activity: ActivityModel?
    @State private var showAccount = false

    private let redirectURI = URL(string: "gitview://oauth/callback")!
    private let store: KeychainCredentialStore
    private let discovery: GitHubDiscovery
    private let workClient: GitHubWorkClient
    private let activityLoader: (@MainActor (ProjectLibrary, GitHubSessionManager) -> ActivityModel)?
    private let injectedSessionManager: GitHubSessionManager?
    private let libraryLoader: @MainActor (Int64) throws -> ProjectLibrary

    init(store: KeychainCredentialStore = KeychainCredentialStore(service: "ru.egormerkushev.gitview.github", account: "current"),
         sessionManager: GitHubSessionManager? = nil,
         discovery: GitHubDiscovery = GitHubDiscovery(), workClient: GitHubWorkClient = GitHubWorkClient(),
         activityLoader: (@MainActor (ProjectLibrary, GitHubSessionManager) -> ActivityModel)? = nil,
         libraryLoader: @escaping @MainActor (Int64) throws -> ProjectLibrary = { try ProjectLibrary.open(accountID: $0) }) {
        self.store = store
        self.discovery = discovery
        self.workClient = workClient
        self.activityLoader = activityLoader
        self.injectedSessionManager = sessionManager
        self.libraryLoader = libraryLoader
    }

    var body: some View {
        NavigationStack {
            Group {
                if let activity, let sessionManager {
                    ProjectWorkPage(activity: activity, sessionManager: sessionManager, workClient: workClient, discovery: discovery)
                        .id(activity.library.accountID)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Account", systemImage: "person.crop.circle") { showAccount = true }
                                    .accessibilityIdentifier("activity.account")
                            }
                        }
                } else {
                    accountContent
                }
            }
            .sheet(isPresented: $showAccount) {
                NavigationStack {
                    accountContent
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showAccount = false } } }
                }
            }
            .task {
                guard !initialRestoreStarted else { return }
                initialRestoreStarted = true
                await restoreSession()
            }
        }
    }

    private var accountContent: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle)
            Text("GitGrid")
                .font(.largeTitle.bold())
            if let identity {
                Text("Connected as \(identity.login)")
            } else {
                Text("Connect GitHub to see your repository activity.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Connect GitHub") {
                Task { await connect() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isConnecting)
            if let credential, let sessionManager {
                if let expiry = credential.accessTokenExpiresAt, expiry <= .now {
                    Text("Saved session expired. Reconnect or retry to refresh access.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Retry session refresh") { Task { await restoreSession() } }
                        .disabled(isConnecting)
                } else {
                    NavigationLink("Browse repositories") {
                        RepositoryDiscoveryPage(sessionManager: sessionManager, accountID: credential.identity.id, account: credential.identity.login, library: library,
                            discovery: discovery, workClient: workClient, offersProjectWork: false)
                    }
                }
                Button("Disconnect GitHub on this device", role: .destructive) {
                    Task { await disconnect() }
                }
                .disabled(isConnecting)
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--gitgrid-ui-test-legacy-demo-grid") {
                NavigationLink("View demo") {
                    TodayPage(items: DemoWork.items())
                }
            }
            #endif
        }
        .padding()
    }

    @MainActor private func disconnect() async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            if let sessionManager {
                try await sessionManager.disconnect { try store.remove() }
            } else {
                try store.remove()
            }
            credential = nil
            identity = nil
            library = nil
            activity = nil
            showAccount = false
            sessionManager = nil
            status = "Disconnected on this device. Saved projects remain on this device."
        } catch {
            status = "Could not remove the saved GitHub session."
        }
    }

    @MainActor private func restoreSession() async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            credential = try store.load()
            guard let saved = credential else { return }
            identity = saved.identity
            if sessionManager == nil { sessionManager = makeSessionManager() }
            if activity?.library.accountID != saved.identity.id { openLibrary(accountID: saved.identity.id) }
            guard let expiry = saved.accessTokenExpiresAt, expiry <= .now else { return }
            guard let sessionManager else { return }
            do {
                credential = try await sessionManager.usableSession(for: saved.identity.id)
            } catch is CancellationError {
            } catch {
                status = "Could not refresh the GitHub session. Saved projects remain available."
            }
        } catch let CredentialStoreError.keychain(code) {
            Logger(subsystem: "ru.egormerkushev.gitview", category: "credentials").error("Keychain read failed with status \(code, privacy: .public)")
            status = "Could not read the saved session."
        } catch { status = "Could not read the saved session." }
    }

    private func makeSessionManager() -> GitHubSessionManager {
        injectedSessionManager ?? GitHubSessionRuntime.manager
    }

    @MainActor private func openLibrary(accountID: Int64) {
        do {
            let loaded = try libraryLoader(accountID)
            library = loaded
            if let sessionManager {
                activity = activityLoader?(loaded, sessionManager) ??
                    ActivityModel(library: loaded, sessionManager: sessionManager, discovery: discovery, workClient: workClient)
            }
            status = nil
        } catch {
            library = nil
            activity = nil
            status = "Could not open saved projects."
        }
    }

    @MainActor private func connect() async {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GitHubClientID") as? String,
              let secret = Bundle.main.object(forInfoDictionaryKey: "GitHubClientSecret") as? String,
              !id.isEmpty, !secret.isEmpty, !id.contains("$("), !secret.contains("$(") else {
            status = "GitHub App is not configured yet."
            return
        }
        isConnecting = true
        status = nil
        defer { isConnecting = false }
        do {
            let attempt = try OAuthAttempt.make(clientID: id, redirectURI: redirectURI)
            let coordinator = GitHubConnectionService(identityClient: GitHubIdentityClient()) { identity, token in
                try store.save(identity: identity, token: token)
            }
            let attemptID = await coordinator.begin()
            do {
                let callback = try await webSession.authenticate(using: attempt.authorizationURL, callback: .customScheme("gitview"), additionalHeaderFields: [:])
                let code = try attempt.receiveCallback(callback)
                let token = try await OAuthClient(clientID: id, clientSecret: secret, redirectURI: redirectURI).exchange(code)
                identity = try await coordinator.confirm(token, attempt: attemptID)
                sessionManager = makeSessionManager()
                do {
                    credential = try store.load()
                    if let credential {
                        openLibrary(accountID: credential.identity.id)
                        if activity != nil { showAccount = false }
                    }
                    else { status = "Connected, but the saved session could not be found." }
                } catch {
                    status = "Connected, but the saved session could not be read."
                }
            } catch {
                await coordinator.cancel(attemptID)
                throw error
            }
        } catch is CancellationError {
            status = nil
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            status = nil
        } catch {
            status = "Could not complete GitHub connection. Please try again."
        }
    }
}
