import AppKit
import Foundation

public final class IdleMonitor {
    private enum Mode {
        case normal
        case countdown(startIdle: TimeInterval, deadline: Date, awayReason: String?)
        case test(deadline: Date)
        case verifyingLock(referenceIdle: TimeInterval?, deadline: Date)
        case locked
        case lockFailed(referenceIdle: TimeInterval?)
    }

    private let settings: AppSettings
    private let idleReader: IdleTimeReading
    private let lockService: LockControlling
    private let overlay: CountdownOverlayController
    private let logger: IdleLockLogger
    private let sessionLockReader: SessionLockStateReading
    private let computerUseCover: ComputerUseCoverReading
    private var timer: Timer?
    private var mode: Mode = .normal
    private var lastHIDError: String?
    private var pendingPostponedHide: DispatchWorkItem?
    private var sessionObserverTokens: [NSObjectProtocol] = []
    private var awayStartIdle: TimeInterval?
    /// HID idle time when a trusted device or network came back during an away countdown. The lock delay
    /// counts from then until the keyboard or mouse is next used.
    private var returnIdle: TimeInterval?
    /// When and why the last automatic lock was asked for. Lock Now clears it, since you chose that one.
    private var automaticLock: (at: Date, reason: String)?
    /// True while locking waits for Codex Computer Use to take its cover down.
    private var waitingForComputerUse = false

    /// An automatic lock undone this quickly means you were most likely still at the Mac.
    static let quickUnlockSeconds: TimeInterval = 5

    /// Away mode shortens the idle delay while trusted devices or networks are gone.
    public weak var awaySource: AwayScheduleSource?

    public private(set) var state: IdleLockRunState = .active {
        didSet {
            if oldValue != state {
                onStateChanged?(state)
            }
        }
    }

    public var onStateChanged: ((IdleLockRunState) -> Void)?

    public init(
        settings: AppSettings,
        idleReader: IdleTimeReading,
        lockService: LockControlling,
        overlay: CountdownOverlayController,
        logger: IdleLockLogger,
        sessionLockReader: SessionLockStateReading = CGSessionLockStateReader(),
        computerUseCover: ComputerUseCoverReading = CodexLockScreenCoverReader()
    ) {
        self.settings = settings
        self.idleReader = idleReader
        self.lockService = lockService
        self.overlay = overlay
        self.logger = logger
        self.sessionLockReader = sessionLockReader
        self.computerUseCover = computerUseCover
        self.overlay.onSnooze = { [weak self] seconds in
            self?.snooze(seconds: seconds)
        }
        self.overlay.onDisable = { [weak self] in
            self?.disableUntilResumed()
        }
        self.overlay.onDismiss = { [weak self] in
            self?.dismissPopup(log: "Popup dismissed")
        }
        self.overlay.onEdgeDismiss = { [weak self] in
            self?.dismissPopup(log: "Popup hidden by cursor at screen edge")
        }
        self.overlay.onPauseAway = { [weak self] in
            self?.pauseAwayFromCountdown()
        }
    }

    deinit {
        stop()
    }

    public func start() {
        installSessionObserversIfNeeded()
        logger.log("Idle monitor started delay=\(Int(settings.lockDelaySeconds))s countdown=\(Int(settings.countdownSeconds))s")
        let availability = lockService.availability(promptForAccessibility: false)
        if let strategy = availability.strategy {
            logger.log("Selected lock strategy: \(strategy.description)")
        } else if let reason = availability.reason {
            logger.log("No lock strategy available: \(reason)")
        }
        schedule(after: 0.25)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        overlay.hide()
        removeSessionObservers()
    }

    public func refreshSoon() {
        schedule(after: 0.25)
    }

    public func lockNow() {
        automaticLock = nil
        beginLock(referenceIdle: nil)
    }

    private func beginAutomaticLock(referenceIdle: TimeInterval?, awayReason: String?) {
        automaticLock = (Date(), awayReason ?? "no activity")
        beginLock(referenceIdle: referenceIdle)
    }

