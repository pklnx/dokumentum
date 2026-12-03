import DokumentumCore
import Foundation
import Observation

/// What the refused-store screen shows and does (pklnx/dokumentum-legacy#54, item 1, PR B). The launch was refused (`LaunchRefusal`): the
/// archive was written by a newer build, matches no model this build knows, or cannot be read. All windows share one
/// model, so every window shows the same state.
///
/// - **`tooNew` and `incompatible`** have no button: waiting does not change the file.
/// - **`unreadable`** has "Try Again", which checks the file that refused again (`LaunchRefusal.file`: the archive's or
///   the second fallback's, so a refusal from the fallback cannot loop):
///   - the file reads (`compatible`): the phase becomes `readyToClose`. Nothing ends by itself; the user taps the
///     button that closes the app, and the next launch opens the store;
///   - still unreadable, **or `absent`**: the refusal stays and `didRetryUnchanged` is set. An `unreadable`
///     refusal does not mean the file is still there: after code 20 or `brokenLink` there may be no file at all.
///     `absent` means it is gone: `check` decides `absent` with `lstat` (ENOENT under a real folder, or a 0-byte
///     file; any other stat error is `unreadable`). Opening on that could make an empty store next to one that may
///     still be there;
///   - another refusal: the screen shows that reason;
///   - the check throws: the same refusal (fail closed).
@MainActor @Observable
final class StoreRefusedModel {
    enum Phase: Equatable {
        case refused
        /// The store reads now; the app has to be closed and opened again.
        case readyToClose
    }

    private(set) var reason: StoreRefused.Reason
    /// Whether the last "Try Again" found the store as it was: the screen then says so.
    private(set) var didRetryUnchanged = false
    private(set) var phase = Phase.refused

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let recheck: (URL) throws -> StoreCompatibility.Verdict
    @ObservationIgnored private let closeApp: @MainActor () -> Void

    /// - Parameters:
    ///   - refusal: why the launch was refused, and the file to check again.
    ///   - recheck: checks the file at the URL; `StoreCompatibility.check` in the app.
    ///   - closeApp: ends the app: `exit(0)` on the iPhone, terminate on the Mac.
    init(
        refusal: LaunchRefusal,
        recheck: @escaping (URL) throws -> StoreCompatibility.Verdict = { try StoreCompatibility.check(at: $0) },
        closeApp: @escaping @MainActor () -> Void
    ) {
        reason = refusal.reason
        file = refusal.file
        self.recheck = recheck
        self.closeApp = closeApp
    }

    /// Whether the screen offers "Try Again": only for `unreadable`, and only while it is refused.
    var canTryAgain: Bool { reason == .unreadable && phase == .refused }

    /// Checks the refused file again.
    func tryAgain() {
        guard canTryAgain else { return }
        let verdict: StoreCompatibility.Verdict
        do {
            verdict = try recheck(file)
        } catch {
            didRetryUnchanged = true
            return
        }
        switch verdict {
        case .compatible:
            phase = .readyToClose
        case .absent:
            didRetryUnchanged = true
        case .tooNew, .incompatible, .unreadable:
            guard let refusal = verdict.refusal else { return }
            didRetryUnchanged = refusal.reason == reason
            reason = refusal.reason
        }
    }

    /// Ends the app.
    func close() { closeApp() }
}
