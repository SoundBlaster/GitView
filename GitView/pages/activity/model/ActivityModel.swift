import Foundation
import GitHubAPI
import GitHubAuth
import Observation
import ProjectStore
import WorkCache

enum ActivitySource: Hashable {
    case all
    case project(UUID)
    case repository(Int64)
    case unavailable

    init(saved: String) {
        if saved == "all" { self = .all }
        else if saved.hasPrefix("project:"), let id = UUID(uuidString: String(saved.dropFirst(8))) { self = .project(id) }
        else if saved.hasPrefix("repository:"), let id = Int64(saved.dropFirst(11)) { self = .repository(id) }
        else { self = .unavailable }
    }

    var saved: String {
        switch self {
        case .all: "all"
        case .project(let id): "project:\(id.uuidString)"
        case .repository(let id): "repository:\(id)"
        case .unavailable: ""
        }
    }

    func repositoryIDs(in projects: [StoredProject]) -> Set<Int64>? {
        switch self {
        case .all: nil
        case .project(let id): Set(projects.first { $0.id == id }?.repositories.map(\.id) ?? [])
        case .repository(let id): [id]
        case .unavailable: []
        }
    }
}

@MainActor @Observable final class ActivityModel {
    let library: ProjectLibrary
    private let sessionManager: GitHubSessionManager
    private let discovery: GitHubDiscovery
    private let workClient: GitHubWorkClient
    private let openCache: @MainActor () throws -> WorkCache
    private let defaults: UserDefaults
    // The Activity scope uses a separate account-keyed row in the existing cache.
    // Stored Project IDs are always generated UUIDs and cannot take this reserved value.
    private static let cacheID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    private(set) var cache: WorkCache?
    private(set) var archive = ProjectWorkArchive()
    private(set) var repositories: [Int64: String] = [:]
    private(set) var discoveryComplete = false
    private(set) var isLoading = false
    private(set) var warning: String?
    private(set) var hasFinished = false
    private(set) var canContinueLoading = false
    private(set) var forgotten: Set<Int64> = []
    private var attempted: Set<Int64> = []
    private var unavailableRepositoryIDs: Set<Int64> = []
    private var lastRefresh: Date?
    private var loadedCache = false
    private var cacheReadFailed = false
    private var forgetKey: String { "activity.\(library.accountID).forgottenRepositories" }

    init(library: ProjectLibrary, sessionManager: GitHubSessionManager, discovery: GitHubDiscovery, workClient: GitHubWorkClient,
         openCache: @escaping @MainActor () throws -> WorkCache = {
             let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
             let directory = base.appendingPathComponent("GitGrid", isDirectory: true)
             try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
             return try WorkCache(url: directory.appendingPathComponent("WorkCache.sqlite"))
         }, defaults: UserDefaults = .standard) {
        self.library = library
        self.sessionManager = sessionManager
        self.discovery = discovery
        self.workClient = workClient
        self.openCache = openCache
        self.defaults = defaults
    }

    func name(for source: ActivitySource) -> String {
        switch source {
        case .all: "All repositories"
        case .project(let id): library.projects.first { $0.id == id }?.name ?? "Project unavailable"
        case .repository(let id): repositories[id] ?? "Repository unavailable"
        case .unavailable: "Source unavailable"
        }
    }

    func restore() {
        guard !loadedCache else { return }
        loadedCache = true
        forgotten = Set((defaults.array(forKey: forgetKey) as? [NSNumber] ?? []).map(\.int64Value))
        do {
            let cache = try openCache()
            self.cache = cache
            if let snapshot = try cache.load(accountID: library.accountID, projectID: Self.cacheID) {
                archive = try ProjectWorkArchive.decode(snapshot.payload)
            } else {
                archive = try migrateProjectWork(cache)
            }
        } catch {
            cacheReadFailed = true
            warning = "Some saved work could not be read."
        }
        applyRetention()
        for repository in archive.repositories { repositories[repository.id] = repository.name }
        for repository in library.projects.flatMap(\.repositories) where repositories[repository.id] == nil {
            repositories[repository.id] = repository.fullName
        }
    }

