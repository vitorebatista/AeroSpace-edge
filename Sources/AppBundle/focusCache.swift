import Common

private let clock = ContinuousClock()

struct NativeFocusRaceProtection {
    // macOS chooses a replacement focused window asynchronously after a close.
    // Ignore only the short cross-workspace fallout of that choice.
    static let closeProtectionDuration: Duration = .milliseconds(250)
    // App activation can arrive just before the window-created notification.
    // Give the new window time to be registered on the current workspace.
    static let appActivationGraceDuration: Duration = .milliseconds(150)
    // Launch Services and launchers such as Raycast can emit delayed app
    // activations well after a new window is visible.  An explicit workspace
    // command is newer user intent and must win over that startup fallout.
    static let workspaceSwitchProtectionDuration: Duration = .seconds(3)
    // focus-follows-app-activation = 'smart': a mouse click this recent
    // (Dock, notification banner, window on another monitor) marks a
    // cross-workspace activation as user-initiated. Without it, the
    // activation is treated as focus stealing and suppressed.
    static let userClickIntentDuration: Duration = .seconds(1)

    private struct ProtectedClose {
        let workspaceName: String
        let expiresAt: ContinuousClock.Instant
    }

    private struct AppActivation {
        let appPid: Int32
        let expiresAt: ContinuousClock.Instant
    }

    private struct ProtectedWorkspaceSwitch {
        let workspaceName: String
        let expiresAt: ContinuousClock.Instant
    }

    private var protectedClose: ProtectedClose?
    private var appActivation: AppActivation?
    private var protectedWorkspaceSwitch: ProtectedWorkspaceSwitch?
    private var lastUserClick: ContinuousClock.Instant?

    mutating func recordWindowClose(
        workspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) {
        protectedClose = ProtectedClose(
            workspaceName: workspaceName,
            expiresAt: now.advanced(by: Self.closeProtectionDuration),
        )
    }

    mutating func recordAppActivation(
        appPid: Int32,
        now: ContinuousClock.Instant = clock.now,
    ) {
        appActivation = AppActivation(
            appPid: appPid,
            expiresAt: now.advanced(by: Self.appActivationGraceDuration),
        )
    }

    mutating func clearAppActivation(appPid: Int32) {
        if appActivation?.appPid == appPid {
            appActivation = nil
        }
    }

    mutating func recordWorkspaceSwitch(
        workspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) {
        protectedWorkspaceSwitch = ProtectedWorkspaceSwitch(
            workspaceName: workspaceName,
            expiresAt: now.advanced(by: Self.workspaceSwitchProtectionDuration),
        )
    }

    mutating func clearWorkspaceSwitch() {
        protectedWorkspaceSwitch = nil
    }

    mutating func recordUserClick(now: ContinuousClock.Instant = clock.now) {
        lastUserClick = now
    }

    func shouldSuppressAppSelfActivation(
        currentWorkspaceName: String,
        nativeWorkspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) -> Bool {
        if nativeWorkspaceName == currentWorkspaceName { return false }
        guard let lastUserClick else { return true }
        return now >= lastUserClick.advanced(by: Self.userClickIntentDuration)
    }

    func shouldSuppressAfterWorkspaceSwitch(
        currentWorkspaceName: String,
        nativeWorkspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) -> Bool {
        guard let protectedWorkspaceSwitch,
              now < protectedWorkspaceSwitch.expiresAt
        else { return false }
        return protectedWorkspaceSwitch.workspaceName == currentWorkspaceName &&
            nativeWorkspaceName != currentWorkspaceName
    }

    func shouldSuppressAfterClose(
        currentWorkspaceName: String,
        nativeWorkspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) -> Bool {
        guard let protectedClose, now < protectedClose.expiresAt else { return false }
        return protectedClose.workspaceName == currentWorkspaceName &&
            nativeWorkspaceName != currentWorkspaceName
    }

    func appActivationDelay(
        appPid: Int32,
        currentWorkspaceName: String,
        nativeWorkspaceName: String,
        now: ContinuousClock.Instant = clock.now,
    ) -> Duration? {
        guard let appActivation,
              appActivation.appPid == appPid,
              now < appActivation.expiresAt,
              nativeWorkspaceName != currentWorkspaceName
        else { return nil }
        return now.duration(to: appActivation.expiresAt)
    }
}

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil
@MainActor private var raceProtection = NativeFocusRaceProtection()
@MainActor private var deferredNativeFocusTask: Task<(), Never>? = nil

@MainActor
func protectFocusAfterWindowClose(workspaceName: String) {
    raceProtection.recordWindowClose(workspaceName: workspaceName)
}

@MainActor
func noteNativeAppActivation(appPid: Int32) {
    raceProtection.recordAppActivation(appPid: appPid)
}

@MainActor
func protectFocusAfterWorkspaceSwitch(workspaceName: String) {
    raceProtection.recordWorkspaceSwitch(workspaceName: workspaceName)
}

@MainActor
func cancelFocusProtectionAfterWorkspaceSwitch() {
    raceProtection.clearWorkspaceSwitch()
}

@MainActor
func noteUserClick() {
    raceProtection.recordUserClick()
}

@MainActor
private func scheduleDeferredNativeFocus(after delay: Duration) {
    deferredNativeFocusTask?.cancel()
    deferredNativeFocusTask = Task.startUnstructured { @MainActor in
        do {
            try await Task.sleep(for: delay)
        } catch {
            return
        }
        if !Task.isCancelled {
            scheduleCancellableCompleteRefreshSession(.deferredNativeFocus)
        }
    }
}

