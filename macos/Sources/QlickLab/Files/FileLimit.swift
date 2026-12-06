// Qlick Lab — GPL-3.0-only.
import Darwin
import Foundation

/// A Mac app may keep only 256 files open at once unless it asks for more. An import reads and copies many
/// photographs while previews, proxies and sidecars are written: past that limit every read and write fails at
/// once ("Too many open files"), folders look empty and edits can't be saved. The lab asks for the most the Mac
/// allows a process, and its engine (started by the lab) inherits it.
enum FileLimit {
    /// What the lab asks for: macOS refuses more than `OPEN_MAX` for one process.
    static let wanted: rlim_t = rlim_t(OPEN_MAX)

    static func raise() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < wanted else { return }
        limit.rlim_cur = min(wanted, limit.rlim_max)
        _ = setrlimit(RLIMIT_NOFILE, &limit)
    }

    /// The limit in force now.
    static var current: rlim_t {
        var limit = rlimit()
        return getrlimit(RLIMIT_NOFILE, &limit) == 0 ? limit.rlim_cur : 0
    }

    /// An error that says nothing about the file or its folder: the Mac or a share was busy, and the same write
    /// can work a moment later.
    static func isTransient(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain, transientCodes.contains(Int32(current.code)) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private static let transientCodes: Set<Int32> = [EMFILE, ENFILE, EAGAIN, EINTR, EBUSY, ETIMEDOUT, ENOTCONN, ENETDOWN,
                                                     ENETUNREACH, ENETRESET, ECONNRESET, ECONNABORTED, EHOSTDOWN, EHOSTUNREACH]
}
