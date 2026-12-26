import Foundation

/// How an action ended, in words: shared by the app (outcome line) and ldm.
public struct ActionReport: Equatable, Sendable {
    public enum Tone: String, Sendable, Codable { case success, info, warning, failure }

    public let tone: Tone
    public var summary: String
    /// One or two words for a table cell or the menu bar ("Stopped", "Still running").
    public let short: String
    /// The command didn't finish in time (ldm exits 7).
    public var timedOut = false
    /// Force Quit is the useful next step.
    public var offerForceQuit = false
    /// "Keep it off" (disable) is the useful next step.
    public var offerKeepOff = false
    /// What happened, as a stable word for JSON ("stopped", "unloaded", "restarted"…).
    public var result = ""

    public init(tone: Tone, summary: String, short: String, timedOut: Bool = false, offerForceQuit: Bool = false,
                offerKeepOff: Bool = false, result: String = "") {
        self.tone = tone
        self.summary = summary
        self.short = short
        self.timedOut = timedOut
        self.offerForceQuit = offerForceQuit
        self.offerKeepOff = offerKeepOff
        self.result = result
    }
}

/// Start / Stop / Restart / Force Quit, each followed to its real outcome.
/// Callers pass a freshly reloaded job; `onPhase` reports progress text while waiting.
public enum Lifecycle {
    /// Words for "until it is started again", per surface: the app's button or the ldm command.
    public struct Wording: Sendable {
        public var startAgain: String
        public var isCLI = false
        public init(startAgain: String, isCLI: Bool = false) {
            self.startAgain = startAgain
            self.isCLI = isCLI
        }
        public static var app: Wording {
            Wording(startAgain: String(localized: "you click Start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        public static func cli(_ job: Job) -> Wording { Wording(startAgain: "`ldm start \(job.shortName)`", isCLI: true) }

        /// "you click Start or log in again", "`ldm start x` or the next restart"
        public func until(_ job: Job) -> String {
            if isCLI {
                return job.scope.isDaemon
                    ? String(localized: "\(startAgain) or the next restart", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "\(startAgain) or the next login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return job.scope.isDaemon
                ? String(localized: "\(startAgain) or restart the Mac", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "\(startAgain) or log in again", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }

    // MARK: Stop

    public static func stop(_ job: Job, timeout: TimeInterval = 60, wording: Wording = .app,
                            onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        let started = Date()
        let pid = job.pid
        if job.restartsOnItsOwn {
            if job.stopUnloads {
                onPhase?(String(localized: "Stopping… unloading so launchd doesn’t restart it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
            let result = try Launchctl.perform(.stop, on: job) { detail, elapsed in
                if let p = detail?.pid ?? pid {
                    let seconds = Int(elapsed)
                    onPhase?(String(localized: "Stopping… waiting for PID \(p) to quit (\(seconds) s)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                }
            }
            switch result {
            case .alreadyStopped(let notLoaded): return report(.alreadyStopped(notLoaded: notLoaded), job: job, wording: wording)
            case .stillUnloading(let p): return report(.stillRunning(pid: p ?? pid ?? 0), job: job, wording: wording, timeout: timeout)
            default:
                return report(.unloaded(pid: pid, seconds: Date().timeIntervalSince(started), wasRestarting: job.status == .restarting),
                              job: job, wording: wording)
            }
        }
        if let pid {
            onPhase?(String(localized: "Stopping… sent SIGTERM to PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        let result = try Launchctl.perform(.stop, on: job)
        if case .alreadyStopped(let notLoaded) = result {
            return report(.alreadyStopped(notLoaded: notLoaded), job: job, wording: wording)
        }
        let outcome = StopObserver.observe(job, started: started, timeout: timeout, onTick: { _, elapsed in
            guard elapsed >= 3, let pid else { return }
            let seconds = Int(elapsed)
            onPhase?(elapsed >= 10
                     ? String(localized: "Still running after \(seconds) s — PID \(pid) hasn’t quit.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                     : String(localized: "Stopping… waiting for PID \(pid) to quit (\(seconds) s)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        })
        return report(outcome, job: job, wording: wording, timeout: timeout)
    }

    /// `ldm stop --force`: SIGKILL at once, or for a KeepAlive job, unload and
    /// SIGKILL whatever is still there after `timeout`.
    public static func forceStop(_ job: Job, timeout: TimeInterval = 10, wording: Wording = .app,
                                 onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        guard job.restartsOnItsOwn else { return try forceQuit(job, wording: wording, onPhase: onPhase) }
        if job.scope.isReadOnly {
            throw LDError.invalid(String(localized: "launchd keeps this Apple job running; it can’t be stopped here. Restart is available.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        guard job.isLoaded else { return report(.alreadyStopped(notLoaded: true), job: job, wording: wording) }
        guard job.stopUnloads else { return report(.alreadyStopped(notLoaded: false), job: job, wording: wording) }
        let started = Date()
        let pid = job.pid
        onPhase?(String(localized: "Stopping… unloading so launchd doesn’t restart it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        let gone = try Launchctl.bootoutAndWait(job, timeout: timeout) { detail, elapsed in
            if let p = detail?.pid ?? pid {
                let seconds = Int(elapsed)
                onPhase?(String(localized: "Stopping… waiting for PID \(p) to quit (\(seconds) s)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        guard case .timedOut(_, let left) = gone, let left else {
            return report(.unloaded(pid: pid, seconds: Date().timeIntervalSince(started), wasRestarting: job.status == .restarting),
                          job: job, wording: wording)
        }
        onPhase?(String(localized: "Force quitting PID \(left)…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        _ = try Launchctl.signal("SIGKILL", job: job)
        if case .timedOut = Launchctl.waitUntilGone(target: job.target, timeout: 5) {
            return stuck(left)
        }
        var r = report(.forceQuit(pid: left), job: job, wording: wording)
        let until = wording.until(job)
        r.summary = String(localized: "\(r.summary) · stays stopped until \(until)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        return r
    }

    /// `ldm stop --no-wait`: send the stop (SIGKILL with `force`) and return.
    public static func sendStop(_ job: Job, force: Bool = false, wording: Wording = .app) throws -> ActionReport {
        if job.restartsOnItsOwn {
            if job.scope.isReadOnly {
                throw LDError.invalid(String(localized: "launchd keeps this Apple job running; it can’t be stopped here. Restart is available.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
            guard job.isLoaded else { return report(.alreadyStopped(notLoaded: true), job: job, wording: wording) }
            guard job.stopUnloads else { return report(.alreadyStopped(notLoaded: false), job: job, wording: wording) }
            try Launchctl.bootout(job)
            let summary: String
            if force, let pid = job.pid {
                _ = try Launchctl.signal("SIGKILL", job: job)
                summary = String(localized: "Sent bootout and SIGKILL to PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else if let pid = job.pid {
                summary = String(localized: "Sent bootout · launchd unloads it and stops PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                summary = String(localized: "Sent bootout", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .success, summary: summary,
                                short: String(localized: "Stopping", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "sent")
        }
        guard job.isLoaded, let pid = job.pid else {
            return report(.alreadyStopped(notLoaded: !job.isLoaded), job: job, wording: wording)
        }
        let sig = force ? "SIGKILL" : "SIGTERM"
        if case .alreadyStopped(let notLoaded) = try Launchctl.signal(sig, job: job) {
            return report(.alreadyStopped(notLoaded: notLoaded), job: job, wording: wording)
        }
        return ActionReport(tone: .success,
                            summary: String(localized: "Sent \(sig) to PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                            short: String(localized: "Stopping", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                            result: "sent")
    }

    /// "hup", "SIGHUP", "15" → "SIGHUP", "SIGHUP", "15"; throws for signals the helper doesn't allow.
    public static func signalName(_ sig: String) throws -> String {
        let u = sig.uppercased()
        let name = u.hasPrefix("SIG") || Int(u) != nil ? u : "SIG" + u
        guard HelperPolicy.signals.contains(name) else {
            throw LDError.invalid(String(localized: "Signal \(sig) isn’t supported. Use one of SIGTERM, SIGKILL, SIGINT, SIGHUP, SIGQUIT, SIGUSR1, SIGUSR2.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        return name
    }

    /// Sends any signal the helper allows; the old "Stop" for jobs that handle signals themselves.
    public static func signal(_ sig: String, job: Job) throws -> ActionReport {
        let name = try signalName(sig)
        let notSent = ActionReport(tone: .info,
                                   summary: String(localized: "Not sent — it isn’t running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                   short: String(localized: "Not running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                   result: "alreadyStopped")
        guard job.isLoaded, let pid = job.pid else { return notSent }
        if case .alreadyStopped = try Launchctl.signal(name, job: job) { return notSent }
        // Give it up to 2 s to react.
        var after = job
        for _ in 0..<8 {
            Thread.sleep(forTimeInterval: 0.25)
            after = Inventory.reload(job)
            if after.pid != pid { break }
        }
        if after.pid == pid {
            return ActionReport(tone: .success,
                                summary: String(localized: "Sent \(name) to PID \(pid) · still running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                short: String(localized: "Sent", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "sent")
        }
        let summary: String
        if let newPid = after.pid {
            summary = String(localized: "Sent \(name) · PID \(pid) quit · it started again as PID \(newPid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        } else if job.restartsOnItsOwn {
            let throttle = job.definition.throttleInterval
            summary = String(localized: "Sent \(name) · PID \(pid) quit · launchd starts it again within \(throttle) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        } else {
            summary = String(localized: "Sent \(name) · PID \(pid) quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        return ActionReport(tone: .success, summary: summary,
                            short: String(localized: "Sent", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                            result: "sent")
    }

    public static func forceQuit(_ job: Job, wording: Wording = .app, onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        let started = Date()
        if let pid = job.pid {
            onPhase?(String(localized: "Force quitting PID \(pid)…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        let result = try Launchctl.perform(.forceQuit, on: job)
        if case .alreadyStopped(let notLoaded) = result {
            return report(.alreadyStopped(notLoaded: notLoaded), job: job, wording: wording)
        }
        let outcome = StopObserver.observe(job, started: started, timeout: 3, force: true)
        if case .stillRunning(let pid) = outcome { return stuck(pid) }
        return report(outcome, job: job, wording: wording)
    }

    static func stuck(_ pid: Int) -> ActionReport {
        var r = ActionReport(tone: .warning,
                             summary: String(localized: "PID \(pid) is still there after SIGKILL — it’s stuck in the kernel; restarting the Mac clears it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                             short: String(localized: "Still running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                             result: "stillRunning")
        r.timedOut = true
        return r
    }

    public static func report(_ outcome: StopOutcome, job: Job, wording: Wording, timeout: TimeInterval = 60) -> ActionReport {
        let until = wording.until(job)
        switch outcome {
        case .stopped(let pid, let exit, let seconds):
            var text = pid.map {
                let duration = format(seconds)
                return String(localized: "Stopped · PID \($0) quit after \(duration)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } ?? String(localized: "Stopped", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            if let exit, ExitCode.isFailure(exit) {
                let short = ExitCode.short(exit)
                text = String(localized: "\(text) · exited \(short)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            let s = job.definition.schedule
            if s.startInterval != nil || !s.calendar.isEmpty || !s.watchPaths.isEmpty {
                let scheduleSummary = s.summaryInSentence
                text = String(localized: "\(text) · launchd starts it again: \(scheduleSummary)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .success, summary: text,
                                short: String(localized: "Stopped", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "stopped")
        case .unloaded(let pid, let seconds, let wasRestarting):
            let text: String
            if wasRestarting {
                text = String(localized: "Stopped · cancelled launchd’s pending restart · stays stopped until \(until)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else if let pid {
                let duration = format(seconds)
                text = String(localized: "Stopped · PID \(pid) quit after \(duration) · stays stopped until \(until)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                text = String(localized: "Stopped · stays stopped until \(until)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            var r = ActionReport(tone: .success, summary: text,
                                 short: String(localized: "Stopped", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "unloaded")
            r.offerKeepOff = true
            return r
        case .alreadyStopped(let notLoaded):
            let summary = notLoaded
                ? String(localized: "Isn’t loaded · nothing to stop", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "Wasn’t running · nothing to stop", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            return ActionReport(tone: .info, summary: summary,
                                short: String(localized: "Already stopped", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "alreadyStopped")
        case .willRestart:
            let throttle = job.definition.throttleInterval
            let summary: String
            if wording.isCLI {
                let shortName = job.shortName
                summary = String(localized: "Stopped, but launchd starts it again within \(throttle) s · `ldm disable \(shortName)` keeps it off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                summary = String(localized: "Stopped, but launchd starts it again within \(throttle) s · Keep It Off stops that", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            var r = ActionReport(tone: .warning, summary: summary,
                                 short: String(localized: "Restarting", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "restartedByLaunchd")
            r.offerKeepOff = true
            return r
        case .restarted(let newPid):
            var r = ActionReport(tone: .warning,
                                 summary: String(localized: "Stopped, but it started again as PID \(newPid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 short: String(localized: "Started again", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "restartedByLaunchd")
            r.offerKeepOff = true
            return r
        case .stillRunning(let pid):
            let text: String
            if job.restartsOnItsOwn {
                let wait = Launchctl.bootoutWait(job)
                text = String(localized: "launchd still lists it after \(wait) s · PID \(pid) hasn’t quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                let seconds = Int(timeout)
                text = String(localized: "Still running as PID \(pid) after \(seconds) s · it’s ignoring SIGTERM", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            var r = ActionReport(tone: .warning, summary: text,
                                 short: String(localized: "Still running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "stillRunning")
            r.timedOut = true
            r.offerForceQuit = true
            return r
        case .forceQuit(let pid):
            let summary = pid.map {
                String(localized: "Force quit · PID \($0) killed with SIGKILL", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } ?? String(localized: "Force quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            return ActionReport(tone: .success, summary: summary,
                                short: String(localized: "Force quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "forceQuit")
        }
    }

    // MARK: Start / Restart

    /// Start (or Run Now / Start Now / Enable & Start, depending on the job's state).
    public static func start(_ job: Job, onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        if job.launchdState == .stopping, let pid = job.pid {
            onPhase?(String(localized: "Waiting for PID \(pid) to quit before starting…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        } else if let pid = job.pid {
            return ActionReport(tone: .info,
                                summary: String(localized: "Already running as PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                short: String(localized: "Running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "alreadyRunning")
        }
        let wasRestarting = job.status == .restarting
        let logBefore = RunObserver.logStamp(job)
        onPhase?(job.isLoaded
                 ? String(localized: "Starting…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                 : String(localized: "Loading…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        _ = try Launchctl.perform(.start, on: job)
        onPhase?(String(localized: "Starting…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        let started = Date()
        let outcome = RunObserver.observe(job, started: started, logBefore: logBefore)
        if wasRestarting, case .running(let pid) = outcome.result {
            return ActionReport(tone: .success,
                                summary: String(localized: "Started now instead of waiting out launchd’s restart delay · PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                short: String(localized: "Started", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "started")
        }
        var r = ActionReport(tone: outcome.succeeded ? .success : .warning, summary: outcome.summary,
                             short: outcome.succeeded
                                 ? String(localized: "Started", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                                 : String(localized: "Didn’t start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                             result: resultWord(outcome.result))
        r.timedOut = outcome.result == .didNotStart
        return r
    }

    public static func restart(_ job: Job, onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        if job.status == .restarting || !job.isLoaded || job.pid == nil || job.launchdState == .stopping {
            return try start(job, onPhase: onPhase)
        }
        let oldPid = job.pid
        let logBefore = RunObserver.logStamp(job)
        if let oldPid {
            onPhase?(String(localized: "Restarting… waiting for PID \(oldPid) to quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        // kickstart -k blocks until the old copy is gone and the throttle has passed.
        _ = try Launchctl.perform(.restart, on: job)
        onPhase?(String(localized: "Restarting… waiting for the new copy", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        let outcome = RunObserver.observe(job, started: Date(), logBefore: logBefore)
        func withLog(_ text: String) -> String {
            switch outcome.logChanged {
            case true?: String(localized: "\(text) · wrote to its log", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case false?: String(localized: "\(text) · log unchanged", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case nil: text
            }
        }
        switch outcome.result {
        case .running(let pid):
            let base = oldPid.map {
                String(localized: "Restarted · now PID \(pid) (was \($0))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } ?? String(localized: "Restarted · now PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            return ActionReport(tone: .success, summary: withLog(base),
                                short: String(localized: "Restarted", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "restarted")
        case .finished(let exit):
            if let exit, ExitCode.isFailure(exit) {
                let short = ExitCode.short(exit)
                let base = String(localized: "Restarted · ran and failed: \(short)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                return ActionReport(tone: .warning, summary: withLog(base),
                                    short: String(localized: "Failed", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                    result: "finished")
            }
            let base = exit == 0
                ? String(localized: "Restarted · ran and finished, exit 0", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "Restarted · ran and finished", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            return ActionReport(tone: .success, summary: withLog(base),
                                short: String(localized: "Restarted", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "finished")
        case .didNotStart:
            let wait = job.definition.throttleInterval + 26
            var r = ActionReport(tone: .warning,
                                 summary: String(localized: "launchd didn’t start a new copy within \(wait) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 short: String(localized: "Didn’t start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "didNotStart")
            r.timedOut = true
            return r
        }
    }

    // MARK: Unload / Disable

    /// Unload or disable, waiting until launchd has let go of the job.
    public static func takeDown(_ action: Launchctl.Action, _ job: Job, turningOff: Bool = false,
                                onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        precondition(action == .unload || action == .disable)
        let pid = job.pid
        if job.isLoaded {
            if turningOff {
                onPhase?(pid.map { String(localized: "Turning off… unloading (PID \($0))…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale) }
                         ?? String(localized: "Turning off… unloading…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            } else {
                onPhase?(pid.map { String(localized: "Unloading (PID \($0))…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale) }
                         ?? String(localized: "Unloading…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        let result = try Launchctl.perform(action, on: job) { detail, elapsed in
            if let p = detail?.pid ?? pid {
                let seconds = Int(elapsed)
                if turningOff {
                    onPhase?(String(localized: "Turning off… unloading (PID \(p), \(seconds) s)…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                } else {
                    onPhase?(String(localized: "Unloading (PID \(p), \(seconds) s)…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                }
            }
        }
        if case .stillUnloading(let p) = result {
            let wait = Launchctl.bootoutWait(job)
            let stuckPid = p ?? pid
            let summary: String
            switch (action == .disable, stuckPid) {
            case (true, let s?):
                summary = String(localized: "Disabled, but launchd still lists it after \(wait) s · PID \(s) hasn’t quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (true, nil):
                summary = String(localized: "Disabled, but launchd still lists it after \(wait) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (false, let s?):
                summary = String(localized: "launchd still lists it after \(wait) s · PID \(s) hasn’t quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (false, nil):
                summary = String(localized: "launchd still lists it after \(wait) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            var r = ActionReport(tone: .warning, summary: summary,
                                 short: String(localized: "Still running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                 result: "stillRunning")
            r.timedOut = true
            r.offerForceQuit = stuckPid != nil
            return r
        }
        if action == .disable {
            let summary: String
            switch (pid, job.scope.isDaemon) {
            case (let p?, true):
                summary = String(localized: "Off · stopped PID \(p) and won’t start again, not even after a restart", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (let p?, false):
                summary = String(localized: "Off · stopped PID \(p) and won’t start again, not even at login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (nil, true):
                summary = String(localized: "Off · won’t start again, not even after a restart", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (nil, false):
                summary = String(localized: "Off · won’t start again, not even at login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .success, summary: summary,
                                short: String(localized: "Off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "disabled")
        }
        if case .alreadyStopped = result {
            return ActionReport(tone: .info,
                                summary: String(localized: "Isn’t loaded · nothing to unload", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                short: String(localized: "Not loaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "alreadyStopped")
        }
        let summary: String
        switch (pid, job.scope.isDaemon) {
        case (let p?, true):
            summary = String(localized: "Unloaded · stopped PID \(p) · loads again at the next restart", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case (let p?, false):
            summary = String(localized: "Unloaded · stopped PID \(p) · loads again at your next login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case (nil, true):
            summary = String(localized: "Unloaded · loads again at the next restart", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case (nil, false):
            summary = String(localized: "Unloaded · loads again at your next login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        return ActionReport(tone: .success, summary: summary,
                            short: String(localized: "Unloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                            result: "unloaded")
    }

    /// Unload and load again from the plist on disk. `old` is the job as launchd
    /// has it loaded (pass the pre-edit job when the Label changed).
    public static func reload(_ old: Job, new: Job? = nil, verb: String = "Reloaded", onPhase: ((String) -> Void)? = nil) throws -> ActionReport {
        let fresh = new ?? Inventory.reload(old)
        if let pid = old.pid {
            onPhase?(String(localized: "Reloading… waiting for the old copy (PID \(pid)) to quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        let result = try Launchctl.reload(old: old, new: fresh) { detail, elapsed in
            if let pid = detail?.pid ?? old.pid {
                let seconds = Int(elapsed)
                onPhase?(String(localized: "Reloading… waiting for the old copy (PID \(pid)) to quit (\(seconds) s)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        switch result {
        case .stillUnloading(let pid):
            let p = pid ?? old.pid
            let wait = Launchctl.bootoutWait(old)
            let summary: String
            switch (verb, p) {
            case ("Reloaded", let p?):
                summary = String(localized: "Reloaded · the old copy (PID \(p)) didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Reloaded", nil):
                summary = String(localized: "Reloaded · the old copy didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Saved", let p?):
                summary = String(localized: "Saved · the old copy (PID \(p)) didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Saved", nil):
                summary = String(localized: "Saved · the old copy didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Restored", let p?):
                summary = String(localized: "Restored · the old copy (PID \(p)) didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Restored", nil):
                summary = String(localized: "Restored · the old copy didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (_, let p?):
                summary = String(localized: "\(verb) · the old copy (PID \(p)) didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (_, nil):
                summary = String(localized: "\(verb) · the old copy didn’t quit within \(wait) s, so the new settings aren’t loaded yet", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .warning, summary: summary,
                                short: String(localized: "Not reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                timedOut: true, offerForceQuit: p != nil, result: "stillRunning")
        case .notReloadedDisabled:
            let summary: String
            switch verb {
            case "Reloaded":
                summary = String(localized: "Not reloaded · it’s turned off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case "Saved":
                summary = String(localized: "Saved · not reloaded because it’s turned off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case "Restored":
                summary = String(localized: "Restored · not reloaded because it’s turned off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            default:
                summary = String(localized: "\(verb) · not reloaded because it’s turned off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .info, summary: summary,
                                short: String(localized: "Off", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "disabled")
        default:
            onPhase?(String(localized: "Reloading… loading the new settings", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            Thread.sleep(forTimeInterval: 0.5)
            let after = Inventory.reload(fresh)
            let summary: String
            switch (verb, after.pid) {
            case ("Reloaded", let pid?):
                summary = String(localized: "Reloaded · running as PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Reloaded", nil):
                summary = String(localized: "Reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Saved", let pid?):
                summary = String(localized: "Saved and reloaded · running as PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Saved", nil):
                summary = String(localized: "Saved and reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Restored", let pid?):
                summary = String(localized: "Restored and reloaded · running as PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case ("Restored", nil):
                summary = String(localized: "Restored and reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (_, let pid?):
                summary = String(localized: "\(verb) and reloaded · running as PID \(pid)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (_, nil):
                summary = String(localized: "\(verb) and reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return ActionReport(tone: .success, summary: summary,
                                short: String(localized: "Reloaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                                result: "reloaded")
        }
    }

    static func resultWord(_ r: RunOutcome.Result) -> String {
        switch r {
        case .running: "started"
        case .finished: "finished"
        case .didNotStart: "didNotStart"
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        if seconds < 10 {
            let formatted = String(format: "%.1f", seconds)
            return String(localized: "\(formatted) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        let whole = Int(seconds.rounded())
        return String(localized: "\(whole) s", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
    }
}