    private func beginLock(referenceIdle: TimeInterval?) {
        switch mode {
        case .verifyingLock, .locked:
            return
        default:
            break
        }

        pendingPostponedHide?.cancel()
        overlay.hide()
        let deadline = Date().addingTimeInterval(LockAttemptGuard.verificationTimeout)
        mode = .verifyingLock(referenceIdle: referenceIdle, deadline: deadline)
        state = .locking
        do {
            try lockService.lockNow()
            logger.log("Lock requested; waiting for this Mac to confirm its session is locked")
            schedule(after: 0.2)
        } catch {
            let message = error.localizedDescription
            logger.log("Lock failed: \(message)")
            mode = .lockFailed(referenceIdle: referenceIdle)
            state = .disabled(message)
            schedule(after: 1)
        }
    }

    public func testCountdown() {
        pendingPostponedHide?.cancel()
        // The test pauses idle polling, so the away cycle restarts when polling resumes.
        awayStartIdle = nil
        let duration = max(1, settings.countdownSeconds)
        mode = .test(deadline: Date().addingTimeInterval(duration))
        logger.log("Test countdown started for \(Int(duration))s")
        overlay.showCountdown(remainingSeconds: Int(duration.rounded(.up)))
        state = .countdown(Int(duration.rounded(.up)))
        schedule(after: 1)
    }

    /// Shows the away countdown as it appears when a trusted device is gone, without locking.
    public func testAwayCountdown(reason: String, symbol: String?) {
        pendingPostponedHide?.cancel()
        awayStartIdle = nil
        let duration = max(1, settings.effectiveAwayCountdownSeconds)
        mode = .test(deadline: Date().addingTimeInterval(duration))
        logger.log("Test away countdown started for \(Int(duration))s")
        overlay.showCountdown(remainingSeconds: Int(duration.rounded(.up)), reason: reason, symbol: symbol)
        state = .countdown(Int(duration.rounded(.up)))
        schedule(after: 1)
    }

    private func pauseAwayFromCountdown() {
        if case .test = mode {
            logger.log("Test countdown closed from Pause Away Mode")
            mode = .normal
            overlay.hide()
            state = restingState
            schedule(after: 1)
            return
        }
        // Clearing away mode cancels the away countdown through awayStatusDidChange.
        awaySource?.pauseUntilLocked()
        if isAwayCountdown {
            // Away mode was already off; close the popup anyway.
            cancelCountdown(showPostponed: false)
            state = .active
            schedule(after: 1)
        }
    }

    public func pause(for seconds: TimeInterval) {
        settings.pause(for: seconds)
        cancelCountdown(showPostponed: false)
        state = restingState
        logger.log("Paused for \(Int(seconds))s")
        schedule(after: 5)
    }

    public func pauseUntilResumed() {
        settings.pauseUntilResumed()
        cancelCountdown(showPostponed: false)
        state = .paused("Paused until resumed")
        logger.log("Paused until resumed")
        schedule(after: 5)
    }

    public func disableUntilResumed() {
        settings.pauseUntilResumed()
        mode = .normal
        overlay.showPostponed(
            message: "Locking disabled",
            detail: "Resume from the menu when you want Lock Anyway active again."
        )
        state = .paused("Paused until resumed")
        logger.log("Disabled until resumed from countdown popup")
        schedulePostponedHide()
        schedule(after: 5)
    }

    private func dismissPopup(log message: String) {
        let wasAwayCountdown = isAwayCountdown
        pendingPostponedHide?.cancel()
        mode = .normal
        overlay.hide()
        state = restingState
        logger.log(message)
        if wasAwayCountdown {
            awaySource?.recordAwayCountdownCanceledByActivity()
        }
        schedule(after: 5)
    }

    public func resume() {
        settings.resume()
        cancelCountdown(showPostponed: false)
        logger.log("Resumed")
        schedule(after: 0.25)
    }

    public func snooze(seconds: TimeInterval) {
        settings.pause(for: seconds)
        mode = .normal
        overlay.showPostponed(message: "Lock postponed for \(DurationFormatter.compact(seconds))")
        state = restingState
        logger.log("Snoozed for \(Int(seconds))s")
        schedulePostponedHide()
        schedule(after: 5)
    }

