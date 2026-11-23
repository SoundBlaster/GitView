import GitHubAPI
import GitHubAuth
import InteractiveGrid
import Charts
import ProjectStore
import SwiftUI
import UIKit
import WorkDomain
import WorkCache

struct ProjectWorkPage: View {
    let project: StoredProject?
    let activity: ActivityModel?
    let sessionManager: GitHubSessionManager
    let library: ProjectLibrary
    let workClient: GitHubWorkClient
    let discovery: GitHubDiscovery
    @State private var items: [GitHubWorkItem] = []
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var refreshPending = false
    @State private var warning: String?
    @State private var observedAt: Date?
    @State private var cache: WorkCache?
    @State private var archive: ProjectWorkArchive?
    @State private var columns = 8
    @State private var gridWidth: CGFloat = 0
    @State private var sourceToShare: WorkShareTarget?
    @Environment(\.openURL) private var openURL
    @State private var selectedItem: GitHubWorkItem?
    @State private var accessiblePreview: GitHubWorkItem?
    @State private var previewToOpen: GitHubWorkItem?
    @State private var previewOriginID: String?
    @AccessibilityFocusState private var focusedWorkID: String?
    @State private var showProjectSettings = false
    @State private var showMetrics = false
    @State private var showActivity = false
    @State private var showActivityFilters = false
    @State private var showSourceStatus = false
    @State private var inspectWork: WorkInspection?
    @AppStorage private var activitySource: String
    @State private var pendingActivityItem: GitHubWorkItem?
    @State private var pendingAttention: ProjectAttentionOrigin?
    @State private var zoomHint = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage private var showOpen: Bool
    @AppStorage private var showMerged: Bool
    @AppStorage private var showClosed: Bool
    @AppStorage private var showIssues: Bool
    @AppStorage private var showPullRequests: Bool

    init(project: StoredProject, sessionManager: GitHubSessionManager, library: ProjectLibrary, initialAttention: ProjectAttentionOrigin? = nil,
         workClient: GitHubWorkClient = GitHubWorkClient(), discovery: GitHubDiscovery = GitHubDiscovery()) {
        self.project = project
        activity = nil
        _activitySource = AppStorage(wrappedValue: "all", "unused.project.activity.source")
        self.sessionManager = sessionManager
        self.library = library
        self.workClient = workClient
        self.discovery = discovery
        _pendingAttention = State(initialValue: initialAttention)
        _showMetrics = State(initialValue: initialAttention != nil)
        let prefix = "project.\(project.id.uuidString).filters."
        _showOpen = AppStorage(wrappedValue: true, prefix + "open")
        _showMerged = AppStorage(wrappedValue: true, prefix + "merged")
        _showClosed = AppStorage(wrappedValue: true, prefix + "closed")
        _showIssues = AppStorage(wrappedValue: true, prefix + "issues")
        _showPullRequests = AppStorage(wrappedValue: true, prefix + "pullRequests")
    }

    init(activity: ActivityModel, sessionManager: GitHubSessionManager,
         workClient: GitHubWorkClient, discovery: GitHubDiscovery) {
        project = nil
        self.activity = activity
        library = activity.library
        self.sessionManager = sessionManager
        self.workClient = workClient
        self.discovery = discovery
        let prefix = "activity.\(library.accountID).filters."
        _activitySource = AppStorage(wrappedValue: "all", prefix + "source")
        _showOpen = AppStorage(wrappedValue: true, prefix + "open")
        _showMerged = AppStorage(wrappedValue: true, prefix + "merged")
        _showClosed = AppStorage(wrappedValue: true, prefix + "closed")
        _showIssues = AppStorage(wrappedValue: true, prefix + "issues")
        _showPullRequests = AppStorage(wrappedValue: true, prefix + "pullRequests")
    }

    private var source: ActivitySource { ActivitySource(saved: activitySource) }
    private var sourceProject: StoredProject? {
        if let project { return project }
        if case let .project(id) = source { return library.projects.first { $0.id == id } }
        return nil
    }
    private var sourceIDs: Set<Int64>? { source.repositoryIDs(in: library.projects) }
    private var currentArchive: ProjectWorkArchive? { activity?.archive ?? archive }
    private var calendarArchive: ProjectWorkArchive? {
        guard let sourceIDs, activity != nil else { return currentArchive }
        var scoped = currentArchive?.restricting(to: sourceIDs)
        if scoped?.hasRefreshProblems == false, scopeObservedAt != nil {
            scoped?.completeScopeIDs = sourceIDs.sorted()
        }
        return scoped
    }
    private var scopeWarning: String? { activity?.warning ?? warning }
    private var scopeObservedAt: Date? {
        guard let activity else { return observedAt }
        let observed = activity.archive.repositories.filter { sourceIDs?.contains($0.id) != false }
        guard !observed.isEmpty else { return nil }
        let expected = sourceIDs ?? Set(activity.repositories.keys).subtracting(activity.forgotten)
        guard Set(observed.map(\.id)) == expected, observed.allSatisfy(\.complete),
              sourceIDs != nil || activity.discoveryComplete else { return nil }
        return observed.compactMap(\.observedAt).min()
    }

    private func matchesWorkFilters(_ item: GitHubWorkItem) -> Bool {
        let rule = WorkVisibilitySpecification(filters: WorkFilters(showOpen: showOpen, showMerged: showMerged, showClosed: showClosed, showIssues: showIssues, showPullRequests: showPullRequests))
        let kind: WorkKind = item.kind == .issue ? .issue : .pullRequest
        let state: WorkState = switch item.state {
        case "OPEN": .open
        case "MERGED": .merged
        case "CLOSED": .closed
        default: .unknown
        }
        return rule.isSatisfiedBy(WorkVisibilityContext(kind: kind, state: state))
    }
    private var visibleItems: [GitHubWorkItem] {
        guard activity != nil, let sourceIDs else { return items.filter(matchesWorkFilters) }
        let owners = currentArchive?.repositoryObservationsByWorkID ?? [:]
        return items.filter { item in
            owners[item.id].map { sourceIDs.contains($0.id) } == true && matchesWorkFilters(item)
        }
    }
    private var effectiveColumns: Int { dynamicTypeSize.isAccessibilitySize ? min(columns, 2) : columns }
    private var repositoryNames: [String: String] { currentArchive?.repositoryNamesByWorkID ?? [:] }
    private var activityEvents: [CalendarActivityEvent] {
        CalendarActivityProjection.events(in: calendarArchive, matching: matchesWorkFilters)
    }
}

enum CalendarActivityProjection {
    static func events(in archive: ProjectWorkArchive?, matching: (GitHubWorkItem) -> Bool,
                       now: Date = .now) -> [CalendarActivityEvent] {
        guard let archive else { return [] }
        let owners = archive.repositoryObservationsByWorkID
        var seen = Set<String>()
        var events: [CalendarActivityEvent] = []
        for item in archive.items where matching(item) {
            guard let repository = owners[item.id], seen.insert(item.id).inserted else { continue }
            let kind: CalendarActivityEvent.Kind = item.kind == .pullRequest ? .pullRequest : .issue
            let reference = item.kind == .pullRequest ? "PR #\(item.number)" : "Issue #\(item.number)"
            func record(_ action: String, date: Date?) {
                guard let date, date <= now else { return }
                events.append(CalendarActivityEvent(id: "\(item.id):\(action)", workID: item.id, kind: kind,
                    date: date, reference: reference, title: item.title, repository: repository.name,
                    author: item.details?.author, action: action))
            }
            record("Opened", date: item.createdAt ?? item.details?.createdAt)
            if let merged = item.mergedAt {
                record("Merged", date: merged)
            } else if item.state == "CLOSED" {
                record("Closed", date: item.closedAt)
            }
        }
        return events.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }
}

