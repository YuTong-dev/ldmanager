import Foundation

/// Explains launchd's "last exit code": program exit statuses, sysexits(3)
/// conventions and the signals that killed a job (negative values).
public enum ExitCode {
    static func signal(_ code: Int) -> (String, String)? {
        switch code {
        case 1: ("SIGHUP", String(localized: "hang-up", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 2: ("SIGINT", String(localized: "interrupted", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 3: ("SIGQUIT", String(localized: "quit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 4: ("SIGILL", String(localized: "illegal instruction (crash)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 5: ("SIGTRAP", String(localized: "trace trap (crash)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 6: ("SIGABRT", String(localized: "aborted (crash)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 9: ("SIGKILL", String(localized: "killed", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 10: ("SIGBUS", String(localized: "bus error (crash)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 11: ("SIGSEGV", String(localized: "segmentation fault (crash)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 13: ("SIGPIPE", String(localized: "broken pipe", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 14: ("SIGALRM", String(localized: "alarm", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 15: ("SIGTERM", String(localized: "asked to terminate", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 24: ("SIGXCPU", String(localized: "CPU limit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 25: ("SIGXFSZ", String(localized: "file size limit", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 30: ("SIGUSR1", String(localized: "user signal 1", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 31: ("SIGUSR2", String(localized: "user signal 2", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        default: nil
        }
    }

    static func sysexit(_ code: Int) -> (String, String)? {
        switch code {
        case 64: ("EX_USAGE", String(localized: "the program was called with the wrong arguments", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 65: ("EX_DATAERR", String(localized: "the input data was incorrect", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 66: ("EX_NOINPUT", String(localized: "an input file didn’t exist or wasn’t readable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 67: ("EX_NOUSER", String(localized: "the user doesn’t exist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 68: ("EX_NOHOST", String(localized: "the host doesn’t exist", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 69: ("EX_UNAVAILABLE", String(localized: "a service is unavailable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 70: ("EX_SOFTWARE", String(localized: "internal software error", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 71: ("EX_OSERR", String(localized: "an operating system error", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 72: ("EX_OSFILE", String(localized: "a system file is missing", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 73: ("EX_CANTCREAT", String(localized: "an output file couldn’t be created", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 74: ("EX_IOERR", String(localized: "an input/output error", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 75: ("EX_TEMPFAIL", String(localized: "a temporary failure; retrying may work", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 76: ("EX_PROTOCOL", String(localized: "a remote protocol error", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 77: ("EX_NOPERM", String(localized: "permission denied", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        case 78: ("EX_CONFIG", String(localized: "configuration error — for launchd jobs usually a missing or non-executable program", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale))
        default: nil
        }
    }

    /// SIGTERM, SIGINT and SIGHUP end a job politely (Stop, unload, logout,
    /// Ctrl-C); they aren't failures. SIGKILL and crash signals are.
    public static func isPoliteStop(_ code: Int) -> Bool { [-15, -2, -1].contains(code) }

    /// A last exit worth reporting as a failure.
    public static func isFailure(_ code: Int) -> Bool { code != 0 && !isPoliteStop(code) }

    /// "Exit 78 · config error", "SIGTERM"
    public static func short(_ code: Int) -> String {
        if code == 0 { return String(localized: "OK", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale) }
        if code < 0, let s = signal(-code) { return s.0 }
        if code < 0 {
            let n = -code
            return String(localized: "Signal \(n)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        switch code {
        case 78: return String(localized: "Exit 78 · config error", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 126: return String(localized: "Exit 126 · not executable", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 127: return String(localized: "Exit 127 · not found", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 77: return String(localized: "Exit 77 · no permission", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        default:
            if code > 128, code < 160, let s = signal(code - 128) {
                return String(localized: "Exit \(code) · \(s.0)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return String(localized: "Exit \(code)", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }

    /// A sentence explaining the code.
    public static func explain(_ code: Int) -> String {
        if code == 0 { return String(localized: "Exited successfully.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale) }
        if code < 0 {
            let n = -code
            if let s = signal(n) {
                return String(localized: "Killed by \(s.0) (signal \(n)): \(s.1).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return String(localized: "Killed by signal \(n).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        if let s = sysexit(code) {
            return String(localized: "Exit \(code) (\(s.0)): \(s.1).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
        switch code {
        case 1: return String(localized: "Exit 1: a general failure reported by the program. Its log usually says why.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 2: return String(localized: "Exit 2: usually wrong command-line usage.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 13: return String(localized: "Exit 13: often permission denied when a program passes errno through as its exit status; programs can use it for other meanings.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 126: return String(localized: "Exit 126: the program exists but couldn’t be executed (permissions or not a binary).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 127: return String(localized: "Exit 127: the shell couldn’t find the command.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        case 255: return String(localized: "Exit 255: often used by SSH for its own errors; an exit -1 can also be reported as 255. Programs may use it for other meanings.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        default:
            if code > 128, code < 160 {
                let n = code - 128
                if let s = signal(n) {
                    return String(localized: "Exit \(code): a shell reported its child was killed by \(s.0): \(s.1).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
                }
                return String(localized: "Exit \(code): a shell reported its child was killed by signal \(n).", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
            }
            return String(localized: "Exit \(code): a failure code defined by the program.", bundle: CoreLocalization.bundle, locale: CoreLocalization.locale)
        }
    }
}
