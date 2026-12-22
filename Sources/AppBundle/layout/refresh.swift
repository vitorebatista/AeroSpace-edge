import AppKit
import Common

@MainActor
private(set) var activeRefreshTask: Task<(), any Error>? = nil

@MainActor
private var enumerationRetryTask: Task<(), Never>? = nil
@MainActor
private var consecutiveEnumerationRetries = 0

/// Schedule a delayed complete refresh session because some app didn't respond to the window
/// enumeration request in time. Debounced (at most one pending retry), with exponential backoff
/// capped at 30 seconds so a permanently unresponsive app can't cause a refresh storm. #1615
@MainActor
private func scheduleEnumerationRetry() {
    if enumerationRetryTask != nil { return }
    let delaySeconds = min(1 << min(consecutiveEnumerationRetries, 5), 30)
    consecutiveEnumerationRetries += 1
    enumerationRetryTask = Task.startUnstructured { @MainActor in
        defer { enumerationRetryTask = nil }
        try? await Task.sleep(for: .seconds(delaySeconds))
        if Task.isCancelled { return }
        scheduleCancellableCompleteRefreshSession(.ax("windowsEnumerationRetry"))
    }
}

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    if screenSleepWakeInProgress { return }
    activeRefreshTask?.cancel()
    let prev = activeRefreshTask
    activeRefreshTask = Task.startUnstructured { @MainActor in
        _ = await prev?.result
        try checkCancellation(.cancellable)
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
        )
    }
}

@MainActor
func cancelCancellableCompleteRefreshSession() {
    activeRefreshTask?.cancel()
    activeRefreshTask = nil
}

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
    if screenSleepWakeInProgress { return }
    invalidateWindowLevelCache()
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
            // updateFocusCache reveals a focused window's workspace, so inspect visibility first.
            let shouldOptimisticallyPreLayout =
                optimisticallyPreLayoutWorkspaces && (nativeFocused?.nodeWorkspace.map { !$0.isVisible } ?? true)
            updateFocusCache(nativeFocused)

            if shouldLayoutWorkspaces && shouldOptimisticallyPreLayout { try await layoutWorkspaces() }

            await refreshModel_nonCancellable()
            try await refresh()
            gcMonitors()

            updateTrayText()
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason()
            normalizeContainers() // normalizeLayoutReason might have attached and detached windows
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
        }
    }
    switch res {
        case .success(()): break
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    invalidateWindowLevelCache()
    return try await $refreshSessionEvent.withValue(event) {
        let nativeFocused = try await getNativeFocusedWindow(.cancellable)
        if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
        updateFocusCache(nativeFocused)
        let focusBefore = globalFocus.windowOrNil

        await refreshModel_nonCancellable()
        let result = try await body()
        await refreshModel_nonCancellable()

        let focusAfter = globalFocus.windowOrNil

        updateTrayText()
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse { try await layoutWorkspaces() }
        if focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        // Unconditional, .startup included (except focus-follows-mouse sessions). This session cancelled whatever
        // refresh was pending when it started (see the top of this function), and during startup that is routinely a
        // real one: restorePersistedLayout() awaits for a long time, and every app that finishes
        // launching in that window schedules a refresh which this session then throws away.
        // Dropping the follow-up here would leave those windows unregistered until some later,
        // unrelated event happens to trigger a refresh. (fork c0c8ff18)
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

enum RunSessionGuard: Sendable {
    case forceRun

    @MainActor
    static var isServerEnabled: Self? { TrayMenuModel.shared.isEnabled ? forceRun : nil }
    @MainActor
    static func isServerEnabled(orIsEnableCommand command: (any Command)?) -> Self? {
        command is EnableCommand ? .forceRun : .isServerEnabled
    }
    @MainActor
    static func checkServerIsEnabledOrDie(fileId: MyFileId = #myFileId) -> Self {
        .isServerEnabled ?? dieT("server is disabled", fileId: fileId)
    }
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        gcMonitors() // Must go first. Light sessions and refresh() must not see stale monitors
        Workspace.garbageCollectUnusedWorkspaces()
        Workspace.forceAssignWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
    }
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping: [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>] = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.compactMap(\.valueOrNilIfTimeout).flatMap(\.keys).toSet()
    let timedOutApps = mapping.filter { $0.value == .timeout }.keys.toSet()
    if !timedOutApps.isEmpty {
        // Some app didn't respond to the window enumeration request in time (e.g. the system is
        // under load during boot). Its known windows are kept, but without a retry its new windows stay
        // undetected until the next AX event, which on an idle system may never come. #1615 (fork #87)
        scheduleEnumerationRetry()
    } else {
        consecutiveEnumerationRetries = 0
    }

    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) && !timedOutApps.contains(window.macApp) {
            window.lifeStatus = .dead
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }
    // Registering a window needs two AX reads (its rect and its window type), and those are plain
    // reads with no tree involvement, so issue them for every not-yet-known window up front: each
    // app answers on its own AX thread, so N apps overlap instead of queueing behind each other on
    // the main actor. The loop below then binds windows into the tree in exactly the same order as
    // before, and no longer blocks on AX at all. At startup every window is new, which is where the
    // serialization used to cost the most. (fork 62e757a1)
    let snapshots = try await MacWindow.prefetchAxSnapshots(mapping)
    for (app, windows) in mapping {
        for (windowId, lifeStatus) in windows.valueOrNilIfTimeout ?? [:] {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app, snapshot: snapshots[windowId])?.lifeStatus = lifeStatus
        }
    }

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
}

