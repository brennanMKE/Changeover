import CoreGraphics
import Foundation

/// When Changeover may refuse to let go of a disc, and when it must stop.
///
/// #0152 — headless loading. A disc inserted while the Mac's screen is locked
/// is dissented at mount approval by `loginwindow` and ejected within half a
/// second, so it never mounts and the app never sees it. Proven on joe
/// 2026-09-25: a plain process registering `DADiskEjectApprovalCallback` and
/// returning a dissenter **refuses that eject**, the disc stays in the drive,
/// and `HandBrakeCLI --input /dev/rdiskN` reads it perfectly without any
/// mount — title list, chapters, audio, and the label from libdvdnav.
///
/// So the app can work a disc nobody was there to insert. The price is that
/// it is now holding a physical object, and the failure mode is a drive that
/// will not open. This type exists to make the release rules explicit and
/// testable, because "when do we let go" is the whole safety question and it
/// must not live scattered across callbacks.
///
/// **Refusing is the exception.** The hold applies to one disk, only while
/// there is a reason, and every path out of that reason releases it.
nonisolated enum DiscHoldPolicy {

    /// Why a disc is being held, if it is.
    nonisolated enum Reason: Equatable, Sendable {
        /// Seen while the screen was locked and not yet identified or ripped.
        /// This is the case the feature exists for.
        case awaitingWork
        /// A scan or a rip is reading it right now.
        case inUse
    }

    /// How long after insertion an unmounted disc is held.
    ///
    /// `loginwindow` ejects a disc it refused to mount **once**, within
    /// milliseconds of the mount-approval dissent (see
    /// `docs/eject-and-the-locked-screen.md`: dissent at .485, `DADiskEject`
    /// at .488). It never comes back for a second try. So the only eject
    /// worth refusing is that first one; every eject after it is a person
    /// at the drive, `diskutil`, or this app itself.
    ///
    /// This used to be twenty minutes, and it refused Brennan's own ejects on
    /// joe while the app sat idle on the Choosing screen (2026-12-13). A
    /// minute covers the loginwindow eject with a wide margin and nothing
    /// else.
    static let insertionGrace: Duration = .seconds(60)

    /// Whether to keep refusing ejects of this disk.
    ///
    /// - Parameters:
    ///   - reason: why it is held, or `nil` if it never was.
    ///   - heldFor: how long, for the idle limit.
    ///   - userAskedToEject: a person pressed Eject. This outranks everything:
    ///     the one thing worse than a disc that will not come out is an app
    ///     that argues about it.
    ///   - appIsQuitting: teardown. Never hold through a quit — the hold dies
    ///     with the process anyway, and holding during teardown only risks a
    ///     disk stuck mid-transaction.
    ///   - screenIsLocked: read at the moment of the eject. `loginwindow`
    ///     ejects a disc by itself only while the screen is locked; with it
    ///     unlocked, every eject is a person at the machine and always wins.
    ///     An unmounted disc is not proof of a locked insertion: pressing
    ///     Eject unmounts first and ejects second, and in that gap the app
    ///     saw an unmounted disc, held it, and refused the very eject that
    ///     unmounted it (joe, 2026-12-14 00:39:50, 0.1.4).
    static func shouldHold(
        reason: Reason?,
        heldFor: Duration,
        userAskedToEject: Bool,
        appIsQuitting: Bool,
        screenIsLocked: Bool
    ) -> Bool {
        guard let reason else { return false }
        guard !userAskedToEject, !appIsQuitting, screenIsLocked else { return false }
        switch reason {
        case .inUse:
            // A disc being read is held for as long as the read takes. An
            // eject mid-scan is how a half-written file happens.
            return true
        case .awaitingWork:
            return heldFor < insertionGrace
        }
    }

    /// The message a refused eject carries, which surfaces in `diskutil`'s
    /// output and the system log. It names the app and says the hold is
    /// temporary, so somebody looking at a drive that will not open knows
    /// what has it and that it will let go.
    static func dissentMessage(reason: Reason) -> String {
        switch reason {
        case .inUse:        return "Changeover is reading this disc"
        case .awaitingWork: return "Changeover is holding this disc for a moment after insertion"
        }
    }

    /// Whether the console session's screen is locked right now.
    ///
    /// Safe off the main thread; the eject callback runs on DiskArbitration's
    /// queue. Anything unreadable counts as unlocked, so the failure mode is
    /// "the user's eject wins", never "the drive will not open".
    static func screenIsLockedNow() -> Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (info["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
}