@MainActor
private func updateLastNativeFocusedWindow(_ window: Window?) {
    (window as? MacWindow)?.macAppUnsafe.lastFocusedNativeWindowOpaqueId = window?.windowId
}

func applyFocusCacheObservation(
    decision: NativeFocusObservationDecision,
    adopt: () -> (),
    reassert: (OpaqueWindowId) -> (),
) {
    switch decision {
        case .adoptNormally:
            adopt()
        case .suppressAndReassert(let targetWindowId):
            reassert(targetWindowId)
        case .suppressOnly:
            break
    }
}

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }
    // Sticky windows stay visible on the focused workspace; never let a sticky window that
    // belongs to another workspace take focus away. (fork PR #21 — layout sticky)
    if let macWindow = nativeFocused as? MacWindow,
       macWindow.isSticky,
       macWindow.visualWorkspace != globalFocus.workspace
    {
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
        macWindow.macAppUnsafe.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
        return
    }
    // Cross-monitor same-app activation rebounds (upstream PR #2467). The guard must see every
    // observation, including repeats of the last known window, so it runs before the checks below.
    // When it adopts, the fork's race protection below decides as before.
    let reboundDecision = NativeFocusReboundGuard.shared.observeNativeFocus(
        nativeFocusedWindowId: nativeFocused?.windowId,
        nativeFocusedPid: nativeFocused?.app.pid,
        lastKnownNativeFocusedWindowId: lastKnownNativeFocusedWindowId,
        globalFocusedWindowId: globalFocus.windowOrNil?.windowId,
        isTargetWindowAliveAndVisible: NativeFocusReboundGuard.isTargetWindowAliveAndVisible,
        isMouseButtonDown: NativeFocusReboundGuard.isAnyMouseButtonDown,
        isInitialFocusInFlight: MacApp.isInitialFocusJobInFlight,
    )
    var adopted = false
    applyFocusCacheObservation(
        decision: reboundDecision,
        adopt: { adopted = true },
        reassert: { targetWindowId in
            Window.get(byId: targetWindowId)?.macAppUnsafe.reassertWindowFocus(targetWindowId)
        },
    )
    guard adopted else { return }
    guard nativeFocused?.windowId != lastKnownNativeFocusedWindowId else {
        updateLastNativeFocusedWindow(nativeFocused)
        return
    }

    guard let nativeFocused, let nativeWorkspace = nativeFocused.visualWorkspace else {
        deferredNativeFocusTask?.cancel()
        lastKnownNativeFocusedWindowId = nil
        updateLastNativeFocusedWindow(nil)
        return
    }

    let focus = globalFocus
    let currentWorkspaceName = focus.workspace.name
    let nativeWorkspaceName = nativeWorkspace.name
    let appPid = nativeFocused.app.pid

    if nativeWorkspaceName == currentWorkspaceName {
        raceProtection.clearAppActivation(appPid: appPid)
    } else if raceProtection.shouldSuppressAfterWorkspaceSwitch(
        currentWorkspaceName: currentWorkspaceName,
        nativeWorkspaceName: nativeWorkspaceName,
    ) {
        deferredNativeFocusTask?.cancel()
        if let intendedFocus = focus.windowOrNil {
            intendedFocus.nativeFocus()
            lastKnownNativeFocusedWindowId = intendedFocus.windowId
            updateLastNativeFocusedWindow(intendedFocus)
        }
        return
    } else if raceProtection.shouldSuppressAfterClose(
        currentWorkspaceName: currentWorkspaceName,
        nativeWorkspaceName: nativeWorkspaceName,
    ) {
        deferredNativeFocusTask?.cancel()
        lastKnownNativeFocusedWindowId = nativeFocused.windowId
        updateLastNativeFocusedWindow(nativeFocused)
        return
    } else if let delay = raceProtection.appActivationDelay(
        appPid: appPid,
        currentWorkspaceName: currentWorkspaceName,
        nativeWorkspaceName: nativeWorkspaceName,
    ) {
        scheduleDeferredNativeFocus(after: delay)
        updateLastNativeFocusedWindow(nativeFocused)
        return
    } else if config.focusFollowsAppActivation == .smart,
              raceProtection.shouldSuppressAppSelfActivation(
                  currentWorkspaceName: currentWorkspaceName,
                  nativeWorkspaceName: nativeWorkspaceName,
              )
    {
        deferredNativeFocusTask?.cancel()
        if let intendedFocus = focus.windowOrNil {
            intendedFocus.nativeFocus()
            lastKnownNativeFocusedWindowId = intendedFocus.windowId
            updateLastNativeFocusedWindow(intendedFocus)
        }
        // macOS already ordered the app's window front before this callback ran, and orderFront
        // constrains an offscreen frame back onto the screen - so the window we park in the hide
        // corner is now drawn over the workspace the user is actually on. Refusing the workspace
        // switch is only half the job; nothing else relayouts on this path, so the stray window
        // would sit there until an unrelated refresh. Re-park it.
        scheduleCancellableCompleteRefreshSession(.suppressedAppActivation)
        return
    }

    deferredNativeFocusTask?.cancel()
    _ = nativeFocused.focusWindow()
    lastKnownNativeFocusedWindowId = nativeFocused.windowId
    updateLastNativeFocusedWindow(nativeFocused)
}
