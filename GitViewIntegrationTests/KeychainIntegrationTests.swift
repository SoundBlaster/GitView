import Foundation
import BackgroundTasks
import GitHubAuth
import GitHubAPI
import ProjectStore
import Security
import WorkCache
import XCTest
@testable import GitView

extension ProjectRefreshPersistenceTests {
    func testActivityProjectionUsesOnlySupportedEventsAndRetainsIdentity() throws {
        let json = #"[{"id":"P1","number":7,"title":"Example","url":"https://github.com/test/one/pull/7","state":"MERGED","updatedAt":120,"closedAt":110,"mergedAt":110,"isDraft":false,"kind":"pullRequest"},{"id":"I1","number":9,"title":"Open item","url":"https://github.com/test/one/issues/9","state":"OPEN","updatedAt":120,"isDraft":false,"kind":"issue"},{"id":"I2","number":10,"title":"Closed item","url":"https://github.com/test/one/issues/10","state":"CLOSED","updatedAt":120,"closedAt":115,"isDraft":false,"kind":"issue"}]"#
        let items = try JSONDecoder().decode([GitHubWorkItem].self, from: Data(json.utf8))
        let archive = ProjectWorkArchive().applying([
            .init(id: 1, name: "test/one", outcome: .received(items + [items[0]], complete: true))
        ], at: Date(timeIntervalSinceReferenceDate: 200))
        let events = CalendarActivityProjection.events(in: archive, matching: { _ in true }, now: Date(timeIntervalSinceReferenceDate: 200))
        XCTAssertEqual(events.map(\.workID), ["P1", "I2"])
        XCTAssertEqual(events.map(\.action), ["Merged", "Closed"])
        XCTAssertEqual(events.map(\.repository), ["test/one", "test/one"])
        let filtered = CalendarActivityProjection.events(in: archive, matching: { $0.kind == .issue }, now: Date(timeIntervalSinceReferenceDate: 200))
        XCTAssertEqual(filtered.map(\.workID), ["I2"])
        let earlier = CalendarActivityProjection.events(in: archive, matching: { _ in true }, now: Date(timeIntervalSinceReferenceDate: 112))
        XCTAssertEqual(earlier.map(\.workID), ["P1"])
    }
}

private actor BackgroundTokenRefreshCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
private enum BackgroundPreparationTestError: Error { case rejected }