    private func tick() {
        switch mode {
        case .normal:
            normalTick()
        case .countdown(let startIdle, let deadline, let awayReason):
            countdownTick(startIdle: startIdle, deadline: deadline, awayReason: awayReason)
        case .test(let deadline):
            testTick(deadline: deadline)
        case .verifyingLock(let referenceIdle, let deadline):
            verifyingLockTick(referenceIdle: referenceIdle, deadline: deadline)
        case .locked:
            lockedTick()
        case .lockFailed(let referenceIdle):
            lockFailedTick(referenceIdle: referenceIdle)
        }
    }

    private func normalTick() {
        let availability = lockService.availability(promptForAccessibility: false)
        if availability.strategy == nil {
            let message = availability.reason ?? "No lock strategy is available."
            state = .disabled(message)
            schedule(after: 5)
            return
        }

        settings.clearExpiredPause()
        do {
            let idle = try scheduleIdleSeconds()
            lastHIDError = nil
            let lockSchedule = currentSchedule(idle: idle)
            let decision = IdleStateMachine.decision(
                idleSeconds: idle,
                delaySeconds: lockSchedule.delaySeconds,
                countdownSeconds: lockSchedule.countdownSeconds,
                pausedIndefinitely: settings.pausedIndefinitely,
                pausedUntil: settings.pausedUntil
            )
            if shouldCheckComputerUse(decision), waitForComputerUse() {
                return
            }
            handle(decision: decision, idleSeconds: idle, awayReason: lockSchedule.awayReason)
        } catch {
            let message = error.localizedDescription
            if lastHIDError != message {
                logger.log("HID idle read failed: \(message)")
                lastHIDError = message
            }
            state = .disabled(message)
            schedule(after: 5)
        }
    }

    /// The cover only matters when Lock Anyway would lock soon, or while it is already waiting for it to go.
    private func shouldCheckComputerUse(_ decision: IdleMonitorDecision) -> Bool {
        switch decision {
        case .countdown, .lockNow:
            return true
        case .active:
            return waitingForComputerUse
        case .paused:
            return false
        }
    }

    /// Locking behind Codex's cover only starts a loop, since Codex unlocks again within two seconds. Returns
    /// true while the cover is up and locking waits.
    private func waitForComputerUse() -> Bool {
        guard computerUseCover.isCovering() else {
            if waitingForComputerUse {
                waitingForComputerUse = false
                logger.log("Codex's lock screen cover is gone; automatic locking resumed")
            }
            return false
        }
        if !waitingForComputerUse {
            waitingForComputerUse = true
            logger.log("Codex is using this Mac behind its lock screen cover; automatic locking waits until it is done")
        }
        hideOverlayUnlessPostponed()
        state = .computerUse
        schedule(after: 2)
        return true
    }

    private func handle(decision: IdleMonitorDecision, idleSeconds: TimeInterval, awayReason: String?) {
        switch decision {
        case .paused(let reason):
            hideOverlayUnlessPostponed()
            state = .paused(reason)
            schedule(after: 5)
        case .active(let nextPoll):
            hideOverlayUnlessPostponed()
            state = .active
            schedule(after: nextPoll)
        case .countdown(let remaining):
            startCountdown(remaining: remaining, startIdle: idleSeconds, awayReason: awayReason)
        case .lockNow:
            if let awayReason {
                logger.log("Idle threshold reached while away (\(awayReason)); locking")
            } else {
                logger.log("Idle threshold reached; locking")
            }
            beginAutomaticLock(referenceIdle: idleSeconds, awayReason: awayReason)
        }
    }