extension ProjectWorkPage {
    private var offersLegacyActivityGrid: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--gitgrid-ui-test-legacy-activity-grid")
        #else
        false
        #endif
    }

    private var presentsActivityCalendar: Bool {
        activity != nil && (!offersLegacyActivityGrid || showActivity)
    }

    var body: some View {
        presentations(ZStack {
            if activity == nil || offersLegacyActivityGrid {
                todayGrid
                    .opacity(presentsActivityCalendar ? 0 : 1)
                    .allowsHitTesting(!presentsActivityCalendar)
                    .accessibilityHidden(presentsActivityCalendar)
            }
            if activity != nil {
                ActivityCalendarView(events: activityEvents, sourceURL: sourceURL) { id in
                    selectedItem = currentArchive?.items.first { $0.id == id }
                }
                .opacity(presentsActivityCalendar ? 1 : 0)
                .allowsHitTesting(presentsActivityCalendar)
                .accessibilityHidden(!presentsActivityCalendar)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let activity {
                HStack {
                    Text(activity.name(for: source)).lineLimit(1).font(.subheadline.weight(.medium))
                    if !showIssues && showPullRequests { Text("Pull requests").font(.caption).foregroundStyle(.secondary) }
                    else if !showPullRequests && showIssues { Text("Issues").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if activity.isLoading && presentsActivityCalendar { ProgressView().controlSize(.small) }
                    if presentsActivityCalendar {
                        if let warning = scopeWarning {
                            Button(warning, systemImage: "exclamationmark.triangle") { showSourceStatus = true }
                                .labelStyle(.iconOnly)
                        } else if calendarArchive?.hasRefreshProblems == true {
                            Button("Repository update status", systemImage: "exclamationmark.triangle") { showSourceStatus = true }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(.bar)
                .accessibilityIdentifier("activity.selectedSource")
            }
        }
        .navigationTitle(project?.name ?? "Activity")
        .navigationBarTitleDisplayMode(activity == nil ? .automatic : .inline)
        .toolbar { workToolbar })
    }

    private var todayHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
                if let observedAt = scopeObservedAt {
                    Text("Last complete update \(observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let warning = scopeWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach((project?.repositories ?? []).filter(\.syncPaused), id: \.id) { repository in
                    Label("\(repository.fullName): synchronization paused", systemImage: "pause.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if activity != nil {
                    let problems = calendarArchive?.repositories.filter { $0.refreshProblem != nil }.count ?? 0
                    if problems > 0 {
                        Button("Repository update status (\(problems))", systemImage: "exclamationmark.triangle") {
                            showSourceStatus = true
                        }.font(.footnote)
                    }
                } else if let archive = calendarArchive {
                    if !archive.legacyItems.isEmpty {
                        Text("Some older saved work could not yet be attributed to a repository.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(archive.repositories.filter { $0.refreshProblem != nil }, id: \.id) { repository in
                        VStack(alignment: .leading) {
                            Text("\(repository.name): \(repository.refreshProblem ?? "")")
                            if let date = repository.observedAt {
                                if repository.complete {
                                    Text("Last complete observation \(date.formatted(date: .abbreviated, time: .shortened))")
                                } else {
                                    Text("Partial observation \(date.formatted(date: .abbreviated, time: .shortened))")
                                }
                            } else { Text("No saved observation") }
                        }.font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let activity {
                    activityHeader(activity)
                } else if isLoading && !hasLoaded { ProgressView("Loading work") }
                if activity == nil && hasLoaded && items.isEmpty && warning == nil {
                    if project?.repositories.contains(where: \.syncPaused) == true {
                        ContentUnavailableView("Some saved work is unavailable", systemImage: "pause.circle",
                            description: Text("Synchronization is paused for at least one repository."))
                    } else {
                        ContentUnavailableView("No work in Today", systemImage: "checkmark.circle")
                    }
                }
                if (activity != nil || hasLoaded) && !items.isEmpty && visibleItems.isEmpty {
                    ContentUnavailableView("No work matches filters", systemImage: "line.3.horizontal.decrease.circle")
                }
                if zoomHint {
                    Text("Choose an item to open it.").font(.footnote).foregroundStyle(.secondary)
                }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var todayGrid: some View {
        let previewHandler: ((GitHubWorkItem) -> GridCellPreview)?
        let inspectHandler: ((GitHubWorkItem?, CGPoint) -> Void)?
        let selectHandler: ((GitHubWorkItem) -> Void)?
        if activity == nil {
            previewHandler = { item in gridPreview(item) }
            inspectHandler = nil
            selectHandler = nil
        } else {
            previewHandler = nil
            inspectHandler = { item, point in inspect(item, at: point) }
            selectHandler = { item in select(item) }
        }
        return InteractiveGridView(items: visibleItems, columns: Binding(get: { effectiveColumns }, set: { columns = $0 }),
            maximumColumns: dynamicTypeSize.isAccessibilitySize ? 2 : 8, header: todayHeader,
            openAtMaximum: openItemAtZoomBoundary, openAtMinimum: { setCalendar(true) },
            preview: previewHandler, inspect: inspectHandler, select: selectHandler
        ) { item, _ in
            WorkGridCell(item: item, repositoryName: repositoryNames[item.id],
                open: { select(item) }, preview: { showAccessiblePreview(item) },
                usesCollectionSelection: activity != nil)
                .accessibilityFocused($focusedWorkID, equals: item.id)
        } refresh: { await refreshWork(force: true) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 32 } action: { gridWidth = $0 }
        .overlay(alignment: .topLeading) { inspectionOverlay }
    }

    @ToolbarContentBuilder private var workToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let activity {
                if offersLegacyActivityGrid {
                    Button(showActivity ? "Today" : "Calendar",
                           systemImage: showActivity ? "square.grid.2x2" : "calendar") { setCalendar(!showActivity) }
                        .accessibilityIdentifier("activity.scale")
                }
                Button("Filters", systemImage: "line.3.horizontal.decrease.circle") {
                    inspectWork = nil
                    showActivityFilters = true
                }
                .accessibilityIdentifier("activity.filters")
                Menu("Activity options", systemImage: "ellipsis.circle") {
                    Button(activity.canContinueLoading ? "Load more repositories" : "Refresh", systemImage: "arrow.clockwise") {
                        Task { await refreshWork(force: true) }
                    }
                    .disabled(activity.isLoading)
                    if sourceProject != nil {
                        Button("Project metrics", systemImage: "chart.bar") { showMetrics = true }
                    }
                    if offersLegacyActivityGrid { zoomButtons }
                }
            } else {
                Button("Project settings", systemImage: "gearshape") { showProjectSettings = true }
                    .accessibilityIdentifier("project.settings")
                Button("Metrics", systemImage: "chart.bar") { showMetrics = true }
                    .disabled(archive == nil)
                    .accessibilityIdentifier("project.metrics")
                Button("Activity calendar", systemImage: "calendar") { setCalendar(true) }
                    .accessibilityIdentifier("project.activity")
                Menu("Zoom", systemImage: "plus.magnifyingglass") { zoomButtons }
                Menu("Filters", systemImage: "line.3.horizontal.decrease.circle") { filterToggles }
                    .accessibilityIdentifier("project.filters")
            }
        }
    }

    @ViewBuilder private var zoomButtons: some View {
        if !showActivity {
            Button("Larger", systemImage: "plus.magnifyingglass") { changeZoom(.larger) }
            Button("Smaller", systemImage: "minus.magnifyingglass") { changeZoom(.smaller) }
        }
    }

    @ViewBuilder private var filterToggles: some View {
        Toggle("Issues", isOn: $showIssues)
        Toggle("Pull requests", isOn: $showPullRequests)
        Divider()
        Toggle("Open", isOn: $showOpen)
        Toggle("Merged", isOn: $showMerged)
        Toggle("Closed", isOn: $showClosed)
    }

    private func activityHeader(_ activity: ActivityModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if activity.isLoading || !activity.hasFinished {
                ProgressView("Updating Activity").font(.footnote)
            }
            if activity.hasFinished && activity.discoveryComplete && activity.repositories.isEmpty {
                ContentUnavailableView("No accessible repositories", systemImage: "tray",
                    description: Text("Manage repository access in Filters."))
            } else if activity.hasFinished && items.isEmpty {
                if scopeObservedAt != nil && calendarArchive?.hasRefreshProblems == false && activity.warning == nil {
                    ContentUnavailableView("No work in Today", systemImage: "checkmark.circle")
                } else {
                    Text("No saved work for this selection. Coverage is incomplete.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if activity.canContinueLoading {
                Button("Load more repositories") { Task { await refreshWork(force: true) } }
                    .disabled(activity.isLoading)
            } else if activity.hasFinished && scopeObservedAt == nil && !activity.repositories.isEmpty {
                Text("Repository coverage is incomplete.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func setCalendar(_ visible: Bool) {
        inspectWork = nil
        showActivity = visible
    }

    private var calendarSheetPresented: Binding<Bool> {
        Binding(get: { activity == nil && showActivity }, set: { if activity == nil { showActivity = $0 } })
    }

    private func sourceURL(_ id: String) -> URL? {
        guard let item = currentArchive?.items.first(where: { $0.id == id }) else { return nil }
        return GitHubSourceLink.eligible(item.url, repository: repositoryNames[id], kind: item.kind, number: item.number)
    }

    private func refreshWork(force: Bool) async {
        if let activity {
            await activity.refresh(source: source, force: force)
            updateToday()
        } else {
            await load()
        }
    }

    private func inspect(_ item: GitHubWorkItem?, at point: CGPoint) {
        if let item { inspectWork = WorkInspection(id: item.id, point: point) }
        else { inspectWork = nil }
    }

    private func select(_ item: GitHubWorkItem) {
        if inspectWork != nil { inspectWork = nil }
        else { selectedItem = item }
    }

    @ViewBuilder private var inspectionOverlay: some View {
        if let inspectWork, let item = visibleItems.first(where: { $0.id == inspectWork.id }) {
            GridInspectionLayout(anchor: inspectWork.point, maximumWidth: 320) {
                WorkInspectionBubble(item: item, repository: repositoryNames[item.id],
                    observation: currentArchive?.repositoryObservationsByWorkID[item.id], link: sourceURL(item.id),
                    close: { self.inspectWork = nil },
                    open: { self.inspectWork = nil; selectedItem = item })
            }
        }
    }

    private func presentations<Content: View>(_ content: Content) -> some View {
        content
        .sheet(item: $sourceToShare) { target in
            WorkShareSheet(url: target.url)
        }
        .sheet(item: $selectedItem) { item in
            WorkDetailSheet(item: item, repositoryName: repositoryNames[item.id], source: currentArchive?.repositoryObservationsByWorkID[item.id],
                sessionManager: sessionManager, accountID: library.accountID, onThreads: persistThreads, onDetails: persistDetails,
                allowsLiveUpdates: activity?.allowsRefresh(for: item.id) ?? true)
        }
        .sheet(item: $accessiblePreview, onDismiss: {
            if let item = previewToOpen {
                previewToOpen = nil
                selectedItem = item
            } else if let id = previewOriginID, visibleItems.contains(where: { $0.id == id }) {
                focusedWorkID = id
            }
            previewOriginID = nil
        }) { item in
            NavigationStack {
                ScrollView {
                    WorkPreviewContent(item: item, repositoryName: repositoryNames[item.id],
                        source: currentArchive?.repositoryObservationsByWorkID[item.id]).padding()
                    Button("Open in GitGrid", systemImage: "doc.text") { previewToOpen = item; accessiblePreview = nil }
                        .buttonStyle(.borderedProminent)
                    if let url = GitHubSourceLink.eligible(item.url, repository: repositoryNames[item.id], kind: item.kind, number: item.number) {
                        Link("Open on GitHub", destination: url).padding()
                        ShareLink(item: url).accessibilityIdentifier("source.share").padding()
                    } else {
                        Text("Source link unavailable").foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Preview")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { accessiblePreview = nil } } }
            }
        }
        .sheet(isPresented: $showProjectSettings) {
            if let project {
                ProjectSettingsSheet(project: project, library: library, sessionManager: sessionManager, cache: cache,
                                     discovery: discovery, workClient: workClient)
            }
        }
        .sheet(isPresented: $showMetrics) {
            if let project = sourceProject, let archive = calendarArchive {
                ProjectMetricsSheet(project: project, archive: archive, sessionManager: sessionManager, refreshWarning: scopeWarning,
                    onThreads: persistThreads, onDetails: persistDetails, initialAttention: pendingAttention)
            }
        }
        .sheet(isPresented: calendarSheetPresented, onDismiss: {
            if let item = pendingActivityItem {
                pendingActivityItem = nil
                selectedItem = item
            }
        }) {
            NavigationStack {
                ActivityCalendarView(events: activityEvents) { workID in
                    pendingActivityItem = archive?.items.first { $0.id == workID }
                    showActivity = false
                }
                .id(activityEvents)
                .navigationTitle("Activity")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showActivity = false } } }
            }
        }
        .sheet(isPresented: $showSourceStatus) {
            NavigationStack {
                List {
                    if let warning = scopeWarning { Text(warning) }
                    ForEach(calendarArchive?.repositories.filter { $0.refreshProblem != nil } ?? [], id: \.id) { repository in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repository.name).font(.headline)
                            WorkSourceStatus(source: repository, identifierPrefix: "activity.repository.\(repository.id)")
                        }
                    }
                    Link("Manage GitHub access", destination: URL(string: "https://github.com/settings/installations")!)
                }
                .navigationTitle("Repository updates")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSourceStatus = false } } }
            }
        }
        .sheet(isPresented: $showActivityFilters) {
            if let activity {
                ActivityFilterSheet(model: activity, selection: $activitySource, filterControls: filterToggles,
                    sessionManager: sessionManager, discovery: discovery, workClient: workClient,
                    onWorkChange: { updateToday() })
            }
        }
        .task {
            if let activity {
                activity.restore()
                updateToday()
                await refreshWork(force: false)
                return
            }
            restore()
            if pendingAttention != nil && archive == nil {
                showMetrics = false
                warning = "The saved signal is unavailable. Refresh the project to inspect it."
                pendingAttention = nil
            }
            await load()
        }
        .onChange(of: showMetrics) { if !showMetrics { pendingAttention = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in updateToday() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in updateToday() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in updateToday() }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            if activity != nil {
                Task { await refreshWork(force: false) }
                return
            }
            restore()
            if ForegroundRefreshSpecification(now: .now, maximumAge: 15 * 60).isSatisfiedBy(observedAt) {
                Task { await load() }
            }
        }
        .onChange(of: project?.repositories) {
            guard let project else { return }
            warning = "Project membership changed; updating its overview."
            observedAt = nil
            if let archive {
                let scoped = archive.restricting(to: Set(project.repositories.map(\.id)))
                self.archive = scoped
                present(scoped.items, now: .now)
            }
            restore()
            if isLoading { refreshPending = true } else { Task { await load() } }
        }
        .onChange(of: activitySource) {
            inspectWork = nil
            if activity?.needsInitialFetch(for: source) == true {
                Task { await refreshWork(force: true) }
            }
        }
        .onChange(of: isLoading) {
            if !isLoading && refreshPending { refreshPending = false; Task { await load() } }
        }
    }

    private func showAccessiblePreview(_ item: GitHubWorkItem) {
        previewOriginID = item.id
        accessiblePreview = item
    }

    private func gridPreview(_ item: GitHubWorkItem) -> GridCellPreview {
        let repository = repositoryNames[item.id]
        let source = currentArchive?.repositoryObservationsByWorkID[item.id]
        var actions = [
            UIAction(title: String(localized: "Preview"), image: UIImage(systemName: "eye")) { _ in showAccessiblePreview(item) },
            UIAction(title: String(localized: "Open in GitGrid"), image: UIImage(systemName: "doc.text")) { _ in selectedItem = item }
        ]
        if let url = GitHubSourceLink.eligible(item.url, repository: repository, kind: item.kind, number: item.number) {
            actions.append(UIAction(title: String(localized: "Open on GitHub"), image: UIImage(systemName: "arrow.up.right.square")) { _ in openURL(url) })
            actions.append(UIAction(title: String(localized: "Copy link"), image: UIImage(systemName: "link")) { _ in UIPasteboard.general.url = url })
            actions.append(UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                sourceToShare = WorkShareTarget(url: url)
            })
        } else {
            actions.append(UIAction(title: String(localized: "Source link unavailable"), attributes: .disabled) { _ in })
        }
        return GridCellPreview(content: {
            WorkPreviewContent(item: item, repositoryName: repository, source: source).padding()
        }, actions: actions, open: { selectedItem = item })
    }

    @MainActor private func openItemAtZoomBoundary(_ item: GitHubWorkItem?) {
        if let item {
            zoomHint = false
            selectedItem = item
        } else {
            zoomHint = !visibleItems.isEmpty
        }
    }

    @MainActor private func changeZoom(_ direction: GridZoomDirection) {
        let next = GridDensity.next(current: effectiveColumns, direction: direction, width: Double(gridWidth), maxCellWidth: 320)
        columns = next
        guard direction == .larger, GridDensity.isAtMaximum(columns: next, width: Double(gridWidth), maxCellWidth: 320) else {
            zoomHint = false
            return
        }
        if visibleItems.count == 1 { selectedItem = visibleItems.first; zoomHint = false }
        else if !visibleItems.isEmpty { zoomHint = true }
    }

    @MainActor private func updateToday() {
        if let currentArchive { present(currentArchive.items, now: .now) }
    }

    @MainActor private func load() async {
        guard let project, !isLoading else { return }
        let requestedRepositories = project.repositories
        let activeRepositories = requestedRepositories.filter { !$0.syncPaused }
        guard !activeRepositories.isEmpty else { hasLoaded = true; warning = nil; return }
        isLoading = true
        defer { isLoading = false }
        let accessToken: String
        do {
            accessToken = try await sessionManager.usableSession(for: project.accountID).accessToken
        } catch is CancellationError { return }
        catch {
            warning = "Could not refresh the GitHub session. Showing saved work."
            return
        }
        let batch: ProjectRefreshResults
        let continuations = Dictionary((archive?.repositories ?? []).compactMap { observation in
            observation.openContinuation.map { (observation.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        do {
            let client = workClient
            let service = GitHubProjectRefresh(tracksOpenContinuation: true, continuations: continuations) { token, repository in
                try await client.load(token: token, repositoryID: repository.id, fullName: repository.fullName,
                    nodeID: repository.nodeID, openContinuation: continuations[repository.id])
            }
            batch = try await service.fetch(token: accessToken, repositories: activeRepositories.map {
                RefreshRepository(id: $0.id, fullName: $0.fullName, nodeID: $0.nodeID)
            })
        } catch { return }
        let results = batch.observations
        let observedRepositories = batch.observedRepositories.map {
            RepositoryReference(id: $0.id, fullName: $0.fullName, isPrivate: $0.isPrivate, nodeID: $0.nodeID)
        }
        guard !Task.isCancelled else { return }
        do {
            guard try await sessionManager.isCurrent(accountID: project.accountID, accessToken: accessToken) else { return }
        } catch { warning = "Could not verify the current GitHub session. Showing saved work."; return }
        guard !Task.isCancelled else { return }
        guard library.projects.first(where: { $0.id == project.id })?.repositories == requestedRepositories else { return }
        var metadataProblem = false
        if !observedRepositories.isEmpty {
            do { try library.reconcile(observed: observedRepositories) }
            catch { metadataProblem = true }
        }
        let now = Date()
        let result: ProjectRefreshPersistence.Result
        do {
            result = try ProjectRefreshPersistence.commit(cache: cache, accountID: project.accountID, projectID: project.id,
                observations: results, fallback: archive, at: now, scope: Set(requestedRepositories.map(\.id)))
        } catch {
            warning = "Saved work could not be read; the refresh was not saved."
            return
        }
        let updated = result.archive
        let complete = result.complete
        let saved = result.saved
        archive = updated
        present(updated.items, now: now)
        if saved && complete { observedAt = now }
        hasLoaded = true
        if !saved { warning = "Updated data could not be saved locally." }
        else if !complete { warning = "Some repositories could not be fully refreshed." }
        else if metadataProblem { warning = "Work updated, but repository metadata could not be saved." }
        else { warning = nil }
    }

    @MainActor private func restore() {
        guard let project else { return }
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = base.appendingPathComponent("GitGrid", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = try WorkCache(url: directory.appendingPathComponent("WorkCache.sqlite"))
            cache = store
            if let snapshot = try store.load(accountID: project.accountID, projectID: project.id) {
                let saved = try ProjectWorkArchive.decode(snapshot.payload).restricting(to: Set(project.repositories.map(\.id)))
                archive = saved
                present(saved.items, now: .now)
                let coversProject = saved.hasCompleteObservation(for: Set(project.repositories.map(\.id)))
                if snapshot.complete && coversProject { observedAt = snapshot.observedAt }
                hasLoaded = true
                if !snapshot.complete || saved.hasRefreshProblems || !coversProject { warning = "Saved work includes incomplete or unsuccessful updates." }
            }
        } catch {
            warning = "Saved work could not be read."
        }
    }

    @MainActor private func persistThreads(_ item: GitHubWorkItem, _ threads: GitHubReviewThreads, _ observedAt: Date) -> Bool {
        if let activity {
            let saved = activity.persistThreads(item, threads: threads, at: observedAt)
            if saved { updateToday() }
            return saved
        }
        guard let project, let cache, let head = item.headRevision else { return false }
        do {
            guard let snapshot = try cache.load(accountID: project.accountID, projectID: project.id) else { return false }
            var stored = try ProjectWorkArchive.decode(snapshot.payload)
            guard stored.updateThreadObservation(itemID: item.id, head: head, threads: threads, at: observedAt) else { return false }
            let payload = try JSONEncoder().encode(stored)
            guard try cache.replacePayload(accountID: project.accountID, projectID: project.id, expected: snapshot, payload: payload) else { return false }
            archive = stored
            if let visible = items.firstIndex(where: { $0.id == item.id && $0.headRevision == head }),
               let updated = items[visible].withReviewThreads(threads, forHead: head, observedAt: observedAt) {
                items[visible] = updated
            }
            return true
        } catch { return false }
    }

    @MainActor private func persistDetails(_ item: GitHubWorkItem, _ details: GitHubWorkDetails) -> Bool {
        if let activity {
            let saved = activity.persistDetails(item, details: details)
            if saved { updateToday() }
            return saved
        }
        guard let project, let cache else { return false }
        do {
            guard let snapshot = try cache.load(accountID: project.accountID, projectID: project.id) else { return false }
            var stored = try ProjectWorkArchive.decode(snapshot.payload)
            guard stored.updateDetails(itemID: item.id, head: item.headRevision, details: details) else { return false }
            let payload = try JSONEncoder().encode(stored)
            guard try cache.replacePayload(accountID: project.accountID, projectID: project.id, expected: snapshot, payload: payload) else { return false }
            archive = stored
            if let index = items.firstIndex(where: { $0.id == item.id }),
               let updated = items[index].withDetails(details, forHead: item.headRevision) { items[index] = updated }
            return true
        } catch { return false }
    }

    @MainActor private func present(_ collected: [GitHubWorkItem], now: Date) {
        let calendar = Calendar.current
        let policy = TodayEligibility(now: now, calendar: calendar)
        var seen = Set<String>()
        items = collected.filter { item in
            guard seen.insert(item.id).inserted else { return false }
            if item.state == "OPEN" { return policy.evaluate(.unfinished) == .eligible }
            if item.state == "MERGED", let merged = item.mergedAt { return policy.evaluate(.completed(at: merged)) == .eligible }
            if item.state == "CLOSED", let closed = item.closedAt { return calendar.isDate(closed, inSameDayAs: now) && closed <= now }
            return true
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
}

private struct WorkInspection {
    let id: String
    let point: CGPoint
}

private struct WorkInspectionBubble: View {
    let item: GitHubWorkItem
    let repository: String?
    let observation: RepositoryWorkObservation?
    let link: URL?
    let close: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                WorkPreviewContent(item: item, repositoryName: repository, source: observation)
                Spacer(minLength: 4)
                Button("Close preview", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly)
            }
            HStack {
                Button("Open in GitGrid", systemImage: "doc.text", action: open)
                    .labelStyle(.iconOnly)
                if let link {
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = link }
                        .labelStyle(.iconOnly)
                    ShareLink(item: link).labelStyle(.iconOnly)
                    Link(destination: link) {
                        Label("Open on GitHub", systemImage: "arrow.up.right.square")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 9, y: 3)
        .accessibilityIdentifier("activity.workPreview")
    }
}

private struct ActivityFilterSheet<Controls: View>: View {
    let model: ActivityModel
    @Binding var selection: String
    let filterControls: Controls
    let sessionManager: GitHubSessionManager
    let discovery: GitHubDiscovery
    let workClient: GitHubWorkClient
    let onWorkChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var projectToEdit: StoredProject?
    @State private var query = ""
    @State private var eraseID: Int64?
    @State private var showErase = false
    @State private var error: String?

    private var sortedRepositories: [Int64] {
        model.repositories.keys.filter { id in
            query.isEmpty || model.repositories[id]?.localizedCaseInsensitiveContains(query) == true
        }.sorted { model.name(for: .repository($0)).localizedStandardCompare(model.name(for: .repository($1))) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Work") { filterControls }
                Section("Source") {
                    choice(.all, symbol: "square.stack.3d.up")
                    ForEach(model.library.projects) { project in
                        choice(.project(project.id), symbol: "folder")
                    }
                    NavigationLink {
                        projectManagement
                    } label: {
                        Label("Manage Projects", systemImage: "folder.badge.gearshape")
                    }
                }
                Section("Repositories") {
                    ForEach(sortedRepositories, id: \.self) { id in
                        choice(.repository(id), symbol: "book.closed")
                            .swipeActions(edge: .trailing) {
                                if model.archive.repositories.contains(where: { $0.id == id }) {
                                    Button("Erase saved work", role: .destructive) {
                                        eraseID = id
                                        showErase = true
                                    }
                                } else if model.forgotten.contains(id) {
                                    Button("Resume sync") {
                                        model.resume(repositoryID: id)
                                        Task { await model.refresh(source: .repository(id), force: true); onWorkChange() }
                                    }.tint(.blue)
                                }
                            }
                    }
                }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .searchable(text: $query, prompt: "Find a repository")
            .navigationTitle("Filters")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Erase saved work from Activity?", isPresented: $showErase, titleVisibility: .visible) {
                Button("Erase saved work", role: .destructive) {
                    guard let eraseID else { return }
                    do {
                        try model.erase(repositoryID: eraseID)
                        error = nil
                        onWorkChange()
                    } catch { self.error = "Could not erase Activity’s saved work." }
                }
            } message: {
                Text("This pauses Activity updates for this repository until you resume them.")
            }
            .sheet(item: $projectToEdit) { project in
                ProjectSettingsSheet(project: project, library: model.library, sessionManager: sessionManager,
                    cache: model.cache, discovery: discovery, workClient: workClient, offersProjectWork: false)
            }
        }
    }

    private var projectManagement: some View {
        List {
            ForEach(model.library.projects) { project in
                Button(project.name, systemImage: "folder") { projectToEdit = project }
            }
            NavigationLink {
                RepositoryDiscoveryPage(sessionManager: sessionManager, accountID: model.library.accountID,
                    account: "connected account", library: model.library, discovery: discovery,
                    workClient: workClient, offersProjectWork: false)
            } label: {
                Label("Choose repositories or manage GitHub access", systemImage: "plus")
            }
        }
        .navigationTitle("Manage Projects")
    }

    private func choice(_ source: ActivitySource, symbol: String) -> some View {
        Button {
            selection = source.saved
        } label: {
            HStack {
                Label(model.name(for: source), systemImage: symbol)
                Spacer()
                if selection == source.saved { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selection == source.saved ? .isSelected : [])
        .accessibilityIdentifier("activity.source.\(source.saved)")
    }
}

private struct ProjectHistoryContext {
    let summary: ProjectWorkSummary
    let items: [GitHubWorkItem]
    let repositories: [RepositoryWorkObservation]
    let observedThrough: Date
    let isSaved: Bool
}

private struct MetricSelection: Identifiable {
    let item: GitHubWorkItem
    let historicalRepositories: [RepositoryWorkObservation]?
    let historicalTime: Date?
    var id: String { item.id }
}

private struct ProjectMetricsSheet: View {
    let project: StoredProject
    let archive: ProjectWorkArchive
    let sessionManager: GitHubSessionManager
    let refreshWarning: String?
    let onThreads: @MainActor (GitHubWorkItem, GitHubReviewThreads, Date) -> Bool
    let onDetails: @MainActor (GitHubWorkItem, GitHubWorkDetails) -> Bool
    let initialAttention: ProjectAttentionOrigin?
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()
    @State private var selectedMetricItem: MetricSelection?
    @State private var showInitialSelection = false
    @State private var initialSelectionOpened = false

    private var summary: ProjectWorkSummary {
        let records = archive.items.map(\.metricRecord)
        let complete = archive.hasCompleteObservation(for: Set(project.repositories.map(\.id))) && !archive.hasRefreshProblems
        return ProjectWorkSummary(records: records, coverageComplete: complete, now: now, calendar: .current)
    }

    private var history: ProjectHistoryContext? {
        let scope = Set(project.repositories.map(\.id))
        if summary.coverageComplete && refreshWarning == nil && !project.repositories.contains(where: \.syncPaused),
           let through = archive.repositories.compactMap(\.observedAt).min(), archive.repositories.count == scope.count {
            return ProjectHistoryContext(summary: ProjectWorkSummary(records: archive.items.map(\.metricRecord), coverageComplete: true,
                now: through, calendar: .current), items: archive.items, repositories: archive.repositories, observedThrough: through, isSaved: false)
        }
        guard let saved = archive.lastCompleteHistory(for: scope), let through = saved.observedThrough else { return nil }
        return ProjectHistoryContext(summary: ProjectWorkSummary(records: saved.items.map(\.metricRecord), coverageComplete: true,
            now: through, calendar: .current), items: saved.items, repositories: saved.repositories, observedThrough: through, isSaved: true)
    }

    private func metricValue(_ metric: ObservedMetric) -> String {
        metric.unavailable == 0 ? "\(metric.count)" : "\(metric.count) · \(metric.unavailable) PRs unknown or partial"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Current Project membership · saved grid filters do not apply")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let refreshWarning {
                        Label(refreshWarning, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    if !summary.coverageComplete {
                        Label("Incomplete repository coverage; counts are observed values.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if project.repositories.contains(where: \.syncPaused) {
                        Label("Some repositories are not synchronizing; counts use saved observations.", systemImage: "pause.circle")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(project.repositories, id: \.id) { repository in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repository.fullName).font(.footnote.weight(.semibold))
                            if repository.syncPaused { Text("Synchronization paused").font(.footnote).foregroundStyle(.secondary) }
                            if let source = archive.repositories.first(where: { $0.id == repository.id }) {
                                WorkSourceStatus(source: source, identifierPrefix: "metrics.repository.\(repository.id)")
                                if source.observedAt == nil { Text("No saved observation").font(.footnote).foregroundStyle(.secondary) }
                            } else {
                                Text("No saved observation").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Current work") {
                    LabeledContent("Open pull requests", value: "\(summary.openPullRequests)")
                    LabeledContent("Draft pull requests", value: "\(summary.draftPullRequests)")
                    LabeledContent("Open issues", value: "\(summary.openIssues)")
                }
                Section("Attention · open PRs") {
                    attentionLink("Failed CI · PRs", metric: summary.failedCI, signal: .failedCI, unit: "pull requests")
                        .accessibilityIdentifier("metrics.failedCI")
                    attentionLink("Changes requested · PRs", metric: summary.changesRequested, signal: .changesRequested, unit: "pull requests")
                    attentionLink("Review requested · PRs", metric: summary.waitingForReview, signal: .reviewRequested, unit: "pull requests")
                    attentionLink("Unresolved threads", metric: summary.unresolvedThreads, signal: .unresolvedThreads, unit: "threads")
                        .accessibilityIdentifier("metrics.unresolvedThreads")
                    attentionLink("PRs with unresolved threads", metric: summary.affectedByThreads, signal: .unresolvedThreads, unit: "pull requests")
                }
                Section("Merged pull requests · 7 local days") {
                    if let history, let days = history.summary.mergedByDay {
                        Text("\(history.isSaved ? "Saved snapshot" : "Observed") through \(history.observedThrough.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("metrics.history.observedThrough")
                        Chart(days) { day in
                            BarMark(x: .value("Day", day.day, unit: .day), y: .value("Merged PRs", day.count))
                                .accessibilityLabel(day.day.formatted(date: .abbreviated, time: .omitted))
                                .accessibilityValue("\(day.count) merged pull requests")
                        }
                        .chartYScale(domain: 0...max(1, days.map(\.count).max() ?? 0))
                        .frame(height: 160)
                        NavigationLink {
                            mergedSelection(days: days, history: history)
                        } label: {
                            LabeledContent("View merged PRs", value: "\(days.reduce(0) { $0 + $1.count })")
                        }
                        .accessibilityIdentifier("metrics.merged.selection")
                        Text("Based on current Project membership and available GitHub observations.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("History is unavailable or incomplete; no zero values are assumed.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Last observed closed issues · 7 local days") {
                    if let history, let closures = history.summary.issueClosures {
                        if history.isSaved {
                            Text("Saved snapshot through \(history.observedThrough.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        issueClosureLink("All currently closed", count: closures.total, reason: nil, history: history)
                        issueClosureLink("Completed", count: closures.completed, reason: .completed, history: history)
                            .accessibilityIdentifier("metrics.issues.completed")
                        issueClosureLink("Not planned", count: closures.notPlanned, reason: .notPlanned, history: history)
                        issueClosureLink("Duplicate", count: closures.duplicate, reason: .duplicate, history: history)
                        issueClosureLink("Other reason", count: closures.other, reason: .other, history: history)
                        issueClosureLink("Reason unavailable", count: closures.unknown, reason: .unknown, history: history)
                        Text("Issues last observed closed, by latest closure in this period; reopened issues and earlier closure events are not included.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("History is unavailable or incomplete; no zero values are assumed.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Project metrics")
            .navigationDestination(isPresented: $showInitialSelection) {
                if let initialAttention {
                    attentionSelection(title: initialAttentionTitle(initialAttention.signal), signal: initialAttention.signal,
                        origin: initialAttention.metric, unit: "pull requests", source: initialAttention)
                }
            }
            .task {
                if initialAttention != nil && !initialSelectionOpened {
                    initialSelectionOpened = true
                    showInitialSelection = true
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $selectedMetricItem) { selection in
                let item = selection.item
                let sourceArchive = selection.historicalRepositories.map { ProjectWorkArchive(repositories: $0) } ?? archive
                let historicalSource = sourceArchive.repositoryObservationsByWorkID[item.id]
                let currentSource = historicalSource.flatMap { old in archive.repositories.first { $0.id == old.id } }
                WorkDetailSheet(item: item, repositoryName: sourceArchive.repositoryNamesByWorkID[item.id], source: currentSource ?? historicalSource,
                    sessionManager: sessionManager, accountID: project.accountID,
                    onThreads: onThreads, onDetails: onDetails, historicalSnapshotAt: selection.historicalTime)
            }
        }
    }

    @MainActor private func select(_ item: GitHubWorkItem, history: ProjectHistoryContext?) {
        let source = history.flatMap { ProjectWorkArchive(repositories: $0.repositories).repositoryObservationsByWorkID[item.id] }
        selectedMetricItem = MetricSelection(item: item, historicalRepositories: history?.repositories,
            historicalTime: history.map { source?.observedAt ?? $0.observedThrough })
    }

    private func attentionLink(_ title: String, metric: ObservedMetric, signal: AttentionSignal, unit: String) -> some View {
        NavigationLink {
            attentionSelection(title: title, signal: signal, origin: metric, unit: unit)
        } label: {
            LabeledContent(title, value: metricValue(metric))
        }
    }

    private func issueClosureLink(_ title: String, count: Int, reason: IssueClosureReason?, history: ProjectHistoryContext) -> some View {
        NavigationLink {
            issueClosureSelection(title: title, reason: reason, history: history)
        } label: {
            LabeledContent(title, value: "\(count)")
        }
    }

    private func issueClosureSelection(title: String, reason: IssueClosureReason?, history: ProjectHistoryContext) -> some View {
        let rule = ClosedIssueInPeriodSpecification(reason: reason, now: history.observedThrough, calendar: .current)
        var seen = Set<String>()
        let selected = history.items.filter { seen.insert($0.id).inserted && rule.isSatisfiedBy($0.metricRecord) }
            .sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }
        let repositoryNames = ProjectWorkArchive(repositories: history.repositories).repositoryNamesByWorkID
        return List {
            Section {
                Text("\(project.name) · current membership · 7 local days through \(history.observedThrough.formatted(date: .abbreviated, time: .shortened))")
                Text("Issues last observed closed, by their latest closure in this period. Saved grid filters do not apply.")
                if let refreshWarning { Text(refreshWarning) }
                ForEach(history.repositories.filter { $0.observedAt != nil }, id: \.id) { repository in
                    if let date = repository.observedAt {
                        Text("\(repository.name): observed \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }.font(.footnote).foregroundStyle(.secondary)
            if selected.isEmpty { Text("No matching issues.").foregroundStyle(.secondary) }
            ForEach(selected) { item in
                Button { select(item, history: history) } label: {
                    VStack(alignment: .leading) {
                        Text(item.title)
                        if let repository = repositoryNames[item.id] {
                            Text("\(repository) · #\(String(item.number))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
    }

    private func initialAttentionTitle(_ signal: AttentionSignal) -> String {
        switch signal {
        case .failedCI: "Failed CI"
        case .unresolvedThreads: "PRs with unresolved threads"
        case .changesRequested: "Changes requested"
        case .reviewRequested: "Review requested"
        }
    }

    private func attentionSelection(title: String, signal: AttentionSignal, origin: ObservedMetric, unit: String,
                                    source: ProjectAttentionOrigin? = nil) -> some View {
        let rule = AttentionSignalSpecification(signal: signal)
        var seen = Set<String>()
        let unique = archive.items.filter { seen.insert($0.id).inserted }
        let selected = unique.filter { rule.isSatisfiedBy($0.metricRecord) }
        let unknown = unique.filter { rule.evaluate($0.metricRecord) == .unknown }.count
        let repositoryNames = archive.repositoryNamesByWorkID
        return List {
            Section {
                Text("\(project.name) · current membership · open pull requests")
                Text("Origin: \(origin.count) \(unit). Selection contains distinct pull requests; saved grid filters do not apply.")
                if let source {
                    Text("Origin snapshot saved \(source.snapshotAt.formatted(date: .abbreviated, time: .shortened)).")
                    if source.partial { Text("The origin observation was partial or had unavailable data.") }
                    if source.repositoryIDs != Set(project.repositories.map(\.id)) {
                        Text("Project membership changed since the origin snapshot; this selection uses current membership.")
                    }
                }
                if let refreshWarning { Text(refreshWarning) }
                if !summary.coverageComplete || unknown > 0 || origin.unavailable > 0 {
                    Label("Evidence is incomplete: \(unknown) PRs cannot be classified; \(origin.unavailable) PRs have unavailable or partial source data, or repository coverage is incomplete.", systemImage: "exclamationmark.triangle")
                }
                ForEach(archive.repositories.filter { $0.observedAt != nil }, id: \.id) { repository in
                    if let date = repository.observedAt {
                        Text("\(repository.name): observed \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }.font(.footnote).foregroundStyle(.secondary)
            if selected.isEmpty {
                Text(unknown > 0 || origin.unavailable > 0 || !summary.coverageComplete ? "No confirmed matches in the observed data." : "No matching pull requests.")
                    .foregroundStyle(.secondary)
            }
            ForEach(selected) { item in
                Button { select(item, history: nil) } label: {
                    VStack(alignment: .leading) {
                        Text(item.title)
                        if let repository = repositoryNames[item.id] {
                            Text("\(repository) · #\(String(item.number))").font(.caption).foregroundStyle(.secondary)
                        } else { Text("#\(String(item.number))").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .navigationTitle(title)
    }

    private func mergedSelection(days: [MergedDay], history: ProjectHistoryContext) -> some View {
        let firstDay = days.first?.day ?? history.observedThrough
        var seen = Set<String>()
        let selected = history.items.filter { item in
            guard seen.insert(item.id).inserted, item.kind == .pullRequest, item.state == "MERGED", let date = item.mergedAt else { return false }
            return date >= firstDay && date <= history.observedThrough
        }.sorted { ($0.mergedAt ?? .distantPast) > ($1.mergedAt ?? .distantPast) }
        let repositoryNames = ProjectWorkArchive(repositories: history.repositories).repositoryNamesByWorkID
        return List {
            Section {
                Text("\(project.name) · current membership · \(firstDay.formatted(date: .abbreviated, time: .omitted))–\(history.observedThrough.formatted(date: .abbreviated, time: .omitted))")
                Text("Observed through \(history.observedThrough.formatted(date: .abbreviated, time: .shortened)).")
                Text("Saved grid filters do not apply to this historical selection.")
                if let refreshWarning { Text(refreshWarning) }
                ForEach(history.repositories.filter { $0.observedAt != nil }, id: \.id) { repository in
                    if let date = repository.observedAt {
                        Text("\(repository.name): observed \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }.font(.footnote).foregroundStyle(.secondary)
            ForEach(selected) { item in
                Button { select(item, history: history) } label: {
                    VStack(alignment: .leading) {
                        Text(item.title)
                        if let repository = repositoryNames[item.id] {
                            Text("\(repository) · #\(String(item.number))").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("#\(String(item.number))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Merged PRs")
    }
}

private struct ProjectSettingsSheet: View {
    let project: StoredProject
    let library: ProjectLibrary
    let sessionManager: GitHubSessionManager
    let cache: WorkCache?
    let discovery: GitHubDiscovery
    let workClient: GitHubWorkClient
    var offersProjectWork = true
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemoval: RepositoryReference?
    @State private var showRemovalConfirmation = false
    @State private var removalError = false
    @State private var pendingErase: RepositoryReference?
    @State private var showEraseConfirmation = false
    @State private var savedWorkError: String?
    private var currentProject: StoredProject { library.projects.first(where: { $0.id == project.id }) ?? project }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(currentProject.repositories, id: \.id) { repository in
                        VStack(alignment: .leading) {
                            HStack {
                                Label(repository.fullName, systemImage: repository.isPrivate ? "lock" : "book.closed")
                                Spacer()
                                if repository.syncPaused {
                                    Button("Resume sync") {
                                        do { try library.setSyncPaused(false, repositoryID: repository.id, projectID: project.id); savedWorkError = nil }
                                        catch { savedWorkError = "Could not resume synchronization." }
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            if repository.syncPaused { Text("Synchronization paused").font(.caption).foregroundStyle(.secondary) }
                        }
                            .accessibilityIdentifier("repository.\(repository.id)")
                            .swipeActions {
                                Button("Remove", role: .destructive) { pendingRemoval = repository; showRemovalConfirmation = true }
                                    .disabled(currentProject.repositories.count <= 1)
                                Button("Erase saved work", role: .destructive) { pendingErase = repository; showEraseConfirmation = true }
                                    .disabled(cache == nil)
                            }
                    }
                    NavigationLink {
                        RepositoryDiscoveryPage(sessionManager: sessionManager, accountID: library.accountID,
                            account: "connected account", library: library, preferredProjectID: project.id,
                            discovery: discovery, workClient: workClient, offersProjectWork: offersProjectWork)
                    } label: {
                        Label("Add Repository", systemImage: "plus")
                    }
                } header: {
                    Text("Repositories")
                } footer: {
                    Text("A Project must contain at least one Repository.")
                }
                if removalError { Text("Could not update the Project.").foregroundStyle(.secondary) }
                if let savedWorkError { Text(savedWorkError).foregroundStyle(.secondary) }
            }
            .navigationTitle(project.name)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Remove Repository from this Project?", isPresented: $showRemovalConfirmation, titleVisibility: .visible) {
                Button("Remove from Project", role: .destructive) {
                    guard let repository = pendingRemoval else { return }
                    do { try library.remove(repositoryID: repository.id, from: project.id); removalError = false }
                    catch { removalError = true }
                    pendingRemoval = nil
                }
            } message: {
                Text("The Repository stays on GitHub and in any other Projects.")
            }
            .confirmationDialog("Erase saved work from this Project?", isPresented: $showEraseConfirmation, titleVisibility: .visible) {
                Button("Erase saved work", role: .destructive) {
                    guard let repository = pendingErase, let cache else { return }
                    do { try library.eraseSavedWork(repositoryID: repository.id, from: project.id, cache: cache); savedWorkError = nil }
                    catch ProjectWorkArchive.RemovalError.unattributedData {
                        savedWorkError = "Some older saved work has no known repository. It was not removed."
                    } catch { savedWorkError = "Could not erase saved work. Check whether synchronization is paused before retrying." }
                    pendingErase = nil
                }
            } message: {
                Text("This removes saved work for this Repository in this Project and pauses synchronization here. GitHub and other Projects are not changed. You can resume synchronization later.")
            }
        }
    }
}

private struct WorkShareTarget: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct WorkShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct WorkGridCell: View {
    let item: GitHubWorkItem
    let repositoryName: String?
    let open: () -> Void
    let preview: () -> Void
    var usesCollectionSelection = false
    @ScaledMetric(relativeTo: .caption) private var detailWidth: CGFloat = 115
    @Environment(\.gridSlotContentOpacity) private var contentOpacity

    private var tint: Color {
        switch item.checkStatus {
        case "ERROR", "FAILURE": .red
        case "PENDING", "EXPECTED": .yellow
        case "SUCCESS": .green
        default: .secondary
        }
    }

    private var reviewIndicator: ReviewIndicator? { ReviewIndicatorDecision().decide(item.metricRecord) }

    private var reviewSymbol: String? {
        switch reviewIndicator {
        case .attention: "exclamationmark.triangle.fill"
        case .requested: "eye"
        case .approved: "checkmark.circle.fill"
        case nil: nil
        }
    }

    private var reviewAccessibility: String {
        switch reviewIndicator {
        case .attention: ", review needs attention"
        case .requested: ", review requested or required"
        case .approved: ", approved with no unresolved review threads"
        case nil: ""
        }
    }

    private var reviewColor: Color {
        switch reviewIndicator {
        case .attention: .orange
        case .approved: .green
        case .requested, nil: .primary
        }
    }

    var body: some View {
        Group {
            if usesCollectionSelection {
                card
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open() }
            } else {
                Button(action: open) { card }
                    .buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("work.\(item.id)")
        .accessibilityLabel((repositoryName.map { "\($0), " } ?? "Repository unavailable, ") + (item.kind == .pullRequest
            ? "Pull request \(item.number), \(item.title), \(item.state)\(item.isDraft ? ", draft" : ""), CI \(item.checkStatus ?? "unavailable")\(reviewAccessibility)"
            : "Issue \(item.number), \(item.title), \(item.state)"))
        .accessibilityAction(named: Text("Preview"), preview)

    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(tint.opacity(0.25))
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 320)
            .overlay {
                GeometryReader { geometry in
                    cardContent(width: geometry.size.width)
                }
                .clipped()
            }
    }

    private func cardContent(width: CGFloat) -> some View {
        let threshold = min(220, detailWidth)
        let reveal = min(1, max(0, (width - threshold * 0.75) / (threshold * 0.5)))
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 2) {
                Image(systemName: item.kind == .pullRequest ? "arrow.trianglehead.pull" : "circle.dotted")
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                if item.state == "MERGED" { Image(systemName: "arrow.trianglehead.merge") }
                else if item.state == "CLOSED" { Image(systemName: "xmark.circle") }
                else if item.state != "OPEN" { Text("?") }
                if let reviewSymbol {
                    Image(systemName: reviewSymbol).foregroundStyle(reviewColor).accessibilityHidden(true)
                }
            }
            .font(.caption2)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Spacer(minLength: 0)
                Text("#\(String(item.number))")
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.55).allowsTightening(true)
                    .layoutPriority(1)
                if reveal > 0 {
                    Text(item.state).font(.caption2).lineLimit(1).opacity(reveal)
                }
            }
            if reveal > 0 {
                Text(item.title).font(.caption).lineLimit(3).opacity(reveal)
            }
        }
        .padding(6)
        .foregroundStyle(.primary)
        .opacity(contentOpacity)
    }

}

private struct WorkPreviewContent: View {
    let item: GitHubWorkItem
    let repositoryName: String?
    let source: RepositoryWorkObservation?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(.headline)
            Text("\(item.kind == .issue ? "Issue" : "Pull request") #\(String(item.number)) · \(item.state)").foregroundStyle(.secondary)
            Text(repositoryName ?? "Repository unavailable").font(.subheadline).foregroundStyle(.secondary)
            if item.kind == .pullRequest { WorkSignalDetails(item: item) }
            if let details = item.details {
                if let type = details.issueContext?.type { LabeledContent("Issue type", value: type) }
                if let count = details.issueContext?.commentCount { LabeledContent("Comments", value: "\(count)") }
                if let body = details.body, !body.isEmpty {
                    Text(verbatim: body).lineLimit(5).accessibilityIdentifier("preview.description")
                }
                Text("Details observed \(details.observedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            WorkSourceStatus(source: source, identifierPrefix: "preview")
        }
    }
}

private struct WorkSourceStatus: View {
    let source: RepositoryWorkObservation?
    let identifierPrefix: String
    var body: some View {
        if let source {
            if let problem = source.refreshProblem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(identifierPrefix).sourceProblem")
            }
            if let date = source.observedAt {
                if source.complete {
                    Text("Last complete observation \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("\(identifierPrefix).sourceObservedAt")
                } else {
                    Text("Partial observation \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("\(identifierPrefix).sourceObservedAt")
                }
            }
        }
    }
}

private struct WorkDetailSheet: View {
    let item: GitHubWorkItem
    let repositoryName: String?
    let source: RepositoryWorkObservation?
    let sessionManager: GitHubSessionManager
    let accountID: Int64
    let onThreads: @MainActor (GitHubWorkItem, GitHubReviewThreads, Date) -> Bool
    let onDetails: @MainActor (GitHubWorkItem, GitHubWorkDetails) -> Bool
    var historicalSnapshotAt: Date? = nil
    var allowsLiveUpdates = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var expandedThreads: GitHubReviewThreads?
    @State private var threadError = false
    @State private var loadingThreads = false
    @State private var threadObservedAt: Date?
    @State private var storageError = false
    @State private var details: GitHubWorkDetails?
    @State private var detailError = false
    @State private var loadingDetails = false
    @State private var loadingLinks = false
    @State private var linkError = false
    @State private var linkPageLimit = 10
    @State private var loadingRelation: GitHubIssueRelationKind?
    @State private var relationError: GitHubIssueRelationKind?
    @State private var relationPageLimits: [GitHubIssueRelationKind: Int] = [:]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let historicalSnapshotAt {
                        Text("Saved observation through \(historicalSnapshotAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(item.title).font(.headline)
                    LabeledContent("Number", value: "#\(item.number)")
                    LabeledContent("Repository", value: repositoryName ?? "Unavailable")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Repository, \(repositoryName ?? "Unavailable")")
                        .accessibilityIdentifier("work.repository")
                    LabeledContent(historicalSnapshotAt == nil ? "State" : "State at observation", value: item.state)
                    LabeledContent("Updated", value: item.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    WorkSourceStatus(source: source, identifierPrefix: "detail")
                    if source?.refreshProblem != nil {
                        Link("Manage GitHub access", destination: URL(string: "https://github.com/settings/installations")!)
                            .accessibilityIdentifier("detail.manageAccess")
                    }
                    if item.state != "OPEN", let closedAt = item.closedAt { LabeledContent("Closed", value: closedAt.formatted(date: .abbreviated, time: .shortened)) }
                    if item.kind == .issue && item.state == "CLOSED" {
                        LabeledContent("Closure reason", value: issueClosureLabel(item.closureReason))
                    }
                    if item.kind == .pullRequest && item.isDraft { Text("Draft").foregroundStyle(.secondary) }
                    if item.kind == .pullRequest {
                        WorkSignalDetails(item: item, threadsOverride: expandedThreads, observedAtOverride: threadObservedAt)
                        if loadingThreads { ProgressView("Loading review threads") }
                        if threadError { Text("Could not complete the thread count. Refresh the project and try again.").foregroundStyle(.secondary) }
                    }
                    if storageError { Text("Updated details could not be saved locally.").foregroundStyle(.secondary) }
                }
                if let details = details ?? item.details {
                    WorkDescriptionDetails(details: details)
                    if item.kind == .issue {
                        IssueRelationshipDetails(relationships: details.issueRelationships, loading: loadingLinks,
                            canLoad: historicalSnapshotAt == nil && allowsLiveUpdates && !loadingDetails && loadingRelation == nil, loadError: linkError,
                            loadingRelation: loadingRelation, relationError: relationError,
                            onLoadMore: { Task { await loadMoreLinks() } },
                            onLoadRelation: { kind in Task { await loadMoreRelation(kind) } })
                    }
                }
                if loadingDetails { ProgressView("Loading details") }
                if detailError {
                    Text((details ?? item.details) == nil ? "Details could not be loaded." : "Could not update details. Showing saved details.")
                        .foregroundStyle(.secondary)
                    Button("Retry details", systemImage: "arrow.clockwise") { Task { await loadDetails() } }
                        .disabled(loadingDetails)
                        .accessibilityIdentifier("detail.retry")
                }
                if let url = GitHubSourceLink.eligible(item.url, repository: repositoryName, kind: item.kind, number: item.number) {
                    Button("Open on GitHub", systemImage: "arrow.up.right.square") { openURL(url) }
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = url }
                    ShareLink(item: url).accessibilityIdentifier("source.share")
                } else {
                    Text("Source link unavailable").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(item.kind == .pullRequest ? "Pull Request" : "Issue")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: allowsLiveUpdates) {
                guard allowsLiveUpdates, historicalSnapshotAt == nil else { return }
                async let detail: Void = loadDetails()
                async let threads: Void = loadThreadsIfNeeded()
                _ = await (detail, threads)
            }
        }
    }

    private func issueClosureLabel(_ reason: String?) -> String {
        switch reason {
        case "COMPLETED": "Completed"
        case "NOT_PLANNED": "Not planned"
        case "DUPLICATE": "Duplicate"
        case nil, "": "Unavailable"
        default: reason ?? "Unavailable"
        }
    }

    @MainActor private func loadDetails() async {
        guard allowsLiveUpdates, !loadingDetails else { return }
        loadingDetails = true
        detailError = false
        defer { loadingDetails = false }
        do {
            let credential = try await sessionManager.usableSession(for: accountID)
            let result = try await GitHubWorkDetailClient().load(token: credential.accessToken, id: item.id, kind: item.kind, expectedHead: item.headRevision)
            try Task.checkCancellation()
            guard try await sessionManager.isCurrent(accountID: accountID, accessToken: credential.accessToken) else { throw SessionRefreshError.sessionChanged }
            try Task.checkCancellation()
            details = result
            if !onDetails(item, result) { storageError = true }
        } catch is CancellationError {
        } catch { detailError = true }
    }

    @MainActor private func loadThreadsIfNeeded() async {
        guard allowsLiveUpdates, item.kind == .pullRequest, item.reviewThreads?.isComplete == false,
              let head = item.headRevision else { return }
        loadingThreads = true
        defer { loadingThreads = false }
        do {
            let credential = try await sessionManager.usableSession(for: accountID)
            let result = try await GitHubReviewThreadsClient().load(token: credential.accessToken, pullRequestID: item.id, expectedHead: head)
            try Task.checkCancellation()
            guard try await sessionManager.isCurrent(accountID: accountID, accessToken: credential.accessToken) else { throw SessionRefreshError.sessionChanged }
            try Task.checkCancellation()
            let now = Date()
            expandedThreads = result
            threadObservedAt = now
            if !onThreads(item, result, now) { storageError = true }
        } catch is CancellationError {
        } catch {
            threadError = true
        }
    }

    @MainActor private func loadMoreLinks() async {
        guard allowsLiveUpdates, !loadingLinks, !loadingDetails, loadingRelation == nil else { return }
        loadingLinks = true
        linkError = false
        defer { loadingLinks = false }
        do {
            let credential = try await sessionManager.usableSession(for: accountID)
            let links = try await GitHubWorkDetailClient().loadIssuePullRequestReferences(token: credential.accessToken, id: item.id, maxPages: linkPageLimit)
            try Task.checkCancellation()
            guard try await sessionManager.isCurrent(accountID: accountID, accessToken: credential.accessToken) else { throw SessionRefreshError.sessionChanged }
            try Task.checkCancellation()
            guard let updated = (details ?? item.details)?.replacingPullRequestReferences(links) else { linkError = true; return }
            details = updated
            if !links.isComplete || links.manualLinksComplete == false { linkPageLimit += 10 }
            if !onDetails(item, updated) { storageError = true }
        } catch is CancellationError {
        } catch { linkError = true }
    }

    @MainActor private func loadMoreRelation(_ kind: GitHubIssueRelationKind) async {
        guard allowsLiveUpdates, loadingRelation == nil, !loadingLinks, !loadingDetails else { return }
        loadingRelation = kind
        relationError = nil
        defer { loadingRelation = nil }
        do {
            let credential = try await sessionManager.usableSession(for: accountID)
            let limit = relationPageLimits[kind] ?? 10
            let page = try await GitHubWorkDetailClient().loadIssueRelation(token: credential.accessToken, id: item.id, kind: kind, maxPages: limit)
            try Task.checkCancellation()
            guard try await sessionManager.isCurrent(accountID: accountID, accessToken: credential.accessToken) else { throw SessionRefreshError.sessionChanged }
            try Task.checkCancellation()
            guard let updated = (details ?? item.details)?.replacingIssueRelation(page, kind: kind) else { relationError = kind; return }
            details = updated
            if !page.isComplete { relationPageLimits[kind] = limit + 10 }
            if !onDetails(item, updated) { storageError = true }
        } catch is CancellationError {
        } catch { relationError = kind }
    }
}

private struct IssueRelationshipDetails: View {
    let relationships: GitHubIssueRelationships?
    let loading: Bool
    let canLoad: Bool
    let loadError: Bool
    let loadingRelation: GitHubIssueRelationKind?
    let relationError: GitHubIssueRelationKind?
    let onLoadMore: () -> Void
    let onLoadRelation: (GitHubIssueRelationKind) -> Void

    var body: some View {
        Section("Parent issue") {
            if let parent = relationships?.parent {
                issueLink(parent)
            } else if relationships?.parentObserved == true {
                Text("No parent issue").foregroundStyle(.secondary)
            } else {
                Text("Parent issue unavailable").foregroundStyle(.secondary)
            }
        }
        relationSection("Blocked by", page: relationships?.blockedBy, kind: .blockedBy)
        relationSection("Blocking", page: relationships?.blocking, kind: .blocking)
        relationSection("Direct sub-issues", page: relationships?.subIssues, kind: .subIssues)
        Section("Linked pull requests") {
            if let page = relationships?.pullRequests {
                ForEach(page.items) { pull in
                    if let url = GitHubSourceLink.eligible(pull.url, repository: pull.repository, kind: .pullRequest, number: pull.number) {
                        Link(destination: url) { pullDescription(pull) }
                    } else {
                        VStack(alignment: .leading) {
                            pullDescription(pull)
                            Text("Source link unavailable").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !page.isComplete { Text("Some cross-references are not shown.").foregroundStyle(.secondary) }
                if page.manualLinksComplete == false { Text("Some manually linked pull requests are not shown.").foregroundStyle(.secondary) }
                if page.manualLinksComplete == nil { Text("Manual links unavailable.").foregroundStyle(.secondary) }
                if !page.isComplete || page.manualLinksComplete != true {
                    Button("Load more pull request links", action: onLoadMore)
                        .disabled(loading || !canLoad)
                        .accessibilityIdentifier("issue.loadMoreLinks")
                }
                if loading { ProgressView("Loading links") }
                if loadError { Text("Could not load more links. Showing saved results.").foregroundStyle(.secondary) }
                if let observedAt = page.observedAt {
                    Text("Links observed \(observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if page.isComplete && page.manualLinksComplete == true && page.items.isEmpty {
                    Text("No linked pull requests observed.").foregroundStyle(.secondary)
                }
            } else { Text("Pull request links unavailable.").foregroundStyle(.secondary) }
        }
    }

    private func relationSection(_ title: String, page: GitHubIssueRelationPage?, kind: GitHubIssueRelationKind) -> some View {
        Section(title) {
            if let page {
                LabeledContent("Reported total", value: "\(page.total)")
                if kind == .subIssues {
                    if let closed = page.closedCount { LabeledContent("Closed sub-issues", value: "\(closed)").accessibilityIdentifier("issue.closedSubIssues") }
                    else { Text("Closed sub-issue count unavailable.").foregroundStyle(.secondary) }
                }
                ForEach(page.items) { issue in issueLink(issue) }
                if !page.isComplete {
                    Text("Some related issues are not shown.").foregroundStyle(.secondary)
                    Button("Load more \(title)") { onLoadRelation(kind) }
                        .disabled(!canLoad || loading || loadingRelation != nil)
                        .accessibilityIdentifier("issue.loadRelation.\(kind.rawValue)")
                }
                if loadingRelation == kind { ProgressView("Loading related issues") }
                if relationError == kind { Text("Could not load more related issues. Showing saved results.").foregroundStyle(.secondary) }
                if let observedAt = page.observedAt {
                    Text("Relations observed \(observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Relationships unavailable").foregroundStyle(.secondary)
            }
        }
    }

    private func issueLink(_ issue: GitHubIssueReference) -> some View {
        Group {
            if let url = GitHubSourceLink.eligible(issue.url, repository: issue.repository, kind: .issue, number: issue.number) {
                Link(destination: url) { issueDescription(issue) }
            } else {
                VStack(alignment: .leading) {
                    issueDescription(issue)
                    Text("Source link unavailable").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func issueDescription(_ issue: GitHubIssueReference) -> some View {
        VStack(alignment: .leading) {
            Text(issue.title)
            Text("\(issue.repository) · #\(String(issue.number)) · \(issue.state)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func pullDescription(_ pull: GitHubPullRequestReference) -> some View {
        VStack(alignment: .leading) {
            Text(pull.title)
            Text("\(pull.repository) · #\(String(pull.number)) · \(pull.state)").font(.caption).foregroundStyle(.secondary)
            if pull.crossReferenced ?? true {
                Text(pull.willCloseTarget ? "Cross-reference · closes this issue on merge" : "Cross-reference")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if pull.manuallyLinked == true { Text("Manually linked on GitHub").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct WorkDescriptionDetails: View {
    let details: GitHubWorkDetails
    var body: some View {
        Section("Context") {
            if let author = details.author { LabeledContent("Author", value: author) }
            if let created = details.createdAt { LabeledContent("Created", value: created.formatted(date: .abbreviated, time: .shortened)) }
            if let issue = details.issueContext {
                if let repository = issue.repository { LabeledContent("Repository", value: repository) }
                if let type = issue.type { LabeledContent("Issue type", value: type) }
                if let names = issue.assignees {
                    if names.isEmpty && issue.assigneesComplete == true { LabeledContent("Assignees", value: "None") }
                    else if !names.isEmpty { LabeledContent("Assignees", value: names.joined(separator: ", ")).accessibilityIdentifier("issue.assignees") }
                }
                if issue.assigneesComplete == false { Text("Some assignees are not shown.").foregroundStyle(.secondary) }
                if let milestone = issue.milestone { LabeledContent("Milestone", value: milestone).accessibilityIdentifier("issue.milestone") }
                if let count = issue.commentCount { LabeledContent("Comments", value: "\(count)") }
                if let count = issue.participantCount { LabeledContent("Participants", value: "\(count)") }
                if let date = issue.lastCommentAt { LabeledContent("Last comment", value: date.formatted(date: .abbreviated, time: .shortened)) }
            }
            if let base = details.baseRepository { LabeledContent("Target repository", value: base) }
            if let head = details.headRepository { LabeledContent("Source repository", value: head) }
            if let base = details.baseBranch { LabeledContent("Target branch", value: base) }
            if let head = details.headBranch { LabeledContent("Source branch", value: head) }
            if let labels = details.labels, !labels.isEmpty { LabeledContent("Labels", value: labels.joined(separator: ", ")) }
            if details.labelsComplete == false { Text("Some labels are not shown.").foregroundStyle(.secondary) }
            if let count = details.additions { LabeledContent("Added lines", value: "\(count)") }
            if let count = details.deletions { LabeledContent("Deleted lines", value: "\(count)") }
            if let count = details.changedFiles { LabeledContent("Changed files", value: "\(count)") }
            if let count = details.commits { LabeledContent("Commits", value: "\(count)") }
            Text("Details observed \(details.observedAt.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary)
        }
        if let body = details.body, !body.isEmpty {
            Section("Description") { Text(verbatim: body).textSelection(.enabled) }
        }
    }
}

private struct WorkSignalDetails: View {
    let item: GitHubWorkItem
    let threadsOverride: GitHubReviewThreads?
    let observedAtOverride: Date?

    init(item: GitHubWorkItem, threadsOverride: GitHubReviewThreads? = nil, observedAtOverride: Date? = nil) {
        self.item = item
        self.threadsOverride = threadsOverride
        self.observedAtOverride = observedAtOverride
    }

    var body: some View {
        LabeledContent("CI", value: item.checkStatus ?? "Unavailable")
        if let counts = item.checkCounts {
            LabeledContent("Checks (GitHub rollup)", value: "\(counts.red) failed · \(counts.yellow) pending · \(counts.green) passed · \(counts.total) total")
            if counts.other > 0 { LabeledContent("Other check results", value: "\(counts.other)") }
            if !counts.isComplete { Text("Check counts may be incomplete.").foregroundStyle(.secondary) }
        } else {
            Text("Check counts unavailable.").foregroundStyle(.secondary)
        }
        LabeledContent("Review", value: item.reviewDecision ?? "Unavailable")
        if let count = item.reviewRequestCount { LabeledContent("Review requests", value: "\(count)") }
        if let threads = threadsOverride ?? item.reviewThreads {
            LabeledContent("Review threads", value: "\(threads.total)")
            LabeledContent(threads.isComplete ? "Unresolved" : "Unresolved observed (partial)", value: "\(threads.observedUnresolved)")
            if let date = observedAtOverride ?? item.reviewThreadObservedAt {
                Text("Threads observed \(date.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text("Review thread counts unavailable.").foregroundStyle(.secondary)
        }
    }
}
