import XCTest

@MainActor final class ProjectCompositionUITests: XCTestCase {
    func testProjectActivityShowsSavedEventsAndOpensTheirWork() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        project.tap()
        let activity = app.buttons["project.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 10))
        activity.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "History incomplete")).firstMatch.waitForExistence(timeout: 5))
        let calendarCapture = XCTAttachment(screenshot: app.screenshot())
        calendarCapture.name = "Project activity calendar"
        calendarCapture.lifetime = .keepAlways
        add(calendarCapture)
        app.buttons["Events"].tap()
        let event = app.buttons["activity.event.P1:Merged"]
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        event.tap()
        XCTAssertTrue(app.staticTexts["Merged fixture"].waitForExistence(timeout: 10))
    }

    func testPinchingOutFromProjectGridOpensActivity() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        project.tap()
        let grid = app.collectionViews.firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        grid.pinch(withScale: 0.6, velocity: -1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "History incomplete")).firstMatch.waitForExistence(timeout: 5))
    }

    func testActivityCalendarPinchAndHold() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        project.tap()
        app.buttons["project.activity"].tap()
        let surface = app.otherElements["activity.surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        let slider = app.sliders["Activity zoom"]
        let previous = slider.value as? String
        surface.pinch(withScale: 2, velocity: 1)
        XCTAssertNotEqual(slider.value as? String, previous)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Calendar expanded during activity review"
        capture.lifetime = .keepAlways
        add(capture)
        var pressedY = 0.5
        for y in [0.35, 0.45, 0.55, 0.65] {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).press(forDuration: 0.6)
            if app.buttons["Close details"].exists {
                pressedY = y
                break
            }
        }
        XCTAssertTrue(app.buttons["Close details"].waitForExistence(timeout: 5))
        let before = app.staticTexts["activity.selection.date"].label
        app.buttons["Close details"].tap()
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: pressedY))
        let end = start.withOffset(CGVector(dx: 80, dy: 0))
        start.press(forDuration: 0.6, thenDragTo: end)
        XCTAssertTrue(app.buttons["Close details"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(app.staticTexts["activity.selection.date"].label, before)
    }
    func testFirstLaunchWithoutSessionStaysOnConnectionScreen() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-session-restore", "--gitgrid-ui-test-session-empty"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Connect GitHub"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Connect GitHub to see your repository activity."].exists)
        XCTAssertFalse(app.buttons["View demo"].exists)
        XCTAssertFalse(app.navigationBars["Activity"].exists)
    }

    func testSessionDoesNotNavigateWhenProjectStoreCannotOpen() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-session-restore", "--gitgrid-ui-test-session-store-failure"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.staticTexts["Could not open saved projects."].waitForExistence(timeout: 15))
        XCTAssertFalse(app.navigationBars["Activity"].exists)
    }
    func testSavedSessionOpensCalendarWithoutProjectsAndRetainsRepositoryFilter() {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-session-restore", "--gitgrid-ui-test-activity-no-projects"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["activity.surface"].exists)
        XCTAssertFalse(app.buttons["activity.scale"].exists)
        XCTAssertFalse(app.collectionViews.firstMatch.exists)
        app.buttons["Events"].tap()
        let yesterday = app.buttons["activity.event.activity-issue-102:Opened"]
        let today = app.buttons["activity.event.activity-issue-101:Opened"]
        XCTAssertTrue(today.waitForExistence(timeout: 15))
        XCTAssertTrue(yesterday.exists)
        app.buttons["Done"].tap()
        app.buttons["activity.filters"].tap()
        let repository = app.buttons["activity.source.repository:102"]
        XCTAssertTrue(repository.waitForExistence(timeout: 10))
        repository.tap()
        app.buttons["Done"].tap()

        app.buttons["Events"].tap()
        let event = app.buttons["activity.event.activity-issue-102:Opened"]
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["activity.event.activity-issue-101:Opened"].exists)
        app.buttons["Done"].tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Events"].waitForExistence(timeout: 15))
        app.buttons["Events"].tap()
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["activity.event.activity-issue-101:Opened"].exists)
    }

    func testActivityProjectIsAnOptionalFilterAndAccountIsReachable() {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-session-restore")
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["activity.filters"].waitForExistence(timeout: 15))
        app.buttons["activity.filters"].tap()
        let project = app.buttons["Restored Project"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Activity"].exists)
        app.buttons["activity.account"].tap()
        XCTAssertTrue(app.staticTexts["Connected as fixture"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["Events"].tap()
        XCTAssertTrue(app.buttons["activity.event.activity-issue-101:Opened"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["activity.event.activity-issue-102:Opened"].exists)
    }

    func testActivityHoldAndSlideKeepsPreviewAboveToday() {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-session-restore", "--gitgrid-ui-test-activity-no-projects",
                                "--gitgrid-ui-test-legacy-activity-grid"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        let issue = app.buttons["work.activity-issue-102"]
        let pullRequest = app.buttons["work.activity-pr-102"]
        XCTAssertTrue(issue.waitForExistence(timeout: 15))
        XCTAssertTrue(pullRequest.exists)
        let start = issue.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = pullRequest.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.7, thenDragTo: end)
        XCTAssertTrue(app.staticTexts["Pull request in fixture/two"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy link"].exists)
        XCTAssertTrue(app.buttons["Open on GitHub"].exists)
        XCTAssertFalse(app.navigationBars["Issue"].exists)
        XCTAssertFalse(app.navigationBars["Pull Request"].exists)
        app.buttons["Close preview"].tap()
        pullRequest.tap()
        XCTAssertTrue(app.navigationBars["Pull Request"].waitForExistence(timeout: 5))
    }

    func testExpiredSavedSessionStillOpensActivity() {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-session-restore", "--gitgrid-ui-test-session-expired"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 15))
        app.buttons["activity.account"].tap()
        XCTAssertTrue(app.staticTexts["Saved session expired. Reconnect or retry to refresh access."].waitForExistence(timeout: 5))
    }
    func testDenseProjectGridRetainsAttentionNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-dense", "--gitgrid-ui-test-large-summary", "--gitgrid-ui-test-project-grid"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fixture Project, ")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        let loaded = NSPredicate(format: "label CONTAINS %@", "333 open pull requests")
        expectation(for: loaded, evaluatedWith: project)
        waitForExpectations(timeout: 15)
        app.buttons["Zoom"].tap(); app.buttons["Smaller"].tap()
        let sixColumns = XCTAttachment(screenshot: app.screenshot())
        sixColumns.name = "Six-column project grid with attention"
        sixColumns.lifetime = .keepAlways
        add(sixColumns)
        app.buttons["Zoom"].tap(); app.buttons["Smaller"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Eight-column project grid with attention"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        project.press(forDuration: 1)
        let signal = app.buttons["Show failed CI"]
        XCTAssertTrue(signal.waitForExistence(timeout: 5))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Dense project preview"
        preview.lifetime = .keepAlways
        add(preview)
        signal.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin: 133 pull requests")).firstMatch.waitForExistence(timeout: 10))
    }
    func testLargeProjectSummaryInDarkAndAccessibilitySizes() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-dense", "--gitgrid-ui-test-large-summary", "--gitgrid-ui-test-dark-projects"]
        func capture(_ name: String) {
            let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 15))
            let loaded = NSPredicate(format: "label CONTAINS %@", "333 open pull requests")
            expectation(for: loaded, evaluatedWith: project)
            waitForExpectations(timeout: 15)
            XCTAssertTrue(project.label.contains("167 open issues"))
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = name
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        app.launch()
        capture("Large project summary dark mode")
        app.terminate()
        app.launchArguments.append("--gitgrid-ui-test-large-type")
        app.launch()
        capture("Large project summary dark mode accessibility type")
    }
    func testProjectGridShowsCurrentWorkSummary() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        let loaded = NSPredicate(format: "label CONTAINS %@", "1 open pull requests")
        expectation(for: loaded, evaluatedWith: project)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(project.label.contains("1 open issues"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Project overview with current work"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testProjectOverviewReloadsAfterReturningFromUpdatedProject() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-return-overview"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        let before = NSPredicate(format: "label CONTAINS %@", "1 pull requests with failed CI")
        expectation(for: before, evaluatedWith: project)
        waitForExpectations(timeout: 10)
        project.tap()
        XCTAssertTrue(app.buttons["work.fixture-issue"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        let after = NSPredicate(format: "label CONTAINS %@", "0 pull requests with failed CI")
        expectation(for: after, evaluatedWith: project)
        waitForExpectations(timeout: 10)
    }
    func testLargeWorkNumberOnGridAtBothScales() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-large-number"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let item = app.buttons["work.P2"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.label.contains("1131"))
        let compact = XCTAttachment(screenshot: app.screenshot())
        compact.name = "Four-digit work number in compact grid"
        compact.lifetime = .keepAlways
        add(compact)
        for _ in 0..<3 { app.buttons["Zoom"].tap(); app.buttons["Larger"].tap() }
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "Four-digit work number in expanded grid"
        expanded.lifetime = .keepAlways
        add(expanded)
        XCTAssertTrue(item.label.contains("1131"))
    }
    func testKnownSourceLinkRemainsAvailable() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let item = app.buttons["work.I1"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertTrue(app.navigationBars["Issue"].waitForExistence(timeout: 5))
        let open = app.buttons["Open on GitHub"]
        for _ in 0..<6 where !open.exists { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["source.share"].exists)
    }
    func testUnsafeSourceLinkKeepsObjectVisibleWithoutHandoff() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-unsafe-source-link"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let item = app.buttons["work.I1"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertTrue(app.navigationBars["Issue"].waitForExistence(timeout: 5))
        let unavailable = app.staticTexts["Source link unavailable"].firstMatch
        for _ in 0..<6 where !unavailable.exists { app.swipeUp() }
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open on GitHub"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["source.share"].exists)
    }
    func testHistoricalMetricFollowsChangedProjectMembership() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-history-membership"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let metrics = app.buttons["project.metrics"]
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        let selection = app.buttons["metrics.merged.selection"]
        for _ in 0..<5 where !selection.exists { app.swipeUp() }
        XCTAssertTrue(selection.waitForExistence(timeout: 5))
        selection.tap()
        XCTAssertTrue(app.staticTexts["Merged fixture"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()

        app.buttons["project.settings"].tap()
        let removed = app.staticTexts["fixture/one"]
        XCTAssertTrue(removed.waitForExistence(timeout: 5))
        removed.swipeLeft()
        app.buttons["Remove"].tap()
        app.buttons["Remove from Project"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["repository.101"].firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["Done"].tap()

        metrics.tap()
        for _ in 0..<5 where !selection.exists { app.swipeUp() }
        XCTAssertTrue(selection.waitForExistence(timeout: 5))
        selection.tap()
        XCTAssertTrue(app.navigationBars["Merged PRs"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Merged fixture"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()

        app.buttons["project.settings"].tap()
        app.buttons["Add Repository"].tap()
        let added = app.buttons["discovery.repository.103"]
        XCTAssertTrue(added.waitForExistence(timeout: 10))
        added.tap()
        XCTAssertTrue(app.navigationBars["Add Repository"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Repositories"].waitForExistence(timeout: 5))
        app.navigationBars["Repositories"].buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["fixture/three"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        metrics.tap()
        let unavailable = app.staticTexts["History is unavailable or incomplete; no zero values are assumed."].firstMatch
        for _ in 0..<5 where !unavailable.exists { app.swipeUp() }
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertFalse(selection.exists)
    }
    func testSavedHistoryRemainsVisibleAfterAppRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-preview-failure", "--gitgrid-ui-test-history-relaunch"]
        app.launchEnvironment["GITGRID_UI_FIXTURE_ID"] = UUID().uuidString
        func openSavedHistory() -> String {
            let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
            XCTAssertTrue(project.waitForExistence(timeout: 10))
            project.tap()
            let metrics = app.buttons["project.metrics"]
            XCTAssertTrue(metrics.waitForExistence(timeout: 10))
            metrics.tap()
            let observed = app.staticTexts["metrics.history.observedThrough"]
            for _ in 0..<5 where !observed.exists { app.swipeUp() }
            XCTAssertTrue(observed.waitForExistence(timeout: 5))
            XCTAssertTrue(observed.label.contains("Saved snapshot"))
            let label = observed.label
            let merged = app.buttons["metrics.merged.selection"]
            XCTAssertTrue(merged.waitForExistence(timeout: 5))
            merged.tap()
            XCTAssertTrue(app.staticTexts["Merged fixture"].waitForExistence(timeout: 5))
            return label
        }
        app.launch()
        let firstLabel = openSavedHistory()
        app.terminate()
        app.launch()
        XCTAssertEqual(openSavedHistory(), firstLabel)
    }
    func testMetricsKeepCompleteHistoricalSnapshotAfterSourceFailure() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-preview-failure"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let metrics = app.buttons["project.metrics"]
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        let observed = app.staticTexts["metrics.history.observedThrough"]
        for _ in 0..<5 where !observed.exists { app.swipeUp() }
        XCTAssertTrue(observed.waitForExistence(timeout: 5))
        XCTAssertTrue(observed.label.contains("Saved snapshot"))
        let merged = app.buttons["metrics.merged.selection"]
        XCTAssertTrue(merged.waitForExistence(timeout: 5))
        merged.tap()
        XCTAssertTrue(app.navigationBars["Merged PRs"].waitForExistence(timeout: 5))
        let item = app.staticTexts["Merged fixture"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(app.navigationBars["Pull Request"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved observation through")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["detail.sourceProblem"].label.contains("GitHub HTTP 403"))
    }
    func testMetricsIdentifyFailedRepositoryAndObservationTime() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-preview-failure"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let metrics = app.buttons["project.metrics"]
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        let problem = app.staticTexts["metrics.repository.101.sourceProblem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertTrue(problem.label.contains("GitHub HTTP 403"))
        XCTAssertTrue(app.staticTexts["metrics.repository.101.sourceObservedAt"].label.hasPrefix("Last complete observation"))
        XCTAssertTrue(app.staticTexts["fixture/one"].exists)
        XCTAssertTrue(app.staticTexts["fixture/two"].exists)
    }

    func testPausedRepositoryIsVisibleInProjectSummaryAndMetrics() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-paused-repository"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        XCTAssertTrue(project.label.contains("synchronization paused"))
        project.tap()
        let metrics = app.buttons["project.metrics"]
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        XCTAssertTrue(app.staticTexts["Some repositories are not synchronizing; counts use saved observations."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Synchronization paused"].exists)
    }
    func testPreviouslyAddedRepositoryRemainsVisibleWhenNotInCompleteDiscovery() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery"]
        app.launch()
        let add = app.buttons["projects.addRepository"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.buttons["discovery.repository.101"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["discovery.previouslyAdded.102"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["fixture/two"].exists)
        XCTAssertTrue(app.staticTexts["Not returned by the last complete GitHub App discovery. Saved Project data remains available."].exists)
        app.navigationBars["Repositories"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch.waitForExistence(timeout: 5))
    }

    func testPreviouslyAddedRepositoryOpensItsProjectAndSavedWork() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-missing-repository-work"]
        app.launch()
        let add = app.buttons["projects.addRepository"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let link = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discovery.project.102.")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.navigationBars["Fixture Project"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["work.I102"].waitForExistence(timeout: 10))
    }

    func testPreviouslyAddedRepositoryShowsEveryContainingProject() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-missing-repository-multiple"]
        app.launch()
        let add = app.buttons["projects.addRepository"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let links = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "discovery.project.102."))
        XCTAssertTrue(links.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(links.count, 2)
        XCTAssertTrue(links.allElementsBoundByIndex.contains { $0.label.contains("Fixture Project") })
        XCTAssertTrue(links.allElementsBoundByIndex.contains { $0.label.contains("Another Project") })
    }

    func testIncompleteDiscoveryDoesNotClaimPreviouslyAddedRepositoryIsUnlisted() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-discovery-partial"]
        app.launch()
        let add = app.buttons["projects.addRepository"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.buttons["discovery.repository.102"].waitForExistence(timeout: 10))
        app.buttons["discovery.toolbarRefresh"].tap()
        XCTAssertTrue(app.buttons["discovery.repository.103"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["discovery.repository.102"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["discovery.previouslyAdded.102"].exists)
    }

    func testPartialDiscoveryKeepsPriorRepositoriesAndAllowsFreshOnes() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-empty-projects", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-discovery-partial"]
        app.launch()
        let choose = app.buttons["projects.chooseRepository"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        let existing = app.buttons["discovery.repository.102"]
        XCTAssertTrue(existing.waitForExistence(timeout: 10))
        app.buttons["discovery.toolbarRefresh"].tap()
        let added = app.buttons["discovery.repository.103"]
        XCTAssertTrue(added.waitForExistence(timeout: 10))
        XCTAssertTrue(existing.exists)
        XCTAssertFalse(existing.isEnabled)
        XCTAssertTrue(added.isEnabled)
        XCTAssertTrue(existing.label.contains("Not refreshed"))
        added.tap()
        XCTAssertTrue(app.navigationBars["Add Repository"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        let retry = app.buttons["discovery.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: existing)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(added.exists)
    }
    func testEmptyRepositoryDiscoveryCanRefreshAfterInstallation() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-empty-projects", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-discovery-empty"]
        app.launch()
        let choose = app.buttons["projects.chooseRepository"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(app.staticTexts["No accessible repositories"].waitForExistence(timeout: 10))
        let refresh = app.buttons["discovery.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        refresh.tap()
        XCTAssertTrue(app.buttons["fixture/one"].waitForExistence(timeout: 10))
    }
    func testRepositoryDiscoveryShowsFailureAndRetries() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-empty-projects", "--gitgrid-ui-test-mock-discovery", "--gitgrid-ui-test-discovery-retry"]
        app.launch()
        let choose = app.buttons["projects.chooseRepository"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(app.staticTexts["GitHub HTTP 503"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["No accessible repositories"].exists)
        let retry = app.buttons["discovery.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(app.buttons["fixture/one"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["GitHub HTTP 503"].exists)
    }
    func testCreatesFirstProjectFromDiscoveredRepository() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-empty-projects", "--gitgrid-ui-test-mock-discovery"]
        app.launch()
        let choose = app.buttons["projects.chooseRepository"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        let repository = app.buttons["fixture/one"]
        XCTAssertTrue(repository.waitForExistence(timeout: 10))
        repository.tap()
        XCTAssertTrue(app.navigationBars["Add Repository"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Project name"].value as? String, "one")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Repositories"].waitForExistence(timeout: 5))
        app.navigationBars["Repositories"].buttons.firstMatch.tap()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        XCTAssertTrue(project.label.contains("one"))
        project.tap()
        XCTAssertTrue(app.buttons["work.fixture-issue"].waitForExistence(timeout: 10))
    }
    func testEmptyProjectsCanOpenRepositoryDiscoveryAndReturn() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-empty-projects")
        app.launch()
        let choose = app.buttons["projects.chooseRepository"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(app.navigationBars["Repositories"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["discovery.installApp"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["projects.addRepository"].exists)
    }
    func testProjectZoomKeepsVisibleProjectAfterScrolling() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project-grid")
        app.launch()
        let scroll = app.collectionViews.firstMatch
        let query = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project."))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 10))
        scroll.pinch(withScale: 1.6, velocity: 1)
        scroll.swipeUp()
        let visible = query.allElementsBoundByIndex.filter {
            $0.isHittable && scroll.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }.sorted { $0.frame.midY < $1.frame.midY }
        XCTAssertGreaterThan(visible.count, 1)
        guard visible.count > 1 else { return }
        let name = visible[visible.count / 2].identifier
        scroll.pinch(withScale: 1.6, velocity: 1)
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: app.buttons[name])
        waitForExpectations(timeout: 5)
        scroll.pinch(withScale: 0.6, velocity: -1)
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: app.buttons[name])
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["project.settings"].exists)
    }
    func testZoomKeepsVisibleWorkAfterScrolling() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let scroll = app.collectionViews.firstMatch
        XCTAssertTrue(app.buttons["work.D1"].waitForExistence(timeout: 10))
        scroll.pinch(withScale: 1.6, velocity: 1)
        scroll.pinch(withScale: 1.6, velocity: 1)
        scroll.swipeUp()
        scroll.swipeUp()
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "work.D")).allElementsBoundByIndex
        let visible = cells.filter { $0.isHittable && scroll.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .sorted { $0.frame.midY < $1.frame.midY }
        XCTAssertGreaterThan(visible.count, 4)
        guard visible.count > 4 else { return }
        let target = app.buttons[visible[visible.count / 2].identifier]
        let name = target.identifier
        scroll.pinch(withScale: 1.6, velocity: 1)
        let expected = NSPredicate(format: "isHittable == true")
        expectation(for: expected, evaluatedWith: app.buttons[name])
        waitForExpectations(timeout: 5)
        scroll.pinch(withScale: 0.6, velocity: -1)
        expectation(for: expected, evaluatedWith: app.buttons[name])
        waitForExpectations(timeout: 5)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Grid after zoom in and out"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testPausedRepositoryCanResumeFromProjectSettings() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-paused-repository"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["project.settings"].waitForExistence(timeout: 10))
        app.buttons["project.settings"].tap()
        XCTAssertTrue(app.staticTexts["Synchronization paused"].waitForExistence(timeout: 5))
        let resume = app.buttons["Resume sync"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.staticTexts["Synchronization paused"].waitForNonExistence(timeout: 5))
    }
    func testEraseSavedWorkPausesRepositoryAndKeepsProject() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.I1"].waitForExistence(timeout: 10))
        app.buttons["project.settings"].tap()
        let repository = app.descendants(matching: .any)["repository.101"].firstMatch
        XCTAssertTrue(repository.waitForExistence(timeout: 10))
        repository.swipeLeft()
        app.buttons["Erase saved work"].firstMatch.tap()
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.buttons["Erase saved work"].tap()
        XCTAssertTrue(app.staticTexts["Synchronization paused"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["work.I1"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "synchronization paused")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["No work in Today"].exists)
        app.buttons["project.settings"].tap()
        let resume = app.buttons["Resume sync"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.staticTexts["Synchronization paused"].waitForNonExistence(timeout: 5))
    }
    func testIssuePreviewKeepsSavedDescriptionAndSourceLimitation() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-preview-failure"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let issue = app.buttons["work.I1"]
        XCTAssertTrue(issue.waitForExistence(timeout: 10))
        issue.press(forDuration: 1)
        app.buttons["Preview"].tap()
        XCTAssertTrue(app.navigationBars["Preview"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["preview.description"].label, "Saved synthetic description")
        XCTAssertTrue(app.descendants(matching: .any)["preview.sourceProblem"].label.contains("GitHub HTTP 403"))
        XCTAssertTrue(app.staticTexts["preview.sourceObservedAt"].label.hasPrefix("Last complete observation"))
        app.buttons["Open in GitGrid"].tap()
        XCTAssertTrue(app.navigationBars["Issue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["detail.sourceProblem"].label.contains("GitHub HTTP 403"))
        XCTAssertTrue(app.staticTexts["detail.sourceObservedAt"].label.hasPrefix("Last complete observation"))
        XCTAssertTrue(app.descendants(matching: .any)["detail.manageAccess"].exists)
        for _ in 0..<4 where !app.staticTexts["Saved synthetic description"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Saved synthetic description"].exists)
        for _ in 0..<6 where !app.buttons["detail.retry"].exists { app.swipeUp() }
        let retry = app.buttons["detail.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        for _ in 0..<6 where !app.staticTexts["Saved synthetic description"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Saved synthetic description"].exists)
    }
    func testOpenPreviewReflectsSourceFailureAndRecoveryAfterReturn() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-preview-source-change"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let issue = app.buttons["work.I1"]
        XCTAssertTrue(issue.waitForExistence(timeout: 10))
        issue.press(forDuration: 1)
        app.buttons["Preview"].tap()
        XCTAssertTrue(app.navigationBars["Preview"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["preview.description"].label, "Saved synthetic description")
        XCUIDevice.shared.press(.home)
        app.activate()
        let problem = app.descendants(matching: .any)["preview.sourceProblem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertTrue(problem.label.contains("GitHub HTTP 403"))
        XCTAssertEqual(app.staticTexts["preview.description"].label, "Saved synthetic description")
        app.buttons["Open in GitGrid"].tap()
        XCTAssertTrue(app.navigationBars["Issue"].waitForExistence(timeout: 10))
        let detailProblem = app.descendants(matching: .any)["detail.sourceProblem"]
        XCTAssertTrue(detailProblem.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(detailProblem.waitForNonExistence(timeout: 10))
        for _ in 0..<4 where !app.staticTexts["Saved synthetic description"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Saved synthetic description"].exists)
    }
    func testPreviewActionKeepsTheSelectedWorkItem() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let item = app.buttons["work.P2"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.press(forDuration: 1)
        let preview = app.buttons["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertTrue(app.navigationBars["Preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Failed fixture"].exists)
        app.buttons["Open in GitGrid"].tap()
        XCTAssertTrue(app.navigationBars["Pull Request"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Failed fixture"].exists)
    }
    func testRepositoryDiscoveryOffersGitHubAccessManagementOffline() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["project.settings"].waitForExistence(timeout: 10))
        app.buttons["project.settings"].tap()
        app.buttons["Add Repository"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["discovery.installApp"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["discovery.manageAccess"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Could not refresh repositories for connected account."].waitForExistence(timeout: 10))
    }

    func testConfiguredGitHubConnectionStartsAuthorization() throws {
        let app = XCUIApplication()
        app.launch()
        let connect = app.buttons["Connect GitHub"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        if app.staticTexts["GitHub App is not configured yet."].waitForExistence(timeout: 2) {
            throw XCTSkip("Local GitHub App credentials are not configured.")
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = system.alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 15))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "GitHub authorization system prompt"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(prompt.label.localizedCaseInsensitiveContains("github"))
        XCTAssertTrue(prompt.label.contains("GitGrid"))
        prompt.buttons["Cancel"].tap()
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: connect)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["Could not complete GitHub connection. Please try again."].exists)
    }

    func testPreviewCanOpenTheSameWorkItem() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let item = app.buttons["work.D1"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.label.contains("fixture/one"))
        item.press(forDuration: 1)
        let preview = app.staticTexts["Synthetic work 1"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["fixture/one"].exists)
        app.buttons["Open in GitGrid"].tap()
        XCTAssertTrue(app.navigationBars["Pull Request"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Synthetic work 1"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["work.repository"].label.contains("fixture/one"))
    }

    func testOpenProjectLoadsChangedSnapshotAfterForegroundReturn() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-overview-refresh"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let oldItem = app.buttons["work.P2"]
        XCTAssertTrue(oldItem.waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(oldItem.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["project.filters"].exists)
    }

    func testProjectOverviewLoadsChangedSnapshotAfterForegroundReturn() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--gitgrid-ui-test-project", "--gitgrid-ui-test-overview-refresh"]
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        XCTAssertTrue(project.label.contains("1 pull requests with failed CI"))
        XCUIDevice.shared.press(.home)
        app.activate()
        let updated = NSPredicate(format: "label CONTAINS %@", "0 pull requests with failed CI")
        expectation(for: updated, evaluatedWith: project)
        waitForExpectations(timeout: 10)
    }

    func testProjectRestoresGridAndFilterAfterReturningToForeground() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.D1"].waitForExistence(timeout: 10))
        app.buttons["project.filters"].tap()
        app.buttons["Merged"].tap()
        XCTAssertTrue(app.buttons["work.D2"].waitForNonExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["work.D1"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["work.D2"].exists)
        XCTAssertTrue(app.buttons["project.filters"].exists)
    }

    func testDemoGridPinchDoesNotOpenDetails() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-legacy-demo-grid")
        app.launch()
        app.buttons["View demo"].tap()
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "demo.work.")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        let initialWidth = item.frame.width
        app.collectionViews.firstMatch.pinch(withScale: 1.6, velocity: 1)
        XCTAssertGreaterThan(item.frame.width, initialWidth)
        XCTAssertFalse(app.navigationBars["Demo details"].exists)
        let expandedWidth = item.frame.width
        app.collectionViews.firstMatch.pinch(withScale: 0.6, velocity: -1)
        XCTAssertLessThan(item.frame.width, expandedWidth)
        XCTAssertFalse(app.navigationBars["Demo details"].exists)
        item.tap()
        XCTAssertTrue(app.navigationBars["Demo details"].waitForExistence(timeout: 10))
    }
    func testDemoLongPressPreviewsTheCellAfterZoom() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-legacy-demo-grid")
        app.launch()
        app.buttons["View demo"].tap()
        let grid = app.collectionViews.firstMatch
        let cells = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "demo.work."))
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10))
        grid.pinch(withScale: 1.6, velocity: 1)
        let viewport = grid.frame.insetBy(dx: 0, dy: 52)
        let cell = try XCTUnwrap(cells.allElementsBoundByIndex.first { $0.isHittable && viewport.contains($0.frame) })
        let number = cell.identifier.replacingOccurrences(of: "demo.work.", with: "")
        let origin = cell.frame
        cell.press(forDuration: 1)
        let preview = app.staticTexts["Demo pull request #\(number)"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Demo details"].exists)
        XCTAssertTrue(app.buttons["View demo details"].exists)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Native Peek preview after pinch"
        capture.lifetime = .keepAlways
        add(capture)
        // UIKit anchors the bubble over the source cell. Its hosted label can report
        // an offscreen accessibility frame during the native menu interaction.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: origin.midX, dy: origin.midY)).tap()
        XCTAssertTrue(app.navigationBars["Demo details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["demo.detail.number.\(number)"].exists)
    }

    func testOneLongDemoPinchPassesMoreThanOneDensityStep() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-legacy-demo-grid")
        app.launch()
        app.buttons["View demo"].tap()
        let grid = app.collectionViews.firstMatch
        let work = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "demo.work."))
        XCTAssertTrue(work.firstMatch.waitForExistence(timeout: 10))
        let initialWidth = work.firstMatch.frame.width
        grid.pinch(withScale: 2.4, velocity: 1)
        let expandedWidth = work.firstMatch.frame.width
        XCTAssertGreaterThan(expandedWidth, initialWidth * 1.7)
        XCTAssertFalse(app.navigationBars["Demo details"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Demo cards after crossing multiple density steps"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        grid.pinch(withScale: 0.45, velocity: -1)
        XCTAssertEqual(work.firstMatch.frame.width, initialWidth, accuracy: 1)
        XCTAssertFalse(app.navigationBars["Demo details"].exists)
    }

    func testProjectGridPinchDoesNotOpenProject() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project-grid")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        let initialWidth = project.frame.width
        app.collectionViews.firstMatch.pinch(withScale: 1.8, velocity: 1)
        XCTAssertGreaterThan(project.frame.width, initialWidth)
        XCTAssertFalse(app.buttons["project.settings"].exists)
        let expandedWidth = project.frame.width
        app.collectionViews.firstMatch.pinch(withScale: 0.6, velocity: -1)
        XCTAssertLessThan(project.frame.width, expandedWidth)
        XCTAssertFalse(app.buttons["project.settings"].exists)
        project.tap()
        XCTAssertTrue(app.buttons["project.settings"].waitForExistence(timeout: 10))
    }
    func testHundredItemGridPinchAndPreviewKeepFilter() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let first = app.buttons["work.D1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["work.D2"].exists)
        app.buttons["project.filters"].tap()
        app.buttons["Merged"].tap()
        XCTAssertTrue(app.buttons["work.D2"].waitForNonExistence(timeout: 5))
        let grid = app.collectionViews.firstMatch
        let work = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "work.D"))
        let initialWidth = first.frame.width
        grid.pinch(withScale: 1.6, velocity: 1)
        let expandedWidth = work.firstMatch.frame.width
        XCTAssertGreaterThan(expandedWidth, initialWidth)
        XCTAssertFalse(app.navigationBars["Pull Request"].exists)
        XCTAssertFalse(app.buttons["work.D2"].exists)
        grid.pinch(withScale: 0.6, velocity: -1)
        XCTAssertLessThan(work.firstMatch.frame.width, expandedWidth)
        XCTAssertFalse(app.navigationBars["Pull Request"].exists)
        XCTAssertFalse(app.buttons["work.D2"].exists)
        let viewport = grid.frame
        let previewItem = try XCTUnwrap(work.allElementsBoundByIndex.first { element in
            element.isHittable && viewport.insetBy(dx: 0, dy: 48).contains(element.frame)
        })
        let number = previewItem.identifier.replacingOccurrences(of: "work.D", with: "")
        previewItem.press(forDuration: 1)
        XCTAssertTrue(app.staticTexts["Synthetic work \(number)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open on GitHub"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "100 item grid long press preview"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testHundredItemGridKeepsSelectionAcrossOpenAndFilter() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-dense")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.D1"].waitForExistence(timeout: 10))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "100 synthetic work items"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let last = app.buttons["work.D100"]
        for _ in 0..<8 where !last.isHittable { app.swipeUp() }
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.isHittable)
        last.tap()
        XCTAssertTrue(app.staticTexts["Synthetic work 100"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.isHittable)
        app.buttons["project.filters"].tap()
        app.buttons["Merged"].tap()
        XCTAssertTrue(app.buttons["work.D98"].waitForNonExistence(timeout: 5))
        app.buttons["project.filters"].tap()
        app.buttons["Merged"].tap()
        XCTAssertTrue(app.buttons["work.D98"].waitForExistence(timeout: 5))
    }
    func testDenseGridExposesTypeStateAndDraft() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let merged = app.buttons["work.P1"]
        let draft = app.buttons["work.P2"]
        let issue = app.buttons["work.I3"]
        XCTAssertTrue(merged.waitForExistence(timeout: 10))
        XCTAssertTrue(merged.label.contains("Pull request 2") && merged.label.contains("MERGED"))
        XCTAssertTrue(draft.label.contains("draft") && draft.label.contains("FAILURE"))
        XCTAssertTrue(draft.label.contains("review needs attention"))
        XCTAssertTrue(issue.label.contains("Issue 5") && issue.label.contains("CLOSED"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Dense work grid"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testProjectThreadSignalKeepsItsPartialOrigin() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.press(forDuration: 1)
        let signal = app.buttons["Show unresolved review threads"]
        XCTAssertTrue(signal.waitForExistence(timeout: 5))
        signal.tap()
        XCTAssertTrue(app.staticTexts["Failed fixture"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["The origin observation was partial or had unavailable data."].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin: 1 pull requests")).firstMatch.exists)
    }
    func testProjectSignalOpensItsSelectionWithoutChangingGridFilter() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.P2"].waitForExistence(timeout: 10))
        app.buttons["project.filters"].tap()
        app.buttons["Open"].tap()
        XCTAssertTrue(app.buttons["work.P2"].waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.press(forDuration: 1)
        let signal = app.buttons["Show failed CI"]
        XCTAssertTrue(signal.waitForExistence(timeout: 5))
        signal.tap()
        XCTAssertTrue(app.staticTexts["Failed fixture"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin: 1 pull requests")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin snapshot saved")).firstMatch.exists)
        app.staticTexts["Failed fixture"].tap()
        XCTAssertTrue(app.navigationBars["Pull Request"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["work.repository"].label.contains("fixture/one"))
        app.buttons["Done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Project metrics"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["work.P2"].waitForNonExistence(timeout: 5))
    }
    func testIssueOutcomeSelectionIgnoresSavedGridFilter() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        XCTAssertTrue(project.label.contains("1 pull requests with failed CI"))
        XCTAssertTrue(project.label.contains("1 pull requests with unresolved threads"))
        XCTAssertTrue(project.label.contains("some data unavailable or partial"))
        project.tap()
        XCTAssertTrue(app.buttons["work.I2"].waitForExistence(timeout: 10))
        app.buttons["project.filters"].tap()
        app.buttons["Closed"].tap()
        XCTAssertTrue(app.buttons["work.I2"].waitForNonExistence(timeout: 5))
        app.buttons["project.metrics"].tap()
        let completed = app.buttons["metrics.issues.completed"]
        for _ in 0..<6 where !completed.isHittable { app.swipeUp() }
        XCTAssertTrue(completed.waitForExistence(timeout: 5))
        completed.tap()
        XCTAssertTrue(app.staticTexts["Completed fixture"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Not planned fixture"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["work.I2"].waitForNonExistence(timeout: 5))
    }
    func testAttentionSelectionPreservesOriginAndDistinctUnits() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.P2"].waitForExistence(timeout: 10))
        app.buttons["project.filters"].tap()
        app.buttons["Open"].tap()
        XCTAssertTrue(app.buttons["work.P2"].waitForNonExistence(timeout: 5))
        app.buttons["project.metrics"].tap()
        let failed = app.buttons["metrics.failedCI"]
        for _ in 0..<3 where !failed.isHittable { app.swipeUp() }
        XCTAssertTrue(failed.waitForExistence(timeout: 5))
        failed.tap()
        XCTAssertTrue(app.staticTexts["Failed fixture"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin: 1 pull requests")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let threads = app.buttons["metrics.unresolvedThreads"]
        for _ in 0..<3 where !threads.isHittable { app.swipeUp() }
        XCTAssertTrue(threads.waitForExistence(timeout: 5))
        threads.tap()
        XCTAssertTrue(app.staticTexts["Failed fixture"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Origin: 2 threads")).firstMatch.exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Failed fixture").count, 1)
    }

    func testMergedMetricOpensItsOwnSelectionDespiteSavedGridFilter() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["work.P1"].waitForExistence(timeout: 10))
        app.buttons["project.filters"].tap()
        app.buttons["Merged"].tap()
        XCTAssertTrue(app.buttons["work.P1"].waitForNonExistence(timeout: 5))
        app.buttons["project.metrics"].tap()
        let selection = app.buttons["metrics.merged.selection"]
        for _ in 0..<3 where !selection.isHittable { app.swipeUp() }
        XCTAssertTrue(selection.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Merged PR metric"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        selection.tap()
        XCTAssertTrue(app.staticTexts["Merged fixture"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["work.P1"].waitForNonExistence(timeout: 5))
    }

    func testSavedIssueDetailsRemainVisibleOffline() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let cell = app.buttons["work.I1"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        let assignees = app.descendants(matching: .any)["issue.assignees"]
        for _ in 0..<3 where !assignees.isHittable { app.swipeUp() }
        XCTAssertTrue(assignees.waitForExistence(timeout: 10))
        XCTAssertTrue((assignees.label + String(describing: assignees.value)).contains("alice"))
        let milestone = app.descendants(matching: .any)["issue.milestone"]
        for _ in 0..<3 where !milestone.isHittable { app.swipeUp() }
        XCTAssertTrue(milestone.waitForExistence(timeout: 5))
        XCTAssertTrue((milestone.label + String(describing: milestone.value)).contains("First release"))
        XCTAssertTrue(app.staticTexts["Some assignees are not shown."].exists)
        for _ in 0..<5 where !app.staticTexts["Parent fixture"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Parent fixture"].waitForExistence(timeout: 10))
        let blocker = app.staticTexts["Blocker fixture"]
        for _ in 0..<4 where !blocker.isHittable { app.swipeUp() }
        XCTAssertTrue(blocker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Some related issues are not shown."].exists)
        let moreBlockers = app.buttons["issue.loadRelation.blockedBy"]
        for _ in 0..<3 where !moreBlockers.isHittable { app.swipeUp() }
        XCTAssertTrue(moreBlockers.waitForExistence(timeout: 5))
        moreBlockers.tap()
        XCTAssertTrue(app.staticTexts["Could not load more related issues. Showing saved results."].waitForExistence(timeout: 10))
        let closedSubIssues = app.descendants(matching: .any)["issue.closedSubIssues"]
        for _ in 0..<4 where !closedSubIssues.isHittable { app.swipeUp() }
        XCTAssertTrue(closedSubIssues.waitForExistence(timeout: 5))
        XCTAssertTrue((closedSubIssues.label + String(describing: closedSubIssues.value)).contains("0"))
        let linked = app.staticTexts["Linked PR fixture"]
        for _ in 0..<4 where !linked.isHittable { app.swipeUp() }
        XCTAssertTrue(linked.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Cross-reference · closes this issue on merge"].exists)
        XCTAssertTrue(app.staticTexts["Manually linked on GitHub"].exists)
        XCTAssertTrue(app.staticTexts["Some cross-references are not shown."].exists)
        let more = app.buttons["issue.loadMoreLinks"]
        for _ in 0..<3 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.staticTexts["Could not load more links. Showing saved results."].waitForExistence(timeout: 10))
        for _ in 0..<6 where !app.staticTexts["Saved synthetic description"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Saved synthetic description"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !app.staticTexts["Could not update details. Showing saved details."].isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Could not update details. Showing saved details."].waitForExistence(timeout: 10))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Offline issue details"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testRemoveRepositoryKeepsProjectAndOtherRepository() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--gitgrid-ui-test-project")
        app.launch()

        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()

        let settings = app.buttons["project.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let first = app.staticTexts["fixture/one"]
        let second = app.staticTexts["fixture/two"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.exists)
        second.swipeLeft()
        app.buttons["Remove"].tap()
        app.buttons["Remove from Project"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists)

        app.buttons["Done"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists)
    }
}
