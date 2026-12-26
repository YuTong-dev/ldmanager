import Foundation

public enum Severity: Int, Comparable, Codable, Sendable {
    case info, warning, error
    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

/// One-click remedies the app and CLI can offer for a finding.
public enum Fix: Hashable, Codable, Sendable {
    case disable
    case load
    case restart
    case trash
    case chooseProgram
    case revealPlist
    case editPlist
    case openTerminal(directory: String)
    case removeQuarantine(path: String)
    case createDirectory(path: String)
    case fixPermissions
    case openLoginItems

    public var title: String {
        switch self {
        case .disable: String(localized: "Disable job", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .load: String(localized: "Load job", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .restart: String(localized: "Restart job", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .trash: String(localized: "Move to Trash…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .chooseProgram: String(localized: "Choose program…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .revealPlist: String(localized: "Reveal plist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .editPlist: String(localized: "Edit job…", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .openTerminal: String(localized: "Open Terminal there", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .removeQuarantine: String(localized: "Remove quarantine", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .createDirectory: String(localized: "Create folder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .fixPermissions: String(localized: "Fix owner & permissions", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .openLoginItems: String(localized: "Open Login Items settings", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }

    public var detail: String {
        switch self {
        case .disable: String(localized: "Stop launchd from starting it until you’re ready. Reversible.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .load: String(localized: "Load it into launchd now so its triggers take effect.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .restart: String(localized: "launchd opens a fresh log file when it starts the job again.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .trash: String(localized: "Remove the leftover file. A backup is kept in Recent Changes.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .chooseProgram: String(localized: "Point the job at a program that exists. Shows a diff before saving.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .revealPlist: String(localized: "Show the plist in Finder.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .editPlist: String(localized: "Open the job editor.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .openTerminal(let d): String(localized: "Investigate in \((d as NSString).abbreviatingWithTildeInPath).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .removeQuarantine(let p): String(localized: "Clear macOS’s download flag from \((p as NSString).lastPathComponent) so launchd accepts it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .createDirectory(let p): String(localized: "Create \((p as NSString).abbreviatingWithTildeInPath) so launchd can write the log.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .fixPermissions: String(localized: "Set the owner and mode launchd requires.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case .openLoginItems: String(localized: "Turn it back on under App Background Activity. Only you can change this switch.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }
}

public struct CheckResult: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// nil = not applicable / skipped.
    public let passed: Bool?
    public let note: String?
}

public struct Finding: Identifiable, Sendable {
    public let id: String
    public let severity: Severity
    public let headline: String
    public let detail: String
    public let fixes: [Fix]
    /// Invariant English key (matching the unlocalized English headline) used by `Dismissal`
    /// so dismissals stay valid across language switches and older `dismissed.json` files.
    public let key: String

    public init(id: String, severity: Severity, headline: String, detail: String, fixes: [Fix], key: String? = nil) {
        self.id = id
        self.severity = severity
        self.headline = headline
        self.detail = detail
        self.fixes = fixes
        self.key = key ?? headline
    }
}

public struct Diagnosis: Identifiable, @unchecked Sendable {
    public let job: Job
    public let checks: [CheckResult]
    public let findings: [Finding]

    public init(job: Job, checks: [CheckResult], findings: [Finding]) {
        self.job = job
        self.checks = checks
        self.findings = findings
    }

    public var id: String { job.id }
    public var worst: Severity? { findings.map(\.severity).max() }
    public var isProblem: Bool { (worst ?? .info) >= .warning }
    public var primary: Finding? { findings.max { $0.severity < $1.severity } }
}

/// Answers "why isn't my job running?". Pure checks over the job's plist, the
/// file system and launchd state; nothing here changes anything. Every rule was
/// checked against what launchd actually does on macOS 27 with throwaway jobs.
public enum Doctor {
    public static func problems(in jobs: [Job]) -> [Diagnosis] {
        jobs.filter { !$0.scope.isApple }
            .map(diagnose)
            .filter(\.isProblem)
            .sorted { ($0.worst ?? .info, $0.job.label) > ($1.worst ?? .info, $1.job.label) }
    }

    public static func diagnose(_ job: Job) -> Diagnosis {
        var checks: [CheckResult] = []
        var findings: [Finding] = []
        let def = job.definition
        let plist = def.url.path

        func check(_ id: String, _ name: String, _ passed: Bool?, _ note: String? = nil) {
            checks.append(CheckResult(id: id, name: name, passed: passed, note: note))
        }
        func find(_ id: String, _ sev: Severity, _ key: String, _ headline: String, _ detail: String, _ fixes: [Fix] = []) {
            findings.append(Finding(id: id, severity: sev, headline: headline, detail: detail, fixes: fixes, key: key))
        }
        func done() -> Diagnosis { Diagnosis(job: job, checks: checks, findings: findings) }

        // 1. Can the file be read and parsed the way launchd does?
        if def.unreadable {
            check("plist",
                  String(localized: "Plist can be checked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                  nil,
                  String(localized: "Root-only file: launchd reads it, LD Manager can’t", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("unreadable", .info,
                 "LD Manager can’t read this plist",
                 String(localized: "LD Manager can’t read this plist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "Only root can read it. launchd reads job plists as root, so the job works normally; its settings just can’t be checked here.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            runtimeChecks(job, checks: &checks, findings: &findings)
            return done()
        }
        if def.lenientOnly {
            check("plist",
                  String(localized: "Plist can be checked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                  nil,
                  String(localized: "launchd accepts it; macOS’s plist parser doesn’t", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("lenient", .warning,
                 "LD Manager can’t check this plist",
                 String(localized: "LD Manager can’t check this plist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "launchd reads it, but macOS’s own plist parser rejects part of it (for example a malformed number or invalid text), so its settings can’t be checked here. It probably loads; fixing the file makes it checkable.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.editPlist, .revealPlist])
            runtimeChecks(job, checks: &checks, findings: &findings)
            return done()
        }
        if def.isEmptyPlaceholder {
            check("plist",
                  String(localized: "Plist defines a job", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                  nil,
                  String(localized: "Empty placeholder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            let detail = hasQuarantine(plist)
                ? String(localized: "This plist defines no job (no Label and no program), so launchd skips it and nothing runs. Apps sometimes leave these behind; Google’s updater does. It also carries macOS’s download flag. It’s safe to leave it or move it to the Trash.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "This plist defines no job (no Label and no program), so launchd skips it and nothing runs. Apps sometimes leave these behind; Google’s updater does. It’s safe to leave it or move it to the Trash.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            find("placeholder", .info,
                 "Empty placeholder, launchd ignores it",
                 String(localized: "Empty placeholder, launchd ignores it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 detail,
                 [.trash, .revealPlist])
            return done()
        }
        if let err = def.parseError {
            check("plist",
                  String(localized: "Plist is valid", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                  false, err)
            if job.isLoaded {
                find("plist", .warning,
                     "The plist on disk is broken",
                     String(localized: "The plist on disk is broken", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd is still running the copy it loaded earlier, but it will refuse this file at the next login or reload: \(err)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist, .revealPlist])
            } else {
                find("plist", .error,
                     "launchd can’t read this plist",
                     String(localized: "launchd can’t read this plist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "\(err) launchd skips it at login without telling you; only the system log records it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist, .revealPlist])
            }
            return done()
        }
        check("plist",
              String(localized: "Plist is valid", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
              true)

        // 2. A quarantined plist is refused outright (measured: bootstrap error 5).
        let plistQuarantined = hasQuarantine(plist)
        let quarantineCheckName = String(localized: "Plist isn’t quarantined", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if plistQuarantined {
            check("plistquarantine", quarantineCheckName, false,
                  String(localized: "Carries macOS’s download flag", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            if job.isLoaded {
                find("plistquarantine", .warning,
                     "Its plist is quarantined",
                     String(localized: "Its plist is quarantined", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "It’s loaded now, but the plist carries macOS’s download flag and launchd refuses quarantined plists, so it won’t load again at the next login or reload.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.removeQuarantine(path: plist)])
            } else {
                find("plistquarantine", .error,
                     "launchd refuses this file: it’s quarantined",
                     String(localized: "launchd refuses this file: it’s quarantined", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "The plist carries macOS’s download flag (com.apple.quarantine), usually because it came from a download. launchd won’t load quarantined plists, at login or by hand, so this job never runs.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.removeQuarantine(path: plist), .revealPlist])
            }
        } else {
            check("plistquarantine", quarantineCheckName, true)
        }

        // 3. Label
        let labelCheckName = String(localized: "Has a usable Label", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if def.declaredLabel == nil {
            let note: String
            let detail: String
            switch def.raw["Label"] {
            case nil:
                note = String(localized: "Label is missing", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                detail = String(localized: "Its Label is missing. launchd needs a Label to load a job, so it refuses this file and skips it at login without saying so.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case is String:
                note = String(localized: "Label is blank", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                detail = String(localized: "Its Label is blank. launchd needs a Label to load a job, so it refuses this file and skips it at login without saying so.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case let value?:
                let type = typeName(value)
                note = String(localized: "Label is a \(type), not text", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                detail = String(localized: "Its Label is a \(type), not text. launchd needs a Label to load a job, so it refuses this file and skips it at login without saying so.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            check("label", labelCheckName, false, note)
            find("label", .error,
                 "Plist has no usable Label",
                 String(localized: "Plist has no usable Label", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 detail,
                 [.editPlist, .revealPlist])
        } else if def.label != def.fileStem {
            check("label", labelCheckName, true,
                  String(localized: "Label \(def.label) differs from the file name — that’s fine", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        } else {
            check("label", labelCheckName, true)
        }

        // 4. Program
        checkProgram(def, check: check, find: find)

        // 5. ~ and relative paths (launchd never expands ~)
        checkPaths(def, check: check, find: find)

        // 6. Ownership and permissions of the plist (stat follows symlinks)
        checkPermissions(job, check: check, find: find)

        // 7. Log files
        checkLogs(job, check: check, find: find)

        // 8. Triggers and watched paths
        checkTriggers(job, check: check, find: find)

        // 9. launchd state
        let refusedEarlier = programRefused(def)
            || findings.contains { $0.severity == .error && ["plistquarantine", "label", "perms"].contains($0.id) }
        runtimeChecks(job, checks: &checks, findings: &findings, refusedEarlier: refusedEarlier)
        return done()
    }

    // MARK: Program

    /// launchd refuses to load the plist at all: no program, or a Program key that
    /// isn't a full path. Measured: bootstrap error 5, "Invalid or missing Program".
    static func programRefused(_ def: JobDefinition) -> Bool {
        guard def.bundleProgram == nil else { return false }
        if let p = def.programKey { return !p.hasPrefix("/") }
        return ((def.raw["ProgramArguments"] as? [Any]) ?? []).isEmpty
    }

    static func checkProgram(_ def: JobDefinition, check: (String, String, Bool?, String?) -> Void,
                             find: (String, Severity, String, String, String, [Fix]) -> Void) {
        let name = String(localized: "Program exists and is executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if def.bundleProgram != nil {
            check("program", name, nil, String(localized: "Bundle-relative program", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            return
        }
        if let args = def.raw["ProgramArguments"] as? [Any], let i = args.firstIndex(where: { !($0 is String) }) {
            find("programargs", .warning,
                 "One of its arguments isn’t text",
                 String(localized: "One of its arguments isn’t text", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "ProgramArguments item \(i + 1) is \(describeValue(args[i])), but launchd expects text for every item, so the command may not run as written.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.editPlist])
        }
        if let key = def.programKey, !key.hasPrefix("/") {
            check("program", name, false,
                  key.isEmpty
                    ? String(localized: "Program is empty", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "\(key) — not a full path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("program", .error,
                 "Its Program isn’t a full path",
                 String(localized: "Its Program isn’t a full path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 key.isEmpty
                    ? String(localized: "Program is empty. launchd only accepts a Program that starts with /, so it refuses to load this job. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "launchd only accepts a Program that starts with /, so it refuses to load this job. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.chooseProgram])
            return
        }
        guard let program = def.program, !program.isEmpty else {
            if programRefused(def) {
                check("program", name, false, String(localized: "No Program or ProgramArguments", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     "It has no program to run",
                     String(localized: "It has no program to run", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "Neither Program nor ProgramArguments is set, so launchd refuses to load it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist])
            } else {
                check("program", name, false, String(localized: "The first ProgramArguments item isn’t a path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     "It has no program to run",
                     String(localized: "It has no program to run", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "The first item of ProgramArguments, which names the program, is empty or isn’t text, so launchd has nothing to run.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist])
            }
            return
        }
        if program.hasPrefix("~") {
            check("program", name, false, String(localized: "\(program) — launchd doesn’t expand ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("program", .error,
                 "Its program path uses ~",
                 String(localized: "Its program path uses ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "launchd isn’t a shell and doesn’t expand ~, so every start fails with exit 78. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.chooseProgram])
            return
        }
        let resolved: String?
        if program.hasPrefix("/") {
            resolved = program
        } else if program.contains("/") {
            let base = def.workingDirectory.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/"
            resolved = URL(fileURLWithPath: base).appendingPathComponent(program).standardizedFileURL.path
        } else {
            resolved = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].map { "\($0)/\(program)" }.first {
                FileManager.default.fileExists(atPath: $0)
            }
            if resolved == nil {
                check("program", name, false, String(localized: "\(program) — not in launchd’s search path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     "launchd can’t find its program",
                     String(localized: "launchd can’t find its program", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd looks for “\(program)” only in /usr/bin, /bin, /usr/sbin and /sbin — not your shell’s PATH — so every start fails with exit 78. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.chooseProgram])
                return
            }
        }
        guard let path = resolved else { return }
        switch pathState(path) {
        case .unknown:
            check("program", name, nil, String(localized: "\(abbreviate(path)) — can’t check (no permission)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            return
        case .missing:
            check("program", name, false, String(localized: "\(abbreviate(path)) — not found", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("program", .error,
                 missingProgramKey(program),
                 missingProgramHeadline(program),
                 String(localized: "The program the job points at, \(abbreviate(path)), doesn’t exist, so every start fails immediately (exit 78).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.chooseProgram, .disable, .revealPlist])
            return
        case .exists: break
        }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue {
            check("program", name, false, String(localized: "\(abbreviate(path)) — a folder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("program", .error,
                 "Its program is a folder",
                 String(localized: "Its program is a folder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "\(abbreviate(path)) is a folder, not a program, so every start fails with exit 78.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.chooseProgram])
            return
        }
        let runsAsRoot = def.scope.isDaemon && def.userName == nil
        guard isExecutable(path, runsAsRoot: runsAsRoot) else {
            if let userName = def.userName {
                check("program", name, nil, String(localized: "\(abbreviate(path)) — can’t check for user \(userName)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                return
            }
            check("program", name, false, String(localized: "\(abbreviate(path)) — not executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("program", .error,
                 "Its program isn’t executable",
                 String(localized: "Its program isn’t executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "\(abbreviate(path)) exists but doesn’t have execute permission, so every start fails with exit 78.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.chooseProgram, .revealPlist])
            return
        }
        // A script: its #! interpreter must exist and be executable too.
        var execd = path
        if let line = shebang(path) {
            let interpreter = line.interpreter
            if line.crlf {
                check("program", name, false, String(localized: "\(abbreviate(path)) — Windows line endings", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     "Its script has Windows line endings",
                     String(localized: "Its script has Windows line endings", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "The #! line of \(abbreviate(path)) ends in a carriage return, so macOS looks for an interpreter that doesn’t exist and every start fails with exit 78. Convert the script to LF line endings.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.revealPlist])
                return
            }
            switch pathState(interpreter) {
            case .missing:
                check("program", name, false, String(localized: "\(abbreviate(path)) — interpreter \(interpreter) missing", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     missingProgramKey(interpreter),
                     missingProgramHeadline(interpreter),
                     String(localized: "\(abbreviate(path)) starts with #!\(interpreter), which doesn’t exist, so every start fails with exit 78.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.revealPlist, .disable])
                return
            case .unknown:
                check("program", name, nil, String(localized: "\(abbreviate(path)) — can’t check its interpreter \(interpreter)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                return
            case .exists: break
            }
            var interpIsDir: ObjCBool = false
            FileManager.default.fileExists(atPath: interpreter, isDirectory: &interpIsDir)
            let anyX = ((try? FileManager.default.attributesOfItem(atPath: interpreter))?[.posixPermissions] as? NSNumber)
                .map { $0.intValue & 0o111 != 0 } ?? true
            if interpIsDir.boolValue || !anyX || (!runsAsRoot && def.userName == nil && access(interpreter, X_OK) != 0) {
                check("program", name, false, String(localized: "\(abbreviate(path)) — interpreter \(interpreter) not executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("program", .error,
                     "Its script’s interpreter isn’t executable",
                     String(localized: "Its script’s interpreter isn’t executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     interpIsDir.boolValue
                        ? String(localized: "\(abbreviate(path)) starts with #!\(interpreter), which is a folder, so every start fails with exit 78.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "\(abbreviate(path)) starts with #!\(interpreter), which is not executable, so every start fails with exit 78.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.revealPlist, .disable])
                return
            }
            if (interpreter as NSString).lastPathComponent == "env" {
                checkEnvLookup(line.arguments, script: path, def: def, find: find)
            } else {
                if shebang(interpreter) != nil {
                    find("interpreter", .warning,
                         "Its script’s interpreter is itself a script",
                         String(localized: "Its script’s interpreter is itself a script", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                         String(localized: "\(abbreviate(path)) starts with #!\(interpreter), which is a script too. macOS doesn’t run an interpreter that is a script, so the job’s script runs under /bin/sh instead.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                         [.revealPlist])
                }
                execd = interpreter
            }
        }
        check("program", name, true, abbreviate(path))

        // Quarantine on the program: only matters for code macOS hasn't approved.
        // Measured: a binary whose flag lacks 0x40 (user approved) sits "running" with
        // a PID but never starts; 0x04 (hard) can't be spawned at all; scripts run.
        let quarantineCheckName = String(localized: "Program isn’t blocked by quarantine", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if execd == path && shebangInterpreter(path) != nil {
            check("quarantine", quarantineCheckName, true, nil)
            return
        }
        switch quarantineFlags(execd) {
        case nil:
            check("quarantine", quarantineCheckName, true, nil)
        case let f? where f & 0x04 != 0:
            check("quarantine", quarantineCheckName, false, String(localized: "Hard quarantine", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("quarantine", .error,
                 "macOS blocks its program",
                 String(localized: "macOS blocks its program", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "\(abbreviate(execd)) carries a hard quarantine flag, so macOS refuses to start it (exit 78).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.removeQuarantine(path: execd)])
        case let f? where f & 0x40 == 0:
            check("quarantine", quarantineCheckName, false, String(localized: "Quarantined, never approved", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("quarantine", .error,
                 "Its program is quarantined and may never start",
                 String(localized: "Its program is quarantined and may never start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "\(abbreviate(execd)) came from a download and hasn’t been approved. macOS holds such a program before it starts: launchd shows it as running with a PID, but it never actually runs, and a “not opened” dialog may appear. Remove the flag if you trust it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.removeQuarantine(path: execd)])
        default:
            check("quarantine", quarantineCheckName, true, String(localized: "Downloaded, approved", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
    }

    // MARK: Paths

    static func checkPaths(_ def: JobDefinition, check: (String, String, Bool?, String?) -> Void,
                           find: (String, Severity, String, String, String, [Fix]) -> Void) {
        // The shell expands ~ in a -c script, but not in the arguments after it.
        let script = shellScriptIndex(def.commandLine)
        let tildeArgs = def.commandLine.enumerated().filter { i, arg in
            i > 0 && i != script && (arg == "~" || arg.hasPrefix("~/") || (arg.hasPrefix("~") && arg.contains("/")))
        }.map(\.element)
        if !tildeArgs.isEmpty {
            check("tilde", String(localized: "Arguments don’t rely on ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale), false, tildeArgs.joined(separator: " "))
            find("tilde", .warning,
                 "Its arguments contain ~",
                 String(localized: "Its arguments contain ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "launchd passes \(tildeArgs.joined(separator: ", ")) literally: the program receives “~” instead of your home folder. Use full paths, or run it through /bin/sh -c.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.editPlist])
        }

        var workingDirOK = true
        if let wd = def.workingDirectory {
            let workdirCheckName = String(localized: "Working directory exists", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            if wd.hasPrefix("~") || !wd.hasPrefix("/") {
                workingDirOK = false
                let resolved = "/" + wd
                if pathState(resolved) != .exists {
                    check("workdir", workdirCheckName, false, wd)
                    find("workdir", .error,
                         wd.hasPrefix("~") ? "Its working directory uses ~" : "Its working directory isn’t a full path",
                         wd.hasPrefix("~")
                            ? String(localized: "Its working directory uses ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                            : String(localized: "Its working directory isn’t a full path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                         String(localized: "launchd doesn’t expand ~ and treats \(wd) as relative to /, which doesn’t exist, so every start fails with exit 78. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                         [.editPlist])
                }
            } else if pathState(wd) == .missing {
                workingDirOK = false
                check("workdir", workdirCheckName, false, abbreviate(wd))
                find("workdir", .error,
                     "Its working directory doesn’t exist",
                     String(localized: "Its working directory doesn’t exist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd can’t change to \(abbreviate(wd)), so every start fails with exit 78 before the program runs.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist, .disable])
            } else {
                check("workdir", workdirCheckName, true, abbreviate(wd))
            }
        }

        // launchd resolves a relative log path (~ included) against the working
        // directory, or / without one, and creates missing folders there.
        let relativeLogs = Set([def.standardOutPath, def.standardErrorPath].compactMap { $0 }).filter { !$0.hasPrefix("/") }
        for path in relativeLogs.sorted() {
            let base = (workingDirOK ? def.workingDirectory.flatMap { $0.hasPrefix("/") ? $0 : nil } : nil) ?? "/"
            let resolved = URL(fileURLWithPath: base).appendingPathComponent(path).path
            let tilde = path.hasPrefix("~")
            var blocked: Bool
            switch logAccess(resolved, user: RunAs(def)) {
            case .blocked: blocked = true
            case .unknown: continue
            case .ok: blocked = false
            }
            // / is the read-only system volume: nothing new can be made there.
            var dir = (resolved as NSString).deletingLastPathComponent
            while dir.count > 1 && !FileManager.default.fileExists(atPath: dir) { dir = (dir as NSString).deletingLastPathComponent }
            if dir == "/" { blocked = true }
            if blocked {
                find("tildepath", .error,
                     tilde ? "Its log path uses ~, so the job can’t start" : "Its log path isn’t a full path, so the job can’t start",
                     tilde
                        ? String(localized: "Its log path uses ~, so the job can’t start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "Its log path isn’t a full path, so the job can’t start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     tilde
                        ? String(localized: "launchd doesn’t expand ~. It treats \(path) as relative to \(abbreviate(base)), can’t create or open the log there, and every start fails with exit 78. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "It treats \(path) as relative to \(abbreviate(base)), can’t create or open the log there, and every start fails with exit 78. Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist])
            } else if tilde {
                find("tildepath", .warning,
                     "Its log goes to a folder named ~",
                     String(localized: "Its log goes to a folder named ~", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd doesn’t expand ~: it writes the log to \(abbreviate(resolved)), creating a folder literally named “~” in \(abbreviate(base)). Use the full path.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist])
            }
        }
    }

    // MARK: Permissions

    static func checkPermissions(_ job: Job, check: (String, String, Bool?, String?) -> Void,
                                 find: (String, Severity, String, String, String, [Fix]) -> Void) {
        var st = stat()
        guard stat(job.definition.url.path, &st) == 0 else { return }
        let mode = Int(st.st_mode) & 0o7777
        let me = getuid()
        let name = String(localized: "Owner and permissions are what launchd expects", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if mode & 0o002 != 0 {
            let octal = String(mode, radix: 8)
            check("perms", name, false, String(localized: "writable by everyone (\(octal))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("perms", .error,
                 "launchd won’t load this plist: anyone can edit it",
                 String(localized: "launchd won’t load this plist: anyone can edit it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 job.isLoaded
                    ? String(localized: "The plist is writable by every user, and launchd refuses such files (it reports only “Input/output error”). It’s running now, but it won’t load again at the next login or reload.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "The plist is writable by every user, and launchd refuses such files (it reports only “Input/output error”).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.fixPermissions])
            return
        }
        if job.scope == .user {
            if st.st_uid != me && st.st_uid != 0 {
                check("perms", name, false, String(localized: "owned by user \(String(st.st_uid))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("perms", .error,
                     "launchd won’t load this plist: it belongs to another user",
                     String(localized: "launchd won’t load this plist: it belongs to another user", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     job.isLoaded
                        ? String(localized: "launchd only loads your agents from plists owned by you or by root. It’s running now, but it won’t load again at the next login or reload.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "launchd only loads your agents from plists owned by you or by root.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.fixPermissions])
                return
            }
            if mode & 0o020 != 0 && st.st_gid == 12 {  // everyone
                check("perms", name, false, String(localized: "writable by group everyone", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("perms", .warning,
                     "Others can edit what runs as you",
                     String(localized: "Others can edit what runs as you", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "Anyone in the group “everyone” can change this plist, and launchd will run whatever it says as you.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.fixPermissions])
                return
            }
        } else {
            if st.st_uid != 0 {
                check("perms", name, false, String(localized: "not owned by root", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("perms", .error,
                     "launchd won’t load this plist: it isn’t owned by root",
                     String(localized: "launchd won’t load this plist: it isn’t owned by root", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     job.isLoaded
                        ? String(localized: "Plists in /Library must belong to root. It’s running now, but it won’t load again at the next login or reload.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "Plists in /Library must belong to root.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.fixPermissions])
                return
            }
            if mode & 0o020 != 0 {
                let group = getgrgid(st.st_gid).map { String(cString: $0.pointee.gr_name) } ?? "\(st.st_gid)"
                check("perms", name, false, String(localized: "writable by group \(group)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("perms", .warning,
                     job.scope.isDaemon ? "Its group can make it run anything as root" : "Its group can change what runs for every user",
                     job.scope.isDaemon
                        ? String(localized: "Its group can make it run anything as root", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "Its group can change what runs for every user", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     job.scope.isDaemon
                        ? String(localized: "Anyone in the group “\(group)” can edit this plist, and launchd runs it as root.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "Anyone in the group “\(group)” can edit this plist.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.fixPermissions])
                return
            }
        }
        check("perms", name, true, nil)
    }

    // MARK: Logs

    static func checkLogs(_ job: Job, check: (String, String, Bool?, String?) -> Void,
                          find: (String, Severity, String, String, String, [Fix]) -> Void) {
        let def = job.definition
        let paths = Set([def.standardOutPath, def.standardErrorPath].compactMap { $0 })
            .filter { $0 != "/dev/null" && $0.hasPrefix("/") }
        guard !paths.isEmpty else { return }
        let name = String(localized: "Log can be written", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        var unknown: String?
        for path in paths.sorted() {
            let folder = (path as NSString).deletingLastPathComponent
            if job.pid != nil && pathState(folder) == .missing {
                check("logdir", name, false, String(localized: "\(abbreviate(folder)) deleted while running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                find("logdir", .warning,
                     "Its log was deleted while it’s running",
                     String(localized: "Its log was deleted while it’s running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "\(abbreviate(path)) no longer exists, but the running process still writes to the old, deleted file, so its output is lost until it restarts. launchd creates the folder and file again at the next start.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.restart])
                return
            }
            guard job.pid == nil else { continue }
            switch logAccess(path, user: RunAs(def)) {
            case .ok: break
            case .unknown:
                unknown = unknown ?? String(localized: "\(abbreviate(path)) — can’t check for user \(def.userName ?? "")", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            case .blocked(let reason):
                check("logdir", name, false, reason)
                find("logdir", job.isLoaded ? .error : .warning,
                     "launchd can’t open its log, so it won’t start",
                     String(localized: "launchd can’t open its log, so it won’t start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd opens \(abbreviate(path)) before starting the program, but \(reason). Every start fails with exit 78 and the program never runs.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist])
                return
            }
        }
        check("logdir", name, unknown == nil ? true : nil, unknown)
    }

    /// Who the job's program runs as, for permission checks.
    enum RunAs: Equatable {
        case me, root
        case other(String)

        init(_ def: JobDefinition) {
            guard def.scope.isDaemon else { self = .me; return }  // agents run as the logged-in user
            switch def.userName {
            case nil, "root": self = .root
            case let u? where u == NSUserName(): self = .me
            case let u?: self = .other(u)
            }
        }
    }

    enum LogAccess: Equatable { case ok, unknown, blocked(String) }

    /// Whether launchd can open a log path as the job's user (it creates missing
    /// folders itself). Agents run as us, so access() is authoritative for them; root
    /// is only stopped by a file in the way; another user is judged by mode bits.
    static func logAccess(_ path: String, user: RunAs) -> LogAccess {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            if isDir.boolValue {
                return .blocked(String(localized: "\(abbreviate(path)) is a folder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
            switch canAccess(path, W_OK, as: user) {
            case false?:
                if case .other(let u) = user {
                    return .blocked(String(localized: "\(abbreviate(path)) is read-only for \(u)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                }
                return .blocked(String(localized: "\(abbreviate(path)) is read-only for you", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            case nil: return .unknown
            case true?: return .ok
            }
        }
        var dir = (path as NSString).deletingLastPathComponent
        while dir.count > 1 && !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) {
            dir = (dir as NSString).deletingLastPathComponent
        }
        if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), !isDir.boolValue {
            return .blocked(String(localized: "\(abbreviate(dir)) is a file, not a folder", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        switch canAccess(dir, W_OK | X_OK, as: user) {
        case false?:
            if case .other(let u) = user {
                return .blocked(String(localized: "\(abbreviate(dir)) isn’t writable by \(u)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
            return .blocked(String(localized: "\(abbreviate(dir)) isn’t writable by you", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case nil: return .unknown
        case true?: return .ok
        }
    }

    /// access() for another user, from the owner, group and mode bits (ACLs aside).
    /// nil when it can't be judged: an unknown user, or a path we can't stat.
    static func canAccess(_ path: String, _ mode: Int32, as user: RunAs) -> Bool? {
        switch user {
        case .me: return access(path, mode) == 0
        case .root: return true
        case .other(let name):
            guard let pw = getpwnam(name) else { return nil }
            let uid = pw.pointee.pw_uid, gid = pw.pointee.pw_gid
            if uid == 0 { return true }
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            var count: Int32 = 64
            var groups = [Int32](repeating: 0, count: Int(count))
            if getgrouplist(name, Int32(bitPattern: gid), &groups, &count) == -1 { return nil }
            let inGroup = groups.prefix(Int(count)).contains(Int32(bitPattern: st.st_gid))
            let shift: Int = st.st_uid == uid ? 6 : inGroup ? 3 : 0
            let bits = (Int(st.st_mode) >> shift) & 0o7
            let needed = (mode & W_OK != 0 ? 0o2 : 0) | (mode & X_OK != 0 ? 0o1 : 0) | (mode & R_OK != 0 ? 0o4 : 0)
            return bits & needed == needed
        }
    }

    // MARK: Triggers

    static func checkTriggers(_ job: Job, check: (String, String, Bool?, String?) -> Void,
                              find: (String, Severity, String, String, String, [Fix]) -> Void) {
        let def = job.definition
        let schedule = def.schedule
        let ignoredWatch = (def.watchPaths + def.queueDirectories).filter { !$0.hasPrefix("/") && !$0.hasPrefix("~") }
        if !ignoredWatch.isEmpty {
            let only = !schedule.hasTrigger
            let emptyPath = String(localized: "An empty path", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            let names = ignoredWatch.map { $0.isEmpty ? emptyPath : $0 }.joined(separator: ", ")
            find("watch", only ? .error : .warning,
                 "A watched path is ignored",
                 String(localized: "A watched path is ignored", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 only
                    ? String(localized: "\(names) doesn’t start with /, so launchd ignores it and changes there never start the job. Nothing else starts it either, so it never runs by itself.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "\(names) doesn’t start with /, so launchd ignores it and changes there never start the job.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.editPlist])
        }

        // Settings launchd ignores because of their type or value: the author meant it to start.
        var ignored: [String] = []
        for key in ["RunAtLoad", "StartOnMount", "OnDemand", "Disabled"] {
            if let v = def.raw[key], JobDefinition.strictBool(v) == nil {
                ignored.append(String(localized: "\(key) is \(describeValue(v)), not true or false, so launchd ignores it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        if let v = def.raw["StartInterval"], def.startInterval == nil {
            ignored.append(String(localized: "StartInterval is \(describeValue(v)), not a whole number of seconds above 0, so launchd sets no timer.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        }
        if let v = def.raw["KeepAlive"], JobDefinition.strictBool(v) == nil {
            if let d = v as? [String: Any] {
                let before = ignored.count
                for key in ["SuccessfulExit", "Crashed", "AfterInitialDemand"] {
                    if let x = d[key], JobDefinition.strictBool(x) == nil {
                        ignored.append(String(localized: "KeepAlive’s \(key) is \(describeValue(x)), not true or false, so launchd ignores it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                    }
                }
                if d.isEmpty {
                    ignored.append(String(localized: "KeepAlive is an empty dictionary, which does nothing.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                } else if def.keepAlive == .never && ignored.count == before {
                    let keys = d.keys.sorted().joined(separator: String(localized: " and ", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                    let hasNetworkState = d["NetworkState"] != nil
                    if d.count == 1 {
                        ignored.append(hasNetworkState
                            ? String(localized: "KeepAlive only has \(keys), which on its own never starts it (macOS no longer uses NetworkState).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                            : String(localized: "KeepAlive only has \(keys), which on its own never starts it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                    } else {
                        ignored.append(hasNetworkState
                            ? String(localized: "KeepAlive only has \(keys), which on their own never start it (macOS no longer uses NetworkState).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                            : String(localized: "KeepAlive only has \(keys), which on their own never start it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
                    }
                }
            } else {
                ignored.append(String(localized: "KeepAlive is \(describeValue(v)), not true, false or a dictionary, so launchd ignores it.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }
        if !ignored.isEmpty {
            let summary = ignored.joined(separator: " ")
            find("trigger", .warning,
                 "Its start setting is ignored",
                 String(localized: "Its start setting is ignored", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 schedule.hasTrigger
                    ? summary
                    : String(localized: "\(summary) Nothing else starts it, so it runs only when something starts it, such as Run Now.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.editPlist])
        }

        let triggerCheckName = String(localized: "Has a way to start", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        if schedule.hasTrigger {
            check("trigger", triggerCheckName, true, schedule.summary)
        } else if (job.runs ?? 0) > 0 {
            check("trigger", triggerCheckName, nil, String(localized: "Starts when asked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        } else if case .conditional(let keys)? = def.keepAlive {
            check("trigger", triggerCheckName, nil, String(localized: "Only starts when asked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            guard ignored.isEmpty else { return }
            if keys.contains("AfterInitialDemand") {
                find("trigger", .info,
                     "It only starts when asked, then stays running",
                     String(localized: "It only starts when asked, then stays running", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "KeepAlive has AfterInitialDemand, so launchd keeps it running only after something has started it once, such as Run Now or another program.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [])
            } else {
                find("trigger", .info,
                     "It only restarts after a crash",
                     String(localized: "It only restarts after a crash", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "KeepAlive’s Crashed setting restarts it after a crash, but nothing starts it the first time.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [])
            }
        } else {
            check("trigger", triggerCheckName, nil, String(localized: "Only starts when asked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            guard ignored.isEmpty else { return }
            find("trigger", .info,
                 "It only starts when asked",
                 String(localized: "It only starts when asked", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "Nothing in its plist makes launchd start it: no RunAtLoad, schedule, KeepAlive, watched paths, sockets or events. It runs only when something starts it, such as Run Now or another program.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [])
        }
    }

    // MARK: Runtime

    static func runtimeChecks(_ job: Job, checks: inout [CheckResult], findings: inout [Finding], refusedEarlier: Bool = false) {
        let def = job.definition
        func check(_ id: String, _ name: String, _ passed: Bool?, _ note: String? = nil) {
            checks.append(CheckResult(id: id, name: name, passed: passed, note: note))
        }
        func find(_ id: String, _ sev: Severity, _ key: String, _ headline: String, _ detail: String, _ fixes: [Fix] = []) {
            findings.append(Finding(id: id, severity: sev, headline: headline, detail: detail, fixes: fixes, key: key))
        }
        let enabledCheckName = String(localized: "Enabled in launchd", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        guard !job.isDisabled else {
            check("enabled", enabledCheckName, false, String(localized: "Disabled — skipped runtime checks", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            return
        }
        check("enabled", enabledCheckName, true)

        if let bg = job.background {
            let bgCheckName = String(localized: "Allowed in App Background Activity", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            if bg.isOn {
                check("background", bgCheckName, true)
            } else {
                check("background", bgCheckName, false, bg.summary)
                find("background", .error,
                     bg.isAllowed ? "It’s switched off in Login Items" : "A policy blocks it from running in the background",
                     bg.isAllowed
                        ? String(localized: "It’s switched off in Login Items", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "A policy blocks it from running in the background", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     bg.isAllowed
                        ? String(localized: "launchd has it enabled, but System Settings → General → Login Items → App Background Activity has it switched off, so macOS won’t let it run.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "A management profile or system policy disallows it in Background Items, so macOS won’t let it run.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     bg.isAllowed ? [.openLoginItems] : [])
            }
        }

        if let loadedFrom = job.detail?.path, loadedFrom != def.url.path,
           URL(fileURLWithPath: loadedFrom).resolvingSymlinksInPath().path != def.url.resolvingSymlinksInPath().path {
            find("otherfile", .warning,
                 "launchd is running a different file with this Label",
                 String(localized: "launchd is running a different file with this Label", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 String(localized: "launchd loaded “\(def.label)” from \(abbreviate(loadedFrom)), not from this file, so this plist’s settings aren’t the ones in effect.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.revealPlist])
        }

        if !job.isLoaded && !refusedEarlier && def.schedule.hasTrigger && def.lookupLabel != nil && !job.isBlockedInBackground {
            let sessions = sessionTypes(def)
            let valid: Set<String> = ["Aqua", "Background", "LoginWindow", "StandardIO", "System"]
            let invalid = sessions.compactMap { v -> String? in
                if let s = v as? String { return valid.contains(s) ? nil : s }
                return describeValue(v)
            }
            let loadedCheckName = String(localized: "Loaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            if job.scope.isDaemon || sessions.contains(where: { $0 as? String == "Aqua" }) {
                find("loaded", .warning,
                     "It isn’t loaded",
                     String(localized: "It isn’t loaded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     job.scope.isDaemon
                        ? String(localized: "launchd doesn’t have this job loaded, so its schedule and other triggers do nothing. It was probably added or changed since you logged in, or something unloaded it. launchd loads it again at your next boot.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "launchd doesn’t have this job loaded, so its schedule and other triggers do nothing. It was probably added or changed since you logged in, or something unloaded it. launchd loads it again at your next login.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.load])
            } else if sessions.contains(where: { $0 as? String == "Background" }) {
                check("loaded", loadedCheckName, nil, String(localized: "Background-session agent", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            } else if sessions.isEmpty {
                check("loaded", loadedCheckName, nil, String(localized: "LimitLoadToSessionType is an empty list", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            } else if !invalid.isEmpty {
                let list = invalid.joined(separator: ", ")
                let detail: String
                if def.raw["LimitLoadToSessionType"] is [Any] {
                    detail = invalid.count == 1
                        ? String(localized: "Its LimitLoadToSessionType includes \(list), which isn’t a session type launchd knows (they’re case-sensitive: Aqua, Background, LoginWindow…).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "Its LimitLoadToSessionType includes \(list), which aren’t session types launchd knows (they’re case-sensitive: Aqua, Background, LoginWindow…).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                } else {
                    detail = String(localized: "Its LimitLoadToSessionType is \(list), which isn’t a session type launchd knows (they’re case-sensitive: Aqua, Background, LoginWindow…).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                }
                find("loaded", .error,
                     "launchd will never load it",
                     String(localized: "launchd will never load it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     detail,
                     [.editPlist])
            } else {
                let list = sessions.compactMap { $0 as? String }.joined(separator: ", ")
                check("loaded", loadedCheckName, nil, String(localized: "Loads only in \(list) sessions", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        }

        let quiet = [def.standardOutPath, def.standardErrorPath].allSatisfy { $0 == nil || $0 == "/dev/null" }
        if job.isRestartLooping, let runs = job.runs, let code = job.lastExit {
            check("loop",
                  String(localized: "Not stuck in a restart loop", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                  false,
                  String(localized: "\(runs.formatted()) runs", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            find("loop", .error,
                 quiet ? "Restart loop, output discarded" : "It’s stuck in a restart loop",
                 quiet
                    ? String(localized: "Restart loop, output discarded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "It’s stuck in a restart loop", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 quiet
                    ? String(localized: "launchd has started it \(runs.formatted()) times and it keeps failing (\(ExitCode.explain(code))) Its output goes to /dev/null, so nothing records why.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                    : String(localized: "launchd has started it \(runs.formatted()) times and it keeps failing (\(ExitCode.explain(code)))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                 [.disable, .editPlist])
            return
        }
        let exitCheckName = String(localized: "Last run succeeded", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        guard job.pid == nil, let code = job.lastExit else {
            if job.lastExit == 0 { check("exit", exitCheckName, true) }
            return
        }
        let reason = job.detail?.lastExitReason ?? ""
        let alreadyExplained = findings.contains { ["program", "workdir", "tildepath", "logdir", "quarantine"].contains($0.id) && $0.severity == .error }
        switch code {
        case 0:
            check("exit", exitCheckName, true)
        case _ where reason.contains("OS_REASON_EXEC") || reason.contains("OS_REASON_CODESIGNING"):
            check("exit", exitCheckName, false, reason)
            if !alreadyExplained {
                find("exit", .error,
                     "macOS stopped it before it ran",
                     String(localized: "macOS stopped it before it ran", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     reason.contains("CODESIGNING")
                        ? String(localized: "The program’s code signature is invalid, so macOS killed it before it ran.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                        : String(localized: "macOS refused to run the program (\(reason)), for example because it isn’t properly signed.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.revealPlist, .disable])
            }
        case _ where ExitCode.isPoliteStop(code):
            check("exit", exitCheckName, true, String(localized: "Stopped (\(ExitCode.short(code)))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case -9:
            check("exit", exitCheckName, false, String(localized: "Killed (SIGKILL)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            if reason.hasPrefix("JETSAM") && !reason.contains("IDLE_EXIT") {
                find("exit", .warning,
                     "macOS ended it to free memory",
                     String(localized: "macOS ended it to free memory", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "Its last run was killed by macOS’s memory manager (\(reason)).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [])
            } else if !reason.contains("IDLE_EXIT") {
                find("exit", .warning,
                     "It was killed (SIGKILL)",
                     String(localized: "It was killed (SIGKILL)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "Its last run was force quit, by a person, a tool, or launchd after a stop that took too long.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            }
        case 78 where job.detail?.jobState != "exited":
            check("exit", exitCheckName, false, String(localized: "launchd couldn’t start it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
            if !alreadyExplained {
                find("exit", .error,
                     "launchd can’t start it",
                     String(localized: "launchd can’t start it", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     String(localized: "launchd tried to start it and the start itself failed (it records exit 78, but the program never ran). Check its program, working directory and log paths.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     [.editPlist, .disable])
            }
        default:
            check("exit", exitCheckName, false, ExitCode.short(code))
            if !alreadyExplained {
                let sev: Severity = [126, 127].contains(code) ? .error : .warning
                find("exit", sev,
                     "Its last run failed: \(invariantExitShort(code))",
                     String(localized: "Its last run failed: \(ExitCode.short(code))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
                     ExitCode.explain(code),
                     [.editPlist, .disable])
            }
        }
    }

    // MARK: Helpers

    enum PathState { case exists, missing, unknown }

    /// Whether a path exists, distinguishing "missing" from "can't tell":
    /// folders we can't search (root-only) make the answer unknown, not missing.
    static func pathState(_ path: String) -> PathState {
        if FileManager.default.fileExists(atPath: path) { return .exists }
        var dir = (path as NSString).deletingLastPathComponent
        while dir.count > 1 {
            if FileManager.default.fileExists(atPath: dir) {
                return access(dir, R_OK | X_OK) == 0 ? .missing : .unknown
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return .missing
    }

    /// Root-run daemons only need an execute bit for someone; agents need it for us.
    static func isExecutable(_ path: String, runsAsRoot: Bool) -> Bool {
        if access(path, X_OK) == 0 { return true }
        guard runsAsRoot, let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue else { return false }
        return perms & 0o111 != 0
    }

    static func isShellCommand(_ argv: [String]) -> Bool { shellScriptIndex(argv) != nil }

    /// For `sh -c 'script' …` (also `bash -lc`, `env zsh -ec`), the index of the script
    /// string in argv. Only the options right after the shell count.
    static func shellScriptIndex(_ argv: [String]) -> Int? {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
        var i = 0
        if let first = argv.first, (first as NSString).lastPathComponent == "env" {
            i = 1
            while i < argv.count, argv[i].hasPrefix("-") || argv[i].contains("=") { i += 1 }
        }
        guard i < argv.count, shells.contains((argv[i] as NSString).lastPathComponent) else { return nil }
        i += 1
        var hasC = false
        while i < argv.count, argv[i].hasPrefix("-") || argv[i].hasPrefix("+"), argv[i].count > 1 {
            let option = argv[i]
            i += 1
            if option == "--" { break }
            if option.hasPrefix("--") { continue }
            if option.dropFirst().contains("c") && option.hasPrefix("-") { hasC = true }
            if option.dropFirst().contains("o") { i += 1 }  // -o pipefail takes a value
        }
        return hasC && i < argv.count ? i : nil
    }

    /// The interpreter named on a script's #! line, if the file starts with one.
    static func shebangInterpreter(_ path: String) -> String? { shebang(path)?.interpreter }

    /// A script's #! line: its interpreter, the words after it, and whether the
    /// interpreter itself ends in a carriage return (Windows line endings with no
    /// argument make the kernel look for "/bin/sh\r"). Not a folder, not a file we can't read.
    static func shebang(_ path: String) -> (interpreter: String, crlf: Bool, arguments: [String])? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
              let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 256)) ?? Data()
        guard head.starts(with: [0x23, 0x21]) else { return nil }  // "#!"
        let line = String(decoding: head.dropFirst(2).prefix { $0 != 0x0A }, as: UTF8.self)
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard var interpreter = words.first else { return nil }
        let crlf = interpreter.hasSuffix("\r")
        if crlf { interpreter.removeLast() }
        return (interpreter, crlf, Array(words.dropFirst()))
    }

    /// `#!/usr/bin/env X`: env looks X up in the job's PATH, not your shell's, and a
    /// miss makes every run exit 127. Flags (-S, -i…) make the line too complex to judge.
    static func checkEnvLookup(_ arguments: [String], script: String, def: JobDefinition,
                               find: (String, Severity, String, String, String, [Fix]) -> Void) {
        guard !arguments.contains(where: { $0.hasPrefix("-") }),
              let command = arguments.first(where: { !$0.contains("=") }), !command.contains("/") else { return }
        let path = def.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let found = path.split(separator: ":").contains { dir in
            dir.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: "\(dir)/\(command)")
        }
        guard !found else { return }
        let name = command.replacingOccurrences(of: "\r", with: "")
        let detail = command.hasSuffix("\r")
            ? String(localized: "\(abbreviate(script)) runs \(name) through env, which searches only the job’s PATH (\(path)), not your shell’s, and \(name) isn’t there, so every run exits 127. The #! line also ends in a carriage return (Windows line endings), which env treats as part of the name. Use the full path on the #! line, or set PATH in the job’s EnvironmentVariables.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            : String(localized: "\(abbreviate(script)) runs \(name) through env, which searches only the job’s PATH (\(path)), not your shell’s, and \(name) isn’t there, so every run exits 127. Use the full path on the #! line, or set PATH in the job’s EnvironmentVariables.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        find("envlookup", .warning,
             "Its script can’t find \(name)",
             String(localized: "Its script can’t find \(name)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale),
             detail,
             [.revealPlist])
    }

    static func hasQuarantine(_ path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    /// The flags field of com.apple.quarantine ("0081;…" → 0x81), or nil if absent.
    static func quarantineFlags(_ path: String) -> Int? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard getxattr(path, "com.apple.quarantine", &buf, size, 0, 0) == size else { return nil }
        let value = String(decoding: buf, as: UTF8.self)
        return Int(value.split(separator: ";").first ?? "", radix: 16) ?? 0
    }

    /// LimitLoadToSessionType as a list; missing means Aqua. Entries that aren't text
    /// stay in the list (as themselves) so they can be reported.
    static func sessionTypes(_ def: JobDefinition) -> [Any] {
        switch def.raw["LimitLoadToSessionType"] {
        case nil: return ["Aqua"]
        case let s as String: return [s]
        case let a as [Any]: return a
        case let v?: return [v]
        }
    }

    static func typeName(_ value: Any) -> String {
        switch value {
        case let n as NSNumber:
            CFGetTypeID(n) == CFBooleanGetTypeID()
                ? String(localized: "true/false value", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                : String(localized: "number", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case is [Any]: String(localized: "list", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case is [String: Any]: String(localized: "dictionary", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case is Data: String(localized: "data blob", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case is Date: String(localized: "date", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        default: String(localized: "non-text value", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }

    /// A plist value in words: “the text “yes””, “the number 1”, “a list”.
    static func describeValue(_ value: Any) -> String {
        switch value {
        case let s as String: String(localized: "the text “\(s)”", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): String(localized: "the number \(n.stringValue)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        default: String(localized: "a \(typeName(value))", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }

    static func missingProgramKey(_ program: String) -> String {
        let name = (program as NSString).lastPathComponent.lowercased()
        if name.hasPrefix("python") { return "Its Python interpreter is gone" }
        if name == "node" || name == "ruby" || name == "deno" || name == "bun" { return "Its \(name) runtime is gone" }
        return "Its program is missing"
    }

    static func missingProgramHeadline(_ program: String) -> String {
        let name = (program as NSString).lastPathComponent.lowercased()
        if name.hasPrefix("python") {
            return String(localized: "Its Python interpreter is gone", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        if name == "node" || name == "ruby" || name == "deno" || name == "bun" {
            return String(localized: "Its \(name) runtime is gone", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        return String(localized: "Its program is missing", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
    }

    /// Invariant English `ExitCode.short` for stable `Finding.key` matching across locales.
    private static func invariantExitShort(_ code: Int) -> String {
        let signals: [Int: String] = [
            1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 4: "SIGILL", 5: "SIGTRAP",
            6: "SIGABRT", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 13: "SIGPIPE",
            14: "SIGALRM", 15: "SIGTERM", 24: "SIGXCPU", 25: "SIGXFSZ", 30: "SIGUSR1", 31: "SIGUSR2",
        ]
        if code == 0 { return "OK" }
        if code < 0, let s = signals[-code] { return s }
        if code < 0 { return "Signal \(-code)" }
        switch code {
        case 78: return "Exit 78 · config error"
        case 126: return "Exit 126 · not executable"
        case 127: return "Exit 127 · not found"
        case 77: return "Exit 77 · no permission"
        default:
            if code > 128, code < 160, let s = signals[code - 128] { return "Exit \(code) · \(s)" }
            return "Exit \(code)"
        }
    }

    public static func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