    private func startCountdown(remaining: TimeInterval, startIdle: TimeInterval, awayReason: String?) {
        pendingPostponedHide?.cancel()
        let rounded = CountdownClock.displaySeconds(remaining: remaining)
        let deadline = Date().addingTimeInterval(TimeInterval(rounded))
        mode = .countdown(startIdle: startIdle, deadline: deadline, awayReason: awayReason)
        if settings.soundEnabled {
            // Not NSSound.beep(): that is the system alert sound macOS also plays for a rejected keypress.
            NSSound(named: NSSound.Name("Submarine"))?.play()
        }
        if let awayReason {
            logger.log("Away countdown started remaining=\(rounded)s idle=\(Int(startIdle))s reason=\(awayReason)")
        } else {
            logger.log("Countdown started remaining=\(rounded)s idle=\(Int(startIdle))s")
        }
        overlay.showCountdown(remainingSeconds: rounded, reason: awayReason, symbol: awaySymbol(for: awayReason))
        state = .countdown(rounded)
        schedule(after: CountdownClock.nextPollInterval(until: deadline))
    }

    private func countdownTick(startIdle: TimeInterval, deadline: Date, awayReason: String?) {
        do {
            let idle = try scheduleIdleSeconds()
            if IdleStateMachine.shouldCancelCountdown(currentIdle: idle, countdownStartIdle: startIdle) {
                if isCursorAtScreenEdge() {
                    logger.log("Countdown canceled by HID activity at screen edge; popup hidden")
                    cancelCountdown(showPostponed: false)
                    state = .active
                } else {
                    logger.log("Countdown canceled by HID activity")
                    cancelCountdown(showPostponed: true)
                }
                if awayReason != nil {
                    awaySource?.recordAwayCountdownCanceledByActivity()
                }
                schedule(after: 5)
                return
            }

            let rounded = CountdownClock.displaySeconds(until: deadline)
            if rounded <= 0 {
                logger.log("Countdown reached zero; locking")
                beginAutomaticLock(referenceIdle: nil, awayReason: awayReason)
                return
            }

            overlay.updateCountdown(remainingSeconds: rounded)
            state = .countdown(rounded)
            schedule(after: CountdownClock.nextPollInterval(until: deadline))
        } catch {
            let message = error.localizedDescription
            logger.log("HID idle read failed during countdown: \(message)")
            cancelCountdown(showPostponed: false)
            state = .disabled(message)
            schedule(after: 5)
        }
    }

    /// Applies an away mode change. Leaving shortens a running countdown but never lengthens it. A trusted
    /// device or network coming back cancels an away countdown and starts the lock delay over.
    public func awayStatusDidChange(_ change: AwayChange) {
        if change.previous.isAway != change.current.isAway {
            awayStartIdle = nil
        }

        guard case .countdown(let startIdle, let deadline, let awayReason) = mode else {
            if case .normal = mode {
                schedule(after: 0.25)
            }
            return
        }

        let idle = (try? scheduleIdleSeconds()) ?? startIdle
        let reason = change.current.isAway ? change.current.reason : nil
        let adjustment = AwaySchedule.countdownAdjustment(
            isAway: change.current.isAway,
            countdownWasAway: awayReason != nil,
            cameBack: change.cameBack != nil,
            remaining: deadline.timeIntervalSinceNow,
            idle: idle,
            schedule: currentSchedule(idle: idle),
            normalDelay: settings.lockDelaySeconds,
            normalCountdown: settings.countdownSeconds
        )

        switch adjustment {
        case .cancel:
            logger.log(Self.awayClearedLogMessage(change.cameBack ?? change.clearedBy))
            if change.cameBack != nil {
                // Without a fresh start, late in the idle cycle the normal countdown would open again at once.
                returnIdle = try? idleReader.idleSeconds()
                logger.log("Lock delay now counts from this return until the keyboard or mouse is used")
            }
            cancelCountdown(showPostponed: false)
            state = .active
            schedule(after: 1)
        case .shorten(let remaining):
            let seconds = CountdownClock.displaySeconds(remaining: remaining)
            logger.log("Countdown shortened to \(seconds)s while away (\(reason ?? "away"))")
            restartCountdown(startIdle: startIdle, seconds: seconds, awayReason: reason)
        case .continueNormally(let remaining):
            logger.log("Away mode off; the normal countdown continues")
            restartCountdown(startIdle: startIdle, seconds: CountdownClock.displaySeconds(remaining: remaining), awayReason: nil)
        case .unchanged:
            // A normal countdown stays normal; an away countdown follows the current reason.
            let updatedReason = awayReason == nil ? nil : reason
            mode = .countdown(startIdle: startIdle, deadline: deadline, awayReason: updatedReason)
            overlay.updateReason(updatedReason, symbol: awaySymbol(for: updatedReason))
        }
    }

