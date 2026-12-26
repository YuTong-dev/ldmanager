import Foundation

/// A job's triggers, in words people read.
public struct Schedule: Sendable {
    public let startInterval: Int?
    public let calendar: [[String: Int]]
    public let keepAlive: KeepAlive?
    public let runAtLoad: Bool
    public let watchPaths: [String]
    public let queueDirectories: [String]
    public let startOnMount: Bool
    public let onDemandServices: Bool
    /// KeepAlive starts it by itself (see `JobDefinition.keepAliveStartsIt`).
    public let keepAliveStarts: Bool
    public let isDaemon: Bool
    /// The plist couldn't be read here (root-only, or only launchd can parse it).
    public let unknown: Bool

    public init(definition d: JobDefinition) {
        unknown = d.contentsUnknown
        startInterval = d.startInterval
        calendar = d.calendarIntervals
        keepAlive = d.keepAlive
        runAtLoad = d.runAtLoad
        // launchd ignores entries that don't start with / or ~.
        let watchable = { (p: String) in p.hasPrefix("/") || p.hasPrefix("~") }
        watchPaths = d.watchPaths.filter(watchable)
        queueDirectories = d.queueDirectories.filter(watchable)
        startOnMount = d.startOnMount
        keepAliveStarts = d.keepAliveStartsIt
        // Sockets, Mach services and launch events (XPC events) start it on demand;
        // the legacy OnDemand=false means "keep alive".
        let events = (d.raw["LaunchEvents"] as? [String: Any])?.values.contains { ($0 as? [String: Any])?.isEmpty == false } ?? false
        onDemandServices = d.hasSocketsOrMachServices || events || JobDefinition.strictBool(d.raw["OnDemand"]) == false
        isDaemon = d.scope.isDaemon
    }

    public var hasTrigger: Bool {
        startInterval != nil || !calendar.isEmpty || runAtLoad || !watchPaths.isEmpty
            || !queueDirectories.isEmpty || startOnMount || onDemandServices
            || keepAliveStarts
    }