    private func migrateProjectWork(_ cache: WorkCache) throws -> ProjectWorkArchive {
        var observations: [Int64: RepositoryWorkObservation] = [:]
        for project in library.projects {
            guard let snapshot = try cache.load(accountID: library.accountID, projectID: project.id) else { continue }
            let saved = try ProjectWorkArchive.decode(snapshot.payload)
            let eligible = Set(project.repositories.map(\.id))
            for observation in saved.repositories where eligible.contains(observation.id) {
                if let previous = observations[observation.id],
                   previous.observedAt ?? .distantPast >= observation.observedAt ?? .distantPast { continue }
                observations[observation.id] = observation
            }
        }
        return ProjectWorkArchive(repositories: observations.values.sorted { $0.id < $1.id })
    }

    func needsInitialFetch(for source: ActivitySource) -> Bool {
        guard let scope = source.repositoryIDs(in: library.projects), !isLoading else { return false }
        let known = Set(archive.repositories.map(\.id))
        return scope.contains { id in
            repositories[id] != nil && !forgotten.contains(id) && !unavailableRepositoryIDs.contains(id) && !known.contains(id)
        }
    }

    func refresh(source: ActivitySource, force: Bool) async {
        restore()
        guard !isLoading else { return }
        guard force || lastRefresh.map({ Date.now.timeIntervalSince($0) >= 900 }) != false else { return }
        isLoading = true
        defer { isLoading = false }
        let account = library.accountID
        do {
            let credential = try await sessionManager.usableSession(for: account)
            let token = credential.accessToken
            let result = try await discovery.load(token: token)
            guard try await sessionManager.isCurrent(accountID: account, accessToken: token) else { return }
            try Task.checkCancellation()
            discoveryComplete = result.isComplete
            var catalog = repositories.filter { id, _ in
                archive.repositories.contains { $0.id == id } || library.projects.contains { $0.repositories.contains { $0.id == id } }
            }
            for repository in result.repositories { catalog[repository.id] = repository.fullName }
            repositories = catalog
            let latestIDs = Set(result.repositories.map(\.id))
            unavailableRepositoryIDs.subtract(latestIDs)
            if result.isComplete { unavailableRepositoryIDs = Set(catalog.keys).subtracting(latestIDs) }
            let scope = source.repositoryIDs(in: library.projects)
            let available = result.repositories.filter {
                !forgotten.contains($0.id) && scope?.contains($0.id) != false
            }
            if available.allSatisfy({ attempted.contains($0.id) }) {
                attempted.subtract(available.map(\.id))
            }
            let pending = available.filter { !attempted.contains($0.id) }
            let known = Dictionary(uniqueKeysWithValues: archive.repositories.map { ($0.id, $0) })
            let prioritized = pending.sorted { lhs, rhs in
                let left = known[lhs.id]
                let right = known[rhs.id]
                if (left == nil) != (right == nil) { return left == nil }
                return (left?.observedAt ?? .distantPast, lhs.id) < (right?.observedAt ?? .distantPast, rhs.id)
            }
            let batch = Array(prioritized.prefix(12))
            let continuations = Dictionary(uniqueKeysWithValues: archive.repositories.compactMap { observation in
                observation.openContinuation.map { (observation.id, $0) }
            })
            let client = workClient
            let service = GitHubProjectRefresh(tracksOpenContinuation: true, continuations: continuations) { token, repository in
                try await client.load(token: token, repositoryID: repository.id, fullName: repository.fullName,
                    nodeID: repository.nodeID, maxRequests: 4, openContinuation: continuations[repository.id])
            }
            let updates = try await service.fetch(token: token, repositories: batch.map {
                RefreshRepository(id: $0.id, fullName: $0.fullName, nodeID: $0.nodeID)
            })
            guard try await sessionManager.isCurrent(accountID: account, accessToken: token) else { return }
            try Task.checkCancellation()
            var issues: [String] = []
            do { try library.reconcile(discovery: result) }
            catch { issues.append("Saved repository metadata could not be updated.") }
            if !result.isComplete { issues.append("GitHub repository discovery is incomplete.") }
            let suspended = Set(library.projects.flatMap(\.repositories).filter { $0.installationAccess?.isSuspended == true }.map(\.id))
            let unavailable = archive.repositories.compactMap { saved -> RepositoryWorkRefresh? in
                guard !latestIDs.contains(saved.id), !forgotten.contains(saved.id) else { return nil }
                if suspended.contains(saved.id) {
                    return .init(id: saved.id, name: saved.name, outcome: .failed("GitHub App access suspended. Showing saved work."))
                }
                if result.isComplete {
                    return .init(id: saved.id, name: saved.name, outcome: .failed("GitHub App did not list this repository. Showing saved work."))
                }
                return nil
            }
            let now = Date.now
            let allowed = Set(repositories.keys).subtracting(forgotten)
            let observations = updates.observations.filter { allowed.contains($0.id) } + unavailable
            archive = archive.applyingPartial(observations, in: allowed, at: now)
            attempted.formUnion(batch.map(\.id))
            canContinueLoading = available.contains { !attempted.contains($0.id) }
            if cacheReadFailed || !save() { issues.append("Updated work could not be saved locally.") }
            warning = issues.isEmpty ? nil : issues.joined(separator: "\n")
            lastRefresh = now
            hasFinished = true
        } catch is CancellationError {
        } catch {
            warning = "Could not update Activity from GitHub. Showing available saved work."
            hasFinished = true
        }
    }