func refreshObs(_: AXObserver, _: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    Task.startUnstructured { @MainActor in
        if !TrayMenuModel.shared.isEnabled { return }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

/// Which bottom corner should a hidden window of `monitorRect` be parked at?
///
/// The two corners spill in DIFFERENT directions (see MacWindow.hideInCorner):
///  - bottomRight: the window's top-left sits at the corner and its body extends RIGHT and DOWN
///  - bottomLeft:  the window's body extends LEFT and DOWN
/// so which corner is safer depends entirely on where the other displays are. The original
/// scoring only probed six points around each corner, never the body — a large window (Spotify is
/// 2550x1067 on this machine) therefore scored "invisible" while a slice of it sat on a
/// neighbouring display, which shows up as a flicker of another workspace that depends purely on
/// display geometry.
///
/// Pure over rects so the decision is unit testable with synthetic display arrangements.
func optimalHideCorner(monitorRect: Rect, allMonitorRects: [Rect]) -> OptimalHideCorner {
    let xOff = monitorRect.width * 0.1
    let yOff = monitorRect.height * 0.1
    let brc = monitorRect.bottomRightCorner
    let blc = monitorRect.bottomLeftCorner

    let brc1 = brc + Point(x: 2, y: -yOff)
    let brc2 = brc + Point(x: -xOff, y: 2)
    let brc3 = brc + Point(x: 2, y: 2)

    let blc1 = blc + Point(x: -2, y: -yOff)
    let blc2 = blc + Point(x: xOff, y: 2)
    let blc3 = blc + Point(x: -2, y: 2)

    func contains(_ rect: Rect, _ point: Point) -> Int { rect.contains(point) ? 1 : 0 }
    let important = 10

    // How many OTHER displays the parked body would reach.
    func spillCount(_ corner: Point, extendsRight: Bool) -> Int {
        allMonitorRects.count(where: { other in
            guard other.topLeftCorner != monitorRect.topLeftCorner else { return false }
            let xReached = extendsRight
                ? other.bottomRightCorner.x > corner.x      // body runs to the right of the corner
                : other.topLeftCorner.x < corner.x           // body runs to the left of the corner
            return xReached && other.bottomRightCorner.y > corner.y   // ...and below it
        })
    }

    let blcScore = allMonitorRects.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) }
        + important * spillCount(blc, extendsRight: false)
    let brcScore = allMonitorRects.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
        + important * spillCount(brc, extendsRight: true)

    // Tie keeps bottom-right, i.e. exactly the previous behaviour when no corner is safe.
    return blcScore < brcScore ? .bottomLeftCorner : .bottomRightCorner
}

@MainActor
private func layoutWorkspaces() async throws {
    if screenSleepWakeInProgress { return }
    if !TrayMenuModel.shared.isEnabled {
        for workspace in Workspace.all {
            workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        FocusedWindowBorderPanel.shared.hide()
        return
    }
    let monitors = globalUnsortedMonitorInfos
    var monitorToOptimalHideCorner: [Point: OptimalHideCorner] = [:]
    let allRects = monitors.map(\.rect)
    for monitor in monitors {
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] =
            optimalHideCorner(monitorRect: monitor.rect, allMonitorRects: allRects)
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.visibleWorkspace
        workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
        try await workspace.layoutWorkspace()
    }
    // unhide sticky windows from non-visible workspaces
    for workspace in Workspace.all where !workspace.isVisible {
        for window in workspace.allLeafWindowsRecursive {
            let macWindow = window as! MacWindow
            if macWindow.isSticky { macWindow.unhideFromCorner() }
        }
    }
    // hide non-sticky windows from non-visible workspaces
    for workspace in Workspace.all where !workspace.isVisible {

        // hotfix: A concurrent refresh session may garbage collect the workspace while this loop is suspended
        // todo: drop this hotfix after we linearize all sessions
        guard let monitorInfo = workspace.nodeMonitorInfo else { continue }

        let corner = monitorToOptimalHideCorner[monitorInfo.rect.topLeftCorner] ?? .bottomRightCorner
        for window in workspace.allLeafWindowsRecursive {
            let macWindow = window as! MacWindow
            if macWindow.isSticky { continue }
            try await macWindow.hideInCorner(corner) // todo as!
        }
    }

    await refreshFocusedWindowBorder()
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