@MainActor final class ProjectRefreshPersistenceTests: XCTestCase {
    func testBackgroundRunRecordKeepsOnlyLatestInvocation() throws {
        let suite = "gitgrid.background.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = BackgroundRunRecorder(defaults: defaults)
        let start = Date(timeIntervalSince1970: 1_000)
        let older = recorder.start(at: start)
        let newer = recorder.start(at: start.addingTimeInterval(1))
        recorder.finish(older, result: .savedBatch, at: start.addingTimeInterval(2))
        var record = try XCTUnwrap(defaults.dictionary(forKey: BackgroundRunRecorder.key))
        XCTAssertEqual(record["id"] as? String, newer.uuidString)
        XCTAssertEqual(record["result"] as? String, "running")
        XCTAssertNil(record["finished"])
        recorder.finish(newer, result: .failed, at: start.addingTimeInterval(3))
        record = try XCTUnwrap(defaults.dictionary(forKey: BackgroundRunRecorder.key))
        XCTAssertEqual(Set(record.keys), ["id", "started", "finished", "result"])
        XCTAssertEqual(record["result"] as? String, "failed")
        XCTAssertEqual(record["started"] as? Date, start.addingTimeInterval(1))
        XCTAssertEqual(record["finished"] as? Date, start.addingTimeInterval(3))
        let batch = recorder.start(at: start.addingTimeInterval(4))
        recorder.finish(batch, result: .savedBatch, batch: .partial, at: start.addingTimeInterval(5))
        record = try XCTUnwrap(defaults.dictionary(forKey: BackgroundRunRecorder.key))
        XCTAssertEqual(Set(record.keys), ["id", "started", "finished", "result", "batch"])
        XCTAssertEqual(record["result"] as? String, "savedBatch")
        XCTAssertEqual(record["batch"] as? String, "partial")
    }
    func testBackgroundRunQualityDistinguishesFailuresFromObservedData() {
        let good = RepositoryWorkRefresh(id: 1, name: "a/b", outcome: .received([], complete: true))
        let partial = RepositoryWorkRefresh(id: 2, name: "a/c", outcome: .received([], complete: false))
        let failed = RepositoryWorkRefresh(id: 3, name: "a/d", outcome: .failed("offline"))
        let failedPage = RepositoryWorkRefresh(id: 4, name: "a/e", outcome: .received([], complete: true), refreshProblem: "later page failed")
        XCTAssertEqual(BackgroundRunRecorder.quality(of: [good]), .complete)
        XCTAssertEqual(BackgroundRunRecorder.quality(of: [good, partial]), .partial)
        XCTAssertEqual(BackgroundRunRecorder.quality(of: [good, failed]), .partial)
        XCTAssertEqual(BackgroundRunRecorder.quality(of: [failedPage]), .partial)
        XCTAssertEqual(BackgroundRunRecorder.quality(of: [failed]), .failed)
        XCTAssertEqual(BackgroundRunRecorder.quality(of: []), .failed)
    }
    func testBackgroundAndForegroundShareExpiredSessionRotation() async throws {
        let store = KeychainCredentialStore(service: "gitgrid.integration.\(UUID().uuidString)", account: "test")
        defer { try? store.remove() }
        let identity = GitHubIdentity(id: 1, login: "fixture")
        try store.save(identity: identity, token: OAuthToken(accessToken: "expired", refreshToken: "refresh", expiresIn: 60, refreshTokenExpiresIn: 20_000), now: Date().addingTimeInterval(-3_600))
        let counter = BackgroundTokenRefreshCounter()
        let manager = GitHubSessionManager(load: { try store.load() }, save: { try store.save(identity: $0, token: $1, now: $2) }, refresh: { _ in
            await counter.record()
            try await Task.sleep(for: .milliseconds(50))
            return OAuthToken(accessToken: "rotated", refreshToken: "rotated-refresh", expiresIn: 3_600, refreshTokenExpiresIn: 20_000)
        })
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Project", repository: .init(id: 1, fullName: "owner/repo", isPrivate: false))
        let project = try XCTUnwrap(library.projects.first)
        var fetchedToken: String?
        var saved = false
        let coordinator = BackgroundRefreshCoordinator(session: {
            try store.load().map { .init(accountID: $0.identity.id, token: $0.accessToken, expiresAt: $0.accessTokenExpiresAt) }
        }, projects: { _ in [project] }, fetch: { token, _, repositories in
            fetchedToken = token
            return repositories.map { .init(id: $0.id, name: $0.fullName, outcome: .received([], complete: true)) }
        }, save: { _, _ in saved = true }, prepare: { account in _ = try await manager.usableSession(for: account) })
        async let foreground = manager.usableSession(for: 1)
        async let background = coordinator.run(after: nil)
        let (foregroundResult, backgroundResult) = try await (foreground, background)
        XCTAssertEqual(foregroundResult.accessToken, "rotated")
        XCTAssertEqual(backgroundResult, .updated(project.id, lastRepository: 1))
        XCTAssertEqual(fetchedToken, "rotated")
        XCTAssertTrue(saved)
        let rotations = await counter.count
        XCTAssertEqual(rotations, 1)
    }

