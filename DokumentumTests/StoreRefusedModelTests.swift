import DokumentumCore
import Foundation
import Testing

@testable import Dokumentum

/// The refused-store screen's model (pklnx/dokumentum-legacy#54, PR B; plan §2): "Try Again" checks the refused file, an absent file keeps the
/// refusal, nothing ends the app but the user's button. A scripted `recheck` and a spy `closeApp`.
@MainActor
struct StoreRefusedModelTests {
    private static let primary = URL(filePath: "/tmp/StoreRefusedModelTests/Archive.store")
    private static let fallback = URL(filePath: "/tmp/StoreRefusedModelTests/Archive-local.store")

    private final class Spy {
        var rechecked: [URL] = []
        var closes = 0
        var answers: [Result<StoreCompatibility.Verdict, any Error>]

        init(_ answers: [Result<StoreCompatibility.Verdict, any Error>] = []) { self.answers = answers }

        func recheck(_ url: URL) throws -> StoreCompatibility.Verdict {
            rechecked.append(url)
            return try answers.removeFirst().get()
        }
    }

    private func makeModel(
        _ reason: StoreRefused.Reason, file: URL = StoreRefusedModelTests.primary, _ spy: Spy
    ) -> StoreRefusedModel {
        StoreRefusedModel(
            refusal: LaunchRefusal(reason: reason, file: file), recheck: { try spy.recheck($0) },
            closeApp: { spy.closes += 1 })
    }

    /// (a) The file is still unreadable: the refusal stays, the screen says so, nothing ends. Counter-proof: leave
    /// `didRetryUnchanged` out of the unreadable case → it stays false.
    @Test func aStillUnreadableFileKeepsTheRefusal() {
        let spy = Spy([.success(.unreadable(code: "x")), .success(.unreadable(code: "x"))])
        let model = makeModel(.unreadable, spy)
        #expect(model.canTryAgain)
        #expect(!model.didRetryUnchanged)
        model.tryAgain()
        #expect(model.phase == .refused && model.reason == .unreadable)
        #expect(model.didRetryUnchanged)
        model.tryAgain()
        #expect(model.phase == .refused && model.canTryAgain)
        #expect(spy.closes == 0)
    }

    /// (b) A readable file, current or older, leads to "ready" and nothing ends by itself; only `close()` calls
    /// `closeApp`. Counter-proof: call `closeApp` in `tryAgain` → `closes` is 1 before `close()`.
    @Test(arguments: [true, false])
    func aReadableFileLeadsToReadyAndTheUserEndsTheApp(isCurrent: Bool) {
        let spy = Spy([.success(.compatible(isCurrent: isCurrent))])
        let model = makeModel(.unreadable, spy)
        model.tryAgain()
        #expect(model.phase == .readyToClose)
        #expect(spy.closes == 0, "the app ended by itself")
        #expect(!model.canTryAgain)
        model.close()
        #expect(spy.closes == 1)
    }

    /// (b2) An absent file (gone: ENOENT under a real folder, or empty; any other stat error is `unreadable`, pklnx/dokumentum-legacy#352)
    /// keeps the refusal: an empty store beside one that may still be there is worse than the screen.
    /// Counter-proof: treat `.absent` as ready → the phase is `readyToClose`.
    @Test func anAbsentFileKeepsTheRefusal() {
        let spy = Spy([.success(.absent)])
        let model = makeModel(.unreadable, spy)
        model.tryAgain()
        #expect(model.phase == .refused)
        #expect(model.reason == .unreadable)
        #expect(model.didRetryUnchanged)
        #expect(model.canTryAgain)
        #expect(spy.closes == 0)
    }

    /// (c) Another refusal switches the screen to that reason, which has no button. Counter-proof: keep the old reason
    /// → the reason stays `unreadable`.
    @Test(arguments: [StoreRefused.Reason.tooNew, .incompatible])
    func anotherRefusalSwitchesTheReason(reason: StoreRefused.Reason) {
        let verdict: StoreCompatibility.Verdict = reason == .tooNew ? .tooNew : .incompatible
        let spy = Spy([.success(verdict)])
        let model = makeModel(.unreadable, spy)
        model.tryAgain()
        #expect(model.reason == reason)
        #expect(!model.didRetryUnchanged)
        #expect(!model.canTryAgain)
        #expect(model.phase == .refused)
    }

    /// (d) A check that throws is the same refusal. Counter-proof: treat a throw as changed → the phase leaves
    /// `refused`, or `didRetryUnchanged` stays false.
    @Test func aFailingCheckIsTheSameRefusal() {
        let spy = Spy([.failure(CocoaError(.fileReadUnknown))])
        let model = makeModel(.unreadable, spy)
        model.tryAgain()
        #expect(model.phase == .refused && model.reason == .unreadable)
        #expect(model.didRetryUnchanged)
        #expect(spy.closes == 0)
    }

    /// (e) `tooNew` and `incompatible` have no button, and `tryAgain()` never checks. Counter-proof: drop the
    /// `unreadable` condition from `canTryAgain` → both fail.
    @Test(arguments: [StoreRefused.Reason.tooNew, .incompatible])
    func onlyAnUnreadableArchiveCanBeTriedAgain(reason: StoreRefused.Reason) {
        let spy = Spy([.success(.compatible(isCurrent: true))])
        let model = makeModel(reason, spy)
        #expect(!model.canTryAgain)
        model.tryAgain()
        #expect(spy.rechecked.isEmpty)
        #expect(model.phase == .refused && model.reason == reason)
    }

    /// (f) The check gets the file the launch refused: the archive's, or the fallback's. Counter-proof: always the
    /// archive's file → the second case fails.
    @Test func theCheckGetsTheRefusedFile() {
        for file in [Self.primary, Self.fallback] {
            let spy = Spy([.success(.unreadable(code: "x"))])
            let model = makeModel(.unreadable, file: file, spy)
            model.tryAgain()
            #expect(spy.rechecked == [file])
        }
    }
}