    /// "Every 30 minutes · at login"
    public var summary: String {
        if unknown { return String(localized: "Unknown", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale) }
        var parts: [String] = []
        switch keepAlive {
        case .always: parts.append(String(localized: "Always running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case .onFailure: parts.append(String(localized: "Restarts when it fails", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case .onSuccess: parts.append(String(localized: "Restarts after it succeeds", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case .conditional(let keys):
            let sep = String(localized: ", ", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale, comment: "Separator between KeepAlive conditions")
            let words = keys.filter { $0 != "AfterInitialDemand" }.map(Self.keepAliveWords).joined(separator: sep)
            if keys.contains("AfterInitialDemand") {
                parts.append(String(localized: "Kept alive when \(words) after it’s first started", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            } else {
                parts.append(String(localized: "Kept alive when \(words)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        case .never, .none: break
        }
        if let s = startInterval { parts.append(Self.describe(interval: s)) }
        parts.append(contentsOf: calendar.map(Self.describe(calendar:)))
        if !watchPaths.isEmpty {
            if watchPaths.count == 1 {
                let name = (watchPaths[0] as NSString).lastPathComponent
                parts.append(String(localized: "When \(name) changes", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            } else {
                let count = watchPaths.count
                parts.append(String(localized: "When \(count) paths change", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        if !queueDirectories.isEmpty {
            let name = (queueDirectories[0] as NSString).lastPathComponent
            parts.append(String(localized: "When files arrive in \(name)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        if startOnMount { parts.append(String(localized: "When a volume mounts", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)) }
        // KeepAlive implies starting at load; don't repeat it.
        if runAtLoad && !keepAliveStarts {
            parts.append(isDaemon
                ? String(localized: "at boot", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "at login", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        if parts.isEmpty {
            return onDemandServices
                ? String(localized: "When another process asks for it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "On demand", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        var text = parts.joined(separator: " · ")
        if !CoreLocalization.isNonEnglish {
            text = text.prefix(1).uppercased() + text.dropFirst()
        }
        return text
    }

    static func keepAliveWords(_ key: String) -> String {
        switch key {
        case "NetworkState": String(localized: "the network is up", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case "PathState": String(localized: "a path exists", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case "OtherJobEnabled", "OtherJobActive": String(localized: "another job is running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case "Crashed": String(localized: "it crashed", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case "SuccessfulExit": String(localized: "on exit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case "AfterInitialDemand": String(localized: "first started", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        default: key
        }
    }

    /// The summary for use mid-sentence: "every 30 minutes", but "Mondays at 09:30".
    public var summaryInSentence: String {
        let text = summary
        if CoreLocalization.isNonEnglish { return text }
        let properNouns = Self.weekdayNames + Self.monthNames.filter { !$0.isEmpty }
        if properNouns.contains(where: { text.hasPrefix($0) }) { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    public static func describe(interval s: Int) -> String {
        if s % 86400 == 0 {
            let n = s / 86400
            return n == 1
                ? String(localized: "Every day", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "Every \(n) days", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        if s % 3600 == 0 {
            let n = s / 3600
            return n == 1
                ? String(localized: "Every hour", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "Every \(n) hours", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        if s % 60 == 0 {
            let n = s / 60
            return n == 1
                ? String(localized: "Every minute", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "Every \(n) minutes", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        return s == 1
            ? String(localized: "Every second", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            : String(localized: "Every \(s) seconds", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
    }

    static var weekdayNames: [String] {
        [
            String(localized: "Sundays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Mondays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Tuesdays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Wednesdays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Thursdays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Fridays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Saturdays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "Sundays", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
        ]
    }

    static var monthNames: [String] {
        [
            "",
            String(localized: "January", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "February", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "March", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "April", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "May", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "June", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "July", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "August", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "September", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "October", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "November", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
            String(localized: "December", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
        ]
    }

    public static func describe(calendar c: [String: Int]) -> String {
        let minute = c["Minute"], hour = c["Hour"], day = c["Day"], weekday = c["Weekday"], month = c["Month"]
        let monthName = month.flatMap { (1...12).contains($0) ? monthNames[$0] : nil }
        let when: String?
        if let w = weekday, (0...7).contains(w) {
            // With Day as well, launchd runs on either one (like cron).
            let wName = weekdayNames[w]
            if let d = day {
                if let mo = monthName {
                    when = String(localized: "\(wName) and day \(d) in \(mo)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                } else {
                    when = String(localized: "\(wName) and on day \(d) of each month", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                }
            } else if let mo = monthName {
                when = String(localized: "\(wName) in \(mo)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                when = wName
            }
        } else if let d = day {
            if let mo = monthName {
                when = String(localized: "On day \(d) of \(mo)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            } else {
                when = String(localized: "On day \(d) of each month", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
        } else if let mo = monthName {
            when = String(localized: "Every day in \(mo)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        } else if hour != nil {
            when = String(localized: "Daily", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        } else {
            when = nil
        }

        if let when {
            switch (hour, minute) {
            case let (h?, m?):
                let hm = String(format: "%02d:%02d", h, m)
                return String(localized: "\(when) at \(hm)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case let (h?, nil):
                let range = String(format: "%02d:00–%02d:59", h, h)
                return String(localized: "\(when) every minute of \(range)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case let (nil, m?):
                let mm = String(format: "%02d", m)
                return String(localized: "\(when) every hour at :\(mm)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case (nil, nil):
                return String(localized: "\(when) every minute", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
        }
        if let m = minute {
            let mm = String(format: "%02d", m)
            return String(localized: "Every hour at :\(mm)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        return String(localized: "Every minute", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
    }

    /// The next few calendar-triggered run times after `date`. Day 31 only matches
    /// months that have one, and Day with Weekday matches either (as launchd does).
    public func nextRuns(after date: Date = Date(), count: Int = 4) -> [Date] {
        let patterns = calendar.flatMap(Self.datePatterns)
        guard !patterns.isEmpty else { return [] }
        let cal = Calendar.current
        var results: [Date] = []
        var cursor = date
        for _ in 0..<count {
            var best: Date?
            for comps in patterns {
                guard let next = cal.nextDate(after: cursor, matching: comps, matchingPolicy: .strict),
                      comps.day == nil || cal.component(.day, from: next) == comps.day else { continue }
                if best == nil || next < best! { best = next }
            }
            guard let b = best else { break }
            results.append(b)
            cursor = b.addingTimeInterval(1)
        }
        return results
    }

    /// One calendar entry as Calendar search patterns: two when it has both Day and
    /// Weekday, none when a value is out of range.
    static func datePatterns(_ c: [String: Int]) -> [DateComponents] {
        let ranges: [String: ClosedRange<Int>] = ["Minute": 0...59, "Hour": 0...23, "Day": 1...31, "Weekday": 0...7, "Month": 1...12]
        guard ranges.allSatisfy({ key, range in c[key].map(range.contains) ?? true }) else { return [] }
        var base = DateComponents()
        base.minute = c["Minute"]
        base.hour = c["Hour"]
        base.month = c["Month"]
        if base.minute == nil { base.second = 0 }
        var byDay = base, byWeekday = base
        byDay.day = c["Day"]
        byWeekday.weekday = c["Weekday"].map { ($0 % 7) + 1 }  // launchd 0=Sun, Calendar 1=Sun
        switch (c["Day"], c["Weekday"]) {
        case (_?, _?): return [byDay, byWeekday]
        case (_?, nil): return [byDay]
        case (nil, _?): return [byWeekday]
        case (nil, nil): return [base]
        }
    }
}