    private func restartCountdown(startIdle: TimeInterval, seconds: Int, awayReason: String?) {
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        mode = .countdown(startIdle: startIdle, deadline: deadline, awayReason: awayReason)
        overlay.updateReason(awayReason, symbol: awaySymbol(for: awayReason))
        overlay.updateCountdown(remainingSeconds: seconds)
        state = .countdown(seconds)
        schedule(after: CountdownClock.nextPollInterval(until: deadline))
    }

    private func awaySymbol(for reason: String?) -> String? {
        reason == nil ? nil : awaySource?.awayState.symbol
    }

    private static func awayClearedLogMessage(_ cause: AwayClearCause?) -> String {
        switch cause {
        case .device:
            return "Trusted device reconnected; countdown canceled"
        case .network:
            return "Trusted network reconnected; countdown canceled"
        case .disabled:
            return "Away mode turned off; countdown canceled"
        case .paused:
            return "Away mode paused; countdown canceled"
        case .other, nil:
            return "Away mode ended; countdown canceled"
        }
    }

    /// Paused while a pause runs, otherwise active.
    private var restingState: IdleLockRunState {
        settings.isPaused ? .paused(settings.pauseDescription ?? "Paused") : .active
    }

    private var isAwayCountdown: Bool {
        if case .countdown(_, _, let awayReason) = mode {
            return awayReason != nil
        }
        return false
    }

    private func currentSchedule(idle: TimeInterval) -> LockSchedule {
        let away = awaySource?.awayState ?? .notAway
        awayStartIdle = AwaySchedule.updatedStartIdle(previous: awayStartIdle, idle: idle, isAway: away.isAway)
        return AwaySchedule.schedule(
            normalDelay: settings.lockDelaySeconds,
            normalCountdown: settings.countdownSeconds,
            awayDelay: settings.awayLockDelaySeconds,
            awayCountdown: settings.awayCountdownSeconds,
            awayReason: away.isAway ? (away.reason ?? "Away") : nil,
            awayStartIdle: awayStartIdle
        )
    }

    /// HID idle time, counted from a return that canceled an away countdown.
    private func scheduleIdleSeconds() throws -> TimeInterval {
        let idle = try idleReader.idleSeconds()
        // Keyboard or mouse use drops HID idle time below the return, which ends the fresh start.
        if let returnIdle, idle < returnIdle {
            self.returnIdle = nil
        }
        return idle - (returnIdle ?? 0)
    }

    private func testTick(deadline: Date) {
        let rounded = CountdownClock.displaySeconds(until: deadline)
        if rounded <= 0 {
            logger.log("Test countdown completed")
            mode = .normal
            overlay.showTestComplete()
            state = .active
            schedulePostponedHide()
            schedule(after: 5)
            return
        }

        overlay.updateCountdown(remainingSeconds: rounded)
        state = .countdown(rounded)
        schedule(after: CountdownClock.nextPollInterval(until: deadline))
    }

    private func verifyingLockTick(referenceIdle: TimeInterval?, deadline: Date) {
        switch LockAttemptGuard.decision(
            sessionState: sessionLockReader.currentState(),
            now: Date(),
            deadline: deadline
        ) {
        case .waiting:
            schedule(after: 0.25)
        case .confirmed:
            confirmHostLock()
        case .failed:
            let message = "This Mac did not confirm that it locked. Automatic retries are stopped until local keyboard or mouse activity is detected."
            logger.log("Lock request was not confirmed; automatic retry suppressed")
            mode = .lockFailed(referenceIdle: referenceIdle)
            state = .disabled(message)
            schedule(after: 1)
        }
    }

    private func lockedTick() {
        if sessionLockReader.currentState() == .unlocked {
            handleSessionUnlockedSignal()
        } else {
            schedule(after: 2)
        }
    }