    func erase(repositoryID: Int64) throws {
        let updated = try archive.forgetting(repositoryID: repositoryID)
        guard write(updated) else { throw WorkCacheError.invalidStoredData }
        archive = updated
        forgotten.insert(repositoryID)
        defaults.set(forgotten.sorted(), forKey: forgetKey)
    }

    func resume(repositoryID: Int64) {
        forgotten.remove(repositoryID)
        attempted.remove(repositoryID)
        defaults.set(forgotten.sorted(), forKey: forgetKey)
    }

    func allowsRefresh(for itemID: String) -> Bool {
        guard let source = archive.repositoryObservationsByWorkID[itemID],
              !forgotten.contains(source.id), !unavailableRepositoryIDs.contains(source.id) else { return false }
        return source.refreshProblem?.hasPrefix("GitHub App ") != true
    }

    func persistThreads(_ item: GitHubWorkItem, threads: GitHubReviewThreads, at time: Date) -> Bool {
        guard allowsRefresh(for: item.id), let head = item.headRevision else { return false }
        var updated = archive
        guard updated.updateThreadObservation(itemID: item.id, head: head, threads: threads, at: time),
              write(updated) else { return false }
        archive = updated
        return true
    }

    func persistDetails(_ item: GitHubWorkItem, details: GitHubWorkDetails) -> Bool {
        guard allowsRefresh(for: item.id) else { return false }
        var updated = archive
        guard updated.updateDetails(itemID: item.id, head: item.headRevision, details: details),
              write(updated) else { return false }
        archive = updated
        return true
    }

    private func applyRetention() {
        for id in forgotten {
            if let cleaned = try? archive.forgetting(repositoryID: id) { archive = cleaned }
        }
    }

    private func save() -> Bool { write(archive) }

    private func write(_ updated: ProjectWorkArchive) -> Bool {
        guard let cache, !cacheReadFailed else { return false }
        do {
            let payload = try JSONEncoder().encode(updated)
            if let snapshot = try cache.load(accountID: library.accountID, projectID: Self.cacheID) {
                return try cache.replacePayload(accountID: library.accountID, projectID: Self.cacheID, expected: snapshot, payload: payload)
            }
            return try cache.save(accountID: library.accountID, projectID: Self.cacheID, payload: payload,
                                  observedAt: .now, complete: false)
        } catch { return false }
    }
}