    func testBackgroundDoesNotFetchOrSaveWhenSessionPreparationFails() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Project", repository: .init(id: 1, fullName: "owner/repo", isPrivate: false))
        var fetched = false
        var saved = false
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "expired", expiresAt: .distantPast) },
            projects: { _ in library.projects }, fetch: { _, _, _ in fetched = true; return [] },
            save: { _, _ in saved = true }, prepare: { _ in throw BackgroundPreparationTestError.rejected })
        do {
            _ = try await coordinator.run(after: nil)
            XCTFail("Expected session preparation failure")
        } catch BackgroundPreparationTestError.rejected { }
        XCTAssertFalse(fetched)
        XCTAssertFalse(saved)
    }

    func testBackgroundCancellationAfterPreparationDoesNotFetch() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Project", repository: .init(id: 1, fullName: "owner/repo", isPrivate: false))
        var fetched = false
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "valid", expiresAt: nil) },
            projects: { _ in library.projects }, fetch: { _, _, _ in fetched = true; return [] },
            save: { _, _ in XCTFail("Cancelled refresh must not save") },
            prepare: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        let task = Task { try await coordinator.run(after: nil) }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError { }
        XCTAssertFalse(fetched)
    }

    func testBackgroundSkipsPreparationWhenNoProjectCanSynchronize() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Project", repository: .init(id: 1, fullName: "owner/repo", isPrivate: false))
        let project = try XCTUnwrap(library.projects.first)
        try library.setSyncPaused(true, repositoryID: 1, projectID: project.id)
        var prepared = false
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "expired", expiresAt: .distantPast) },
            projects: { _ in library.projects }, fetch: { _, _, _ in XCTFail("Paused projects must not fetch"); return [] },
            save: { _, _ in XCTFail("Paused projects must not save") }, prepare: { _ in prepared = true })
        let result = try await coordinator.run(after: nil)
        XCTAssertEqual(result, .unavailable)
        XCTAssertFalse(prepared)
    }

    func testBackgroundStopsIfAccountChangesDuringPreparation() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Project", repository: .init(id: 1, fullName: "owner/repo", isPrivate: true))
        var session: BackgroundRefreshSession? = .init(accountID: 1, token: "old", expiresAt: .distantPast)
        var fetched = false
        let coordinator = BackgroundRefreshCoordinator(session: { session }, projects: { _ in library.projects },
            fetch: { _, _, _ in fetched = true; return [] }, save: { _, _ in XCTFail("Changed account must not save") },
            prepare: { account in
                XCTAssertEqual(account, 1)
                session = .init(accountID: 2, token: "new", expiresAt: nil)
            })
        let result = try await coordinator.run(after: nil)
        XCTAssertEqual(result, .superseded)
        XCTAssertFalse(fetched)
    }
    func testHistorySurvivesSQLiteReopenAndAdvancesAfterRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite")
        let projectID = UUID(), initialTime = Date(timeIntervalSince1970: 1_000), recoveryTime = Date(timeIntervalSince1970: 2_000)
        func issue(_ id: String) throws -> GitHubWorkItem {
            let json = #"{"id":"\#(id)","number":1,"title":"work","url":"https://github.com/a/b/issues/1","state":"OPEN","updatedAt":0,"isDraft":false,"kind":"issue"}"#
            return try JSONDecoder().decode(GitHubWorkItem.self, from: Data(json.utf8))
        }
        do {
            let cache = try WorkCache(url: url)
            let initial = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: projectID,
                observations: [.init(id: 42, name: "a/b", outcome: .received([try issue("old")], complete: true), observedAt: initialTime)],
                fallback: nil, at: initialTime, scope: [42])
            XCTAssertTrue(initial.saved && initial.complete)
            let failed = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: projectID,
                observations: [.init(id: 42, name: "a/b", outcome: .failed("Offline"))],
                fallback: nil, at: initialTime.addingTimeInterval(10), scope: [42])
            XCTAssertTrue(failed.saved)
            XCTAssertFalse(failed.complete)
        }
        do {
            let cache = try WorkCache(url: url)
            let snapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: projectID))
            let archive = try ProjectWorkArchive.decode(snapshot.payload)
            let history = try XCTUnwrap(archive.lastCompleteHistory(for: [42]))
            XCTAssertEqual(history.items.map(\.id), ["old"])
            XCTAssertEqual(history.observedThrough, initialTime)
            XCTAssertEqual(archive.repositories.first?.refreshProblem, "Offline")
            let recovered = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: projectID,
                observations: [.init(id: 42, name: "a/b", outcome: .received([try issue("new")], complete: true), observedAt: recoveryTime)],
                fallback: nil, at: recoveryTime, scope: [42])
            XCTAssertTrue(recovered.saved && recovered.complete)
        }
        let reopened = try WorkCache(url: url)
        let archive = try ProjectWorkArchive.decode(XCTUnwrap(reopened.load(accountID: 1, projectID: projectID)).payload)
        XCTAssertEqual(archive.lastCompleteHistory(for: [42])?.items.map(\.id), ["new"])
        XCTAssertEqual(archive.lastCompleteHistory(for: [42])?.observedThrough, recoveryTime)
        XCTAssertNil(archive.repositories.first?.refreshProblem)
    }
    func testBackgroundContinuationLookupRespectsProjectMembership() throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        let first = RepositoryReference(id: 1, fullName: "owner/one", isPrivate: true)
        let second = RepositoryReference(id: 2, fullName: "owner/two", isPrivate: true)
        try library.create(name: "Test", repository: first)
        let id = try XCTUnwrap(library.projects.first?.id)
        try library.add(repository: second, to: id)
        let cursor = try XCTUnwrap(GitHubOpenContinuation(issueAfter: nil, pullAfter: "saved"))
        let archive = ProjectWorkArchive().applying([
            .init(id: 1, name: first.fullName, outcome: .received([], complete: false), continuationUpdate: .replace(cursor)),
            .init(id: 2, name: second.fullName, outcome: .received([], complete: false))
        ], at: .now).restricting(to: [2])
        let cache = try WorkCache(inMemory: true)
        try cache.save(accountID: 1, projectID: id, payload: JSONEncoder().encode(archive), observedAt: .now, complete: false)
        XCTAssertEqual(try ProjectRefreshPersistence.continuations(cache: cache, project: XCTUnwrap(library.projects.first))[1], cursor)
        try library.remove(repositoryID: 1, from: id)
        XCTAssertNil(try ProjectRefreshPersistence.continuations(cache: cache, project: XCTUnwrap(library.projects.first))[1])
        try library.add(repository: first, to: id)
        XCTAssertEqual(try ProjectRefreshPersistence.continuations(cache: cache, project: XCTUnwrap(library.projects.first))[1], cursor)
    }
    func testOpenPageProgressIsSavedPerProjectWithoutClaimingCompleteCoverage() throws {
        let cache = try WorkCache(inMemory: true)
        let project = UUID(), other = UUID()
        let cursor = try XCTUnwrap(GitHubOpenContinuation(issueAfter: "next-issues", pullAfter: nil))
        let result = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: project,
            observations: [.init(id: 42, name: "owner/repo", outcome: .received([], complete: false),
                                 continuationUpdate: .replace(cursor))], fallback: nil, at: .now, scope: [42])
        XCTAssertTrue(result.saved)
        XCTAssertFalse(result.complete)
        let snapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: project))
        XCTAssertFalse(snapshot.complete)
        XCTAssertEqual(try ProjectWorkArchive.decode(snapshot.payload).repositories.first?.openContinuation, cursor)
        XCTAssertNil(try cache.load(accountID: 1, projectID: other))
    }
    func testEraseSavedWorkIsScopedToOneProjectAndPausesSync() throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        let repository = RepositoryReference(id: 1, fullName: "owner/repo", isPrivate: true)
        try library.create(name: "First", repository: repository)
        try library.create(name: "Second", repository: repository)
        let first = try XCTUnwrap(library.projects.first { $0.name == "First" })
        let second = try XCTUnwrap(library.projects.first { $0.name == "Second" })
        let cache = try WorkCache(inMemory: true)
        let json = #"{"id":"I1","number":1,"title":"saved","url":"https://github.com/a/b/issues/1","state":"OPEN","updatedAt":0,"isDraft":false,"kind":"issue"}"#
        let item = try JSONDecoder().decode(GitHubWorkItem.self, from: Data(json.utf8))
        let archive = ProjectWorkArchive().applying([.init(id: 1, name: "owner/repo", outcome: .received([item], complete: true))], at: .now)
        for project in [first, second] { try cache.save(accountID: 1, projectID: project.id, payload: JSONEncoder().encode(archive), observedAt: .now, complete: true) }
        try library.eraseSavedWork(repositoryID: 1, from: first.id, cache: cache)
        let firstSnapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: first.id))
        let secondSnapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: second.id))
        XCTAssertTrue(try ProjectWorkArchive.decode(firstSnapshot.payload).items.isEmpty)
        XCTAssertNil(try ProjectWorkArchive.decode(firstSnapshot.payload).lastCompleteHistory(for: [1]))
        XCTAssertEqual(try ProjectWorkArchive.decode(secondSnapshot.payload).items.count, 1)
        XCTAssertEqual(try ProjectWorkArchive.decode(secondSnapshot.payload).lastCompleteHistory(for: [1])?.items.count, 1)
        XCTAssertTrue(try XCTUnwrap(library.projects.first { $0.id == first.id }?.repositories.first).syncPaused)
        XCTAssertFalse(try XCTUnwrap(library.projects.first { $0.id == second.id }?.repositories.first).syncPaused)
        try library.setSyncPaused(false, repositoryID: 1, projectID: first.id)
        XCTAssertFalse(try XCTUnwrap(library.projects.first { $0.id == first.id }?.repositories.first).syncPaused)
        XCTAssertTrue(try ProjectWorkArchive.decode(XCTUnwrap(cache.load(accountID: 1, projectID: first.id)).payload).items.isEmpty)
    }

    func testEraseDoesNotPauseOrDiscardUnattributedData() throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: .init(id: 1, fullName: "owner/repo", isPrivate: true))
        let project = try XCTUnwrap(library.projects.first)
        let cache = try WorkCache(inMemory: true)
        let json = #"[{"id":"I1","number":1,"title":"saved","url":"https://github.com/a/b/issues/1","state":"OPEN","updatedAt":0,"isDraft":false,"kind":"issue"}]"#
        try cache.save(accountID: 1, projectID: project.id, payload: Data(json.utf8), observedAt: .now, complete: false)
        XCTAssertThrowsError(try library.eraseSavedWork(repositoryID: 1, from: project.id, cache: cache))
        XCTAssertFalse(try XCTUnwrap(library.projects.first?.repositories.first).syncPaused)
        XCTAssertEqual(try cache.load(accountID: 1, projectID: project.id)?.payload, Data(json.utf8))
    }
    func testOverviewRefreshReusesRepositoryAcrossProjects() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        let repo = RepositoryReference(id: 1, fullName: "owner/repo", isPrivate: false)
        try library.create(name: "First", repository: repo)
        try library.create(name: "Second", repository: repo)
        var fetched: [Int64] = []
        var saved: [UUID] = []
        let coordinator = ForegroundOverviewRefreshCoordinator(
            projects: { library.projects }, isCurrent: { true }, needsRefresh: { _ in true },
            fetch: { repository in
                fetched.append(repository.id)
                return .init(id: repository.id, name: repository.fullName, outcome: .received([], complete: true))
            }, save: { project, _ in saved.append(project.id) })
        try await coordinator.run()
        XCTAssertEqual(fetched, [1])
        XCTAssertEqual(Set(saved), Set(library.projects.map(\.id)))
    }

    func testOverviewRefreshDoesNotSaveAfterAccountChange() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: RepositoryReference(id: 1, fullName: "owner/repo", isPrivate: true))
        var current = true
        var saved = false
        let coordinator = ForegroundOverviewRefreshCoordinator(
            projects: { library.projects }, isCurrent: { current }, needsRefresh: { _ in true },
            fetch: { repository in
                current = false
                return .init(id: repository.id, name: repository.fullName, outcome: .received([], complete: true))
            }, save: { _, _ in saved = true })
        try await coordinator.run()
        XCTAssertFalse(saved)
    }

    func testOverviewRefreshDoesNotSaveForChangedMembership() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: RepositoryReference(id: 1, fullName: "owner/one", isPrivate: false))
        let id = try XCTUnwrap(library.projects.first?.id)
        var saved = false
        let coordinator = ForegroundOverviewRefreshCoordinator(
            projects: { library.projects }, isCurrent: { true }, needsRefresh: { _ in true },
            fetch: { repository in
                try library.add(repository: RepositoryReference(id: 2, fullName: "owner/two", isPrivate: false), to: id)
                return .init(id: repository.id, name: repository.fullName, outcome: .received([], complete: true))
            }, save: { _, _ in saved = true })
        try await coordinator.run()
        XCTAssertFalse(saved)
    }

    func testOverviewRefreshSkipsPausedRepository() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: .init(id: 1, fullName: "owner/one", isPrivate: true))
        let id = try XCTUnwrap(library.projects.first?.id)
        try library.add(repository: .init(id: 2, fullName: "owner/two", isPrivate: false), to: id)
        try library.setSyncPaused(true, repositoryID: 1, projectID: id)
        var fetched: [Int64] = []
        let coordinator = ForegroundOverviewRefreshCoordinator(projects: { library.projects }, isCurrent: { true }, needsRefresh: { _ in true },
            fetch: { repository in
                fetched.append(repository.id)
                return .init(id: repository.id, name: repository.fullName, outcome: .received([], complete: true))
            }, save: { _, _ in })
        try await coordinator.run()
        XCTAssertEqual(fetched, [2])
    }

    func testOverviewRefreshDoesNotSaveAfterPauseDuringFetch() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: .init(id: 1, fullName: "owner/one", isPrivate: true))
        let id = try XCTUnwrap(library.projects.first?.id)
        var saved = false
        let coordinator = ForegroundOverviewRefreshCoordinator(projects: { library.projects }, isCurrent: { true }, needsRefresh: { _ in true },
            fetch: { repository in
                try library.setSyncPaused(true, repositoryID: repository.id, projectID: id)
                return .init(id: repository.id, name: repository.fullName, outcome: .received([], complete: true))
            }, save: { _, _ in saved = true })
        try await coordinator.run()
        XCTAssertFalse(saved)
    }

    func testBackgroundRefreshSkipsPausedRepository() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "First", repository: .init(id: 1, fullName: "owner/one", isPrivate: true))
        let id = try XCTUnwrap(library.projects.first?.id)
        try library.add(repository: .init(id: 2, fullName: "owner/two", isPrivate: false), to: id)
        try library.setSyncPaused(true, repositoryID: 1, projectID: id)
        var fetched: [Int64] = []
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "token", expiresAt: nil) },
            projects: { _ in library.projects }, fetch: { _, _, repositories in
                fetched = repositories.map(\.id)
                return repositories.map { .init(id: $0.id, name: $0.fullName, outcome: .received([], complete: true)) }
            }, save: { _, _ in })
        let outcome = try await coordinator.run(after: nil)
        XCTAssertEqual(fetched, [2])
        XCTAssertEqual(outcome, .updated(id, lastRepository: 2))
    }
    func testBackgroundRefreshConfiguration() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        XCTAssertTrue(modes.contains("fetch"))
        XCTAssertTrue(identifiers.contains(BackgroundRefreshRuntime.identifier))
    }

    func testBackgroundRefreshRequestIsRegistered() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("BGTaskScheduler is unavailable on Simulator; verify registration on a device.")
        #else
        let identifier = BackgroundRefreshRuntime.identifier
        func pending() async -> Bool {
            await withCheckedContinuation { continuation in
                BGTaskScheduler.shared.getPendingTaskRequests { requests in
                    continuation.resume(returning: requests.contains { $0.identifier == identifier })
                }
            }
        }
        if await pending() { return }
        do { try BGTaskScheduler.shared.submit(BGAppRefreshTaskRequest(identifier: identifier)) }
        catch { XCTFail("Could not schedule background refresh: \(error)"); return }
        defer { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        let isPending = await pending()
        XCTAssertTrue(isPending)
        #endif
    }

    func testBoundedRefreshKeepsUnvisitedRepositoryAndProjectTimestamp() throws {
        let cache = try WorkCache(inMemory: true)
        let projectID = UUID()
        let time = Date(timeIntervalSince1970: 1_000)
        let original = ProjectWorkArchive().applying([
            .init(id: 1, name: "owner/one", outcome: .received([], complete: true), observedAt: time),
            .init(id: 2, name: "owner/two", outcome: .received([], complete: true), observedAt: time)
        ], at: time)
        try cache.save(accountID: 1, projectID: projectID, payload: JSONEncoder().encode(original), observedAt: time, complete: true)
        let result = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: projectID,
            observations: [.init(id: 1, name: "owner/one", outcome: .received([], complete: true), observedAt: time.addingTimeInterval(10))],
            fallback: nil, at: time.addingTimeInterval(10), scope: [1, 2])
        XCTAssertTrue(result.saved)
        XCTAssertFalse(result.complete)
        let stored = try XCTUnwrap(cache.load(accountID: 1, projectID: projectID))
        XCTAssertEqual(stored.observedAt, time)
        let archive = try ProjectWorkArchive.decode(stored.payload)
        XCTAssertEqual(archive.repositories.first(where: { $0.id == 1 })?.observedAt, time.addingTimeInterval(10))
        XCTAssertEqual(archive.repositories.first(where: { $0.id == 2 })?.observedAt, time)
    }

    func testBackgroundRefreshRotatesRepositoryBatches() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Test", repository: RepositoryReference(id: 1, fullName: "owner/one", isPrivate: false))
        let id = try XCTUnwrap(library.projects.first?.id)
        for index in 2...4 { try library.add(repository: RepositoryReference(id: Int64(index), fullName: "owner/\(index)", isPrivate: false), to: id) }
        let project = try XCTUnwrap(library.projects.first)
        var fetched: [[Int64]] = []
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "token", expiresAt: nil) },
            projects: { _ in [project] }, fetch: { _, _, repositories in
                fetched.append(repositories.map(\.id))
                return repositories.map { .init(id: $0.id, name: $0.fullName, outcome: .received([], complete: true)) }
            }, save: { _, _ in })
        let first = try await coordinator.run(after: nil)
        let second = try await coordinator.run(after: nil, repositoryAfter: { _ in 3 })
        XCTAssertEqual(first, .updated(id, lastRepository: 3))
        XCTAssertEqual(second, .updated(id, lastRepository: 4))
        XCTAssertEqual(fetched, [[1, 2, 3], [4]])
    }

    func testBackgroundRefreshDoesNotSaveAfterAccountChange() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Test", repository: RepositoryReference(id: 1, fullName: "owner/repo", isPrivate: true))
        let project = try XCTUnwrap(library.projects.first)
        var session: BackgroundRefreshSession? = .init(accountID: 1, token: "first", expiresAt: nil)
        var saved = false
        let coordinator = BackgroundRefreshCoordinator(session: { session }, projects: { _ in [project] },
            fetch: { _, _, _ in
                session = .init(accountID: 2, token: "second", expiresAt: nil)
                return []
            }, save: { _, _ in saved = true })
        let result = try await coordinator.run(after: nil)
        XCTAssertEqual(result, .superseded)
        XCTAssertFalse(saved)
    }

    func testBackgroundRefreshUsesProjectScopeAndDiscardsChangedMembership() async throws {
        let library = try ProjectLibrary(accountID: 1, store: ProjectStore(inMemory: true))
        try library.create(name: "Test", repository: RepositoryReference(id: 1, fullName: "owner/one", isPrivate: true))
        let project = try XCTUnwrap(library.projects.first)
        var saved = false
        let coordinator = BackgroundRefreshCoordinator(session: { .init(accountID: 1, token: "token", expiresAt: nil) },
            projects: { _ in library.projects }, fetch: { _, selected, repositories in
                XCTAssertEqual(selected.id, project.id)
                try library.add(repository: RepositoryReference(id: 2, fullName: "owner/two", isPrivate: true), to: selected.id)
                return repositories.map { .init(id: $0.id, name: $0.fullName, outcome: .received([], complete: false)) }
            }, save: { _, _ in saved = true })
        let result = try await coordinator.run(after: nil)
        XCTAssertEqual(result, .superseded)
        XCTAssertFalse(saved)
    }

    func testPartialRefreshKeepsCompleteSnapshotTimeAndEarlierData() throws {
        let cache = try WorkCache(inMemory: true)
        let projectID = UUID()
        let originalTime = Date(timeIntervalSince1970: 1_000)
        let original = ProjectWorkArchive().applying([
            .init(id: 1, name: "owner/repo", outcome: .received([], complete: true), observedAt: originalTime)
        ], at: originalTime)
        try cache.save(accountID: 1, projectID: projectID, payload: JSONEncoder().encode(original), observedAt: originalTime, complete: true)
        let result = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: projectID,
            observations: [.init(id: 1, name: "owner/repo", outcome: .failed("Offline"))], fallback: nil,
            at: originalTime.addingTimeInterval(30))
        XCTAssertTrue(result.saved)
        XCTAssertFalse(result.complete)
        let snapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: projectID))
        XCTAssertEqual(snapshot.observedAt, originalTime)
        XCTAssertTrue(snapshot.complete)
        let archive = try ProjectWorkArchive.decode(snapshot.payload)
        XCTAssertEqual(archive.repositories.first?.refreshProblem, "Offline")
        XCTAssertEqual(archive.repositories.first?.observedAt, originalTime)
    }

    func testPartialPagePersistsNewWorkAlongsideSavedWork() throws {
        func issue(_ id: String) throws -> GitHubWorkItem {
            let json = #"{"id":"\#(id)","number":1,"title":"work","url":"https://github.com/a/b/issues/1","state":"OPEN","updatedAt":0,"isDraft":false,"kind":"issue"}"#
            return try JSONDecoder().decode(GitHubWorkItem.self, from: Data(json.utf8))
        }
        let cache = try WorkCache(inMemory: true)
        let project = UUID(), originalTime = Date(timeIntervalSince1970: 1_000)
        let original = ProjectWorkArchive().applying([
            .init(id: 1, name: "owner/repo", outcome: .received([try issue("old")], complete: true))
        ], at: originalTime)
        try cache.save(accountID: 1, projectID: project, payload: JSONEncoder().encode(original), observedAt: originalTime, complete: true)
        let result = try ProjectRefreshPersistence.commit(cache: cache, accountID: 1, projectID: project,
            observations: [.init(id: 1, name: "owner/repo", outcome: .received([try issue("new")], complete: false))],
            fallback: nil, at: originalTime.addingTimeInterval(10))
        XCTAssertTrue(result.saved)
        XCTAssertFalse(result.complete)
        let snapshot = try XCTUnwrap(cache.load(accountID: 1, projectID: project))
        XCTAssertEqual(snapshot.observedAt, originalTime)
        let restored = try ProjectWorkArchive.decode(snapshot.payload)
        XCTAssertEqual(Set(restored.items.map(\.id)), ["old", "new"])
        XCTAssertNotNil(restored.repositories.first?.refreshProblem)
    }
}