    private func lockFailedTick(referenceIdle: TimeInterval?) {
        if sessionLockReader.currentState() == .locked {
            confirmHostLock()
            return
        }

        guard let referenceIdle else {
            schedule(after: 1)
            return
        }
        rearmAfterUserActivity(referenceIdle: referenceIdle, logMessage: "Local HID activity detected; monitoring rearmed after unconfirmed lock")
    }

    private func rearmAfterUserActivity(referenceIdle: TimeInterval, logMessage: String) {
        do {
            let idle = try scheduleIdleSeconds()
            guard LockAttemptGuard.detectedUserActivity(currentIdle: idle, referenceIdle: referenceIdle) else {
                schedule(after: 1)
                return
            }
            logger.log(logMessage)
            mode = .normal
            state = .active
            schedule(after: 0.25)
        } catch {
            schedule(after: 1)
        }
    }

    private func confirmHostLock() {
        guard case .locked = mode else {
            logger.log("Host session lock confirmed")
            // A lock from outside Lock Anyway can land mid-countdown; don't leave that popup frozen for after unlock.
            pendingPostponedHide?.cancel()
            overlay.hide()
            mode = .locked
            state = .locked
            awaySource?.recordLock()
            schedule(after: 2)
            return
        }
    }

    private func installSessionObserversIfNeeded() {
        guard sessionObserverTokens.isEmpty else {
            return
        }

        let distributed = DistributedNotificationCenter.default()
        sessionObserverTokens.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.confirmHostLock() }
        })
        sessionObserverTokens.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.handleSessionUnlockedSignal() }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        sessionObserverTokens.append(workspace.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.confirmHostLock() }
        })
        sessionObserverTokens.append(workspace.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.handleSessionUnlockedSignal() }
        })
    }

    private func removeSessionObservers() {
        guard !sessionObserverTokens.isEmpty else {
            return
        }
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        sessionObserverTokens.forEach {
            distributed.removeObserver($0)
            workspace.removeObserver($0)
        }
        sessionObserverTokens.removeAll()
    }

    private func handleSessionUnlockedSignal() {
        guard case .locked = mode else {
            return
        }
        logger.log("Host session unlocked; monitoring rearmed")
        // Codex unlocks behind its cover within seconds of a lock, so that unlock says nothing about you.
        let unlockedByCodex = computerUseCover.isCovering()
        if unlockedByCodex {
            logger.log("Codex unlocked this Mac behind its lock screen cover; not counted as you coming back")
        } else if let lock = automaticLock, Date().timeIntervalSince(lock.at) < Self.quickUnlockSeconds {
            settings.recordQuickUnlock(reason: lock.reason)
            logger.log("Unlocked within \(Int(Self.quickUnlockSeconds))s of an automatic lock (\(lock.reason)); counted as locked while you were here")
        }
        automaticLock = nil
        mode = .normal
        state = .active
        if !unlockedByCodex {
            awaySource?.recordUnlock()
        }
        schedule(after: 0.25)
    }

    private func cancelCountdown(showPostponed: Bool) {
        mode = .normal
        if showPostponed {
            overlay.showPostponed()
            state = .active
            schedulePostponedHide()
        } else {
            overlay.hide()
        }
    }

    private func schedulePostponedHide(after delay: TimeInterval = 3) {
        pendingPostponedHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            // Someone reaching for extra time keeps the card until the pointer leaves it.
            if self.overlay.isPointerOverCard {
                self.schedulePostponedHide(after: 1)
            } else {
                self.pendingPostponedHide = nil
                self.overlay.hide()
            }
        }
        pendingPostponedHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Polling clears leftover popups, but a postponed card closes on its own timer.
    private func hideOverlayUnlessPostponed() {
        if pendingPostponedHide?.isCancelled ?? true {
            overlay.hide()
        }
    }

    private func isCursorAtScreenEdge() -> Bool {
        ScreenEdgeDetector.isAtEdge(
            point: NSEvent.mouseLocation,
            screenFrames: NSScreen.screens.map(\.frame)
        )
    }

    private func schedule(after seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer(timeInterval: max(0.1, seconds), repeats: false) { [weak self] _ in
            self?.tick()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