final class KeychainIntegrationTests: XCTestCase {
    func testSaveLoadAndUpdateSyntheticCredential() throws {
        let service = "ru.egormerkushev.gitview.test." + UUID().uuidString
        let account = "synthetic-test"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        defer { SecItemDelete(query as CFDictionary) }
        let store = KeychainCredentialStore(service: service, account: account)
        XCTAssertNil(try store.load())
        let user = GitHubIdentity(id: 123, login: "test-user")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = OAuthToken(accessToken: "synthetic-first", refreshToken: "synthetic-refresh", expiresIn: 3600, refreshTokenExpiresIn: nil)
        try store.save(identity: user, token: first, now: now)
        let stored = try XCTUnwrap(store.load())
        XCTAssertEqual(stored.identity, user)
        XCTAssertEqual(stored.accessToken, "synthetic-first")
        XCTAssertEqual(stored.accessTokenExpiresAt, now.addingTimeInterval(3600))
        let second = OAuthToken(accessToken: "synthetic-second", refreshToken: nil, expiresIn: nil, refreshTokenExpiresIn: nil)
        try store.save(identity: user, token: second, now: now)
        XCTAssertEqual(try store.load()?.accessToken, "synthetic-second")
        try store.remove()
        XCTAssertNil(try store.load())
        try store.remove()
    }
}
