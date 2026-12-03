import DokumentumKit
import Foundation
import Testing

/// The conditions of the table (#32, part 2, pklnx/dokumentum-legacy#336), one test per reason: a loser L against a keeper K. The pair
/// (`DedupeFixture.pair`) meets every condition, so L goes; each test breaks exactly one and sees the pair stay,
/// counted under that reason, and its opposite go. Each has a counter-proof: remove the condition and it fails.
struct DedupeConditionTests {
    typealias Row = DedupeRow
    static let group = DedupeFixture.group

    static func outcome(
        keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in }
    ) -> DedupeOutcome<Int> {
        DedupePlanner.plan(DedupeFixture.pair(keeper: keeper, loser: loser))
    }

    static func expectDeleted(
        keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in }, _ name: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let result = outcome(keeper: keeper, loser: loser)
        #expect(
            result.plan == DedupePlan([.delete(loser: 2, keeper: 1)]), Comment(rawValue: name),
            sourceLocation: sourceLocation)
        #expect(result.counts.isZero, Comment(rawValue: name), sourceLocation: sourceLocation)
    }

    static func expectDeferred(
        _ reason: DedupeDeferral, keeper: (inout Row) -> Void = { _ in }, loser: (inout Row) -> Void = { _ in },
        _ name: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let result = outcome(keeper: keeper, loser: loser)
        #expect(result.plan.isEmpty, Comment(rawValue: name), sourceLocation: sourceLocation)
        #expect(result.deferrals == [reason: [group]], Comment(rawValue: name), sourceLocation: sourceLocation)
    }

    /// The pair itself: the baseline every test below changes by one condition.
    @Test func aCompleteEqualCopyThatAnotherPrecedesIsDeleted() {
        Self.expectDeleted()
        #expect(Self.outcome().deferrals.isEmpty)
    }

    // MARK: contentHash

    /// `contentHash` equal and non-empty on both, else `inconsistentGroups`.
    @Test func aHashThatIsEmptyOrDifferentDefers() {
        Self.expectDeferred(.inconsistent, loser: { $0.contentHash = "" }, "L empty")
        Self.expectDeferred(.inconsistent, keeper: { $0.contentHash = "" }, "K empty")
        Self.expectDeferred(
            .inconsistent, keeper: { $0.contentHash = "" }, loser: { $0.contentHash = "" }, "both empty")
        Self.expectDeferred(.inconsistent, loser: { $0.contentHash = "other" }, "different")
        #expect(Self.outcome(loser: { $0.contentHash = "other" }).counts == DedupeCounts(inconsistentGroups: 1))
    }

    /// `originalFileName` and `sourceRaw` must be equal (the maintainer's decision of 2026-11-22 on #38, question 2):
    /// the importer sets both once and `ArchiveImporter` copies them, so a pair that differs came from two imports, and
    /// deleting L would lose its name or its source. A difference defers as `inconsistent`, next to the hash, whichever
    /// row holds which value. Counter-proof: drop the two comparisons, and both pairs are deleted.
    @Test func aFileNameOrSourceThatDiffersDefersAsInconsistent() {
        Self.expectDeferred(.inconsistent, loser: { $0.originalFileName = "Scan 12.pdf" }, "L: another file name")
        Self.expectDeferred(.inconsistent, keeper: { $0.originalFileName = "Scan 12.pdf" }, "K: another file name")
        Self.expectDeferred(.inconsistent, loser: { $0.originalFileName = "" }, "L: no file name")
        Self.expectDeferred(.inconsistent, loser: { $0.sourceRaw = "scan" }, "L: another source")
        Self.expectDeferred(.inconsistent, keeper: { $0.sourceRaw = "a-value-from-a-newer-build" }, "K: another source")
        #expect(
            Self.outcome(loser: { $0.originalFileName = "Scan 12.pdf" }).counts == DedupeCounts(inconsistentGroups: 1))
        #expect(Self.outcome(loser: { $0.sourceRaw = "scan" }).counts == DedupeCounts(inconsistentGroups: 1))
        // Equal on both rows, whatever the value: the pair goes.
        Self.expectDeleted(
            keeper: {
                $0.originalFileName = "Scan 12.pdf"
                $0.sourceRaw = "scan"
            },
            loser: {
                $0.originalFileName = "Scan 12.pdf"
                $0.sourceRaw = "scan"
            }, "equal")
    }

    // MARK: Complete, kinds, processing result

    /// A row that is not complete: no file, a file of size 0, a text source with no text row.
    @Test func anIncompleteRowDefers() {
        Self.expectDeferred(.incomplete, loser: { $0.linkedBlobs = [.thumbnail, .text] }, "L without a file")
        Self.expectDeferred(.incomplete, keeper: { $0.linkedBlobs = [.thumbnail, .text] }, "K without a file")
        Self.expectDeferred(
            .incomplete, keeper: { $0.fileSize = 0 }, loser: { $0.fileSize = 0 }, "a file of size zero on both")
        Self.expectDeferred(.incomplete, loser: { $0.linkedBlobs = [.file, .thumbnail] }, "L: a text source, no text")
        Self.expectDeferred(
            .incomplete, keeper: { $0.linkedBlobs = [.file, .thumbnail] }, "K: a text source, no text")
        // The keeper alone is not complete: a file of size zero (the loser holds no text source, so nothing else ties
        // the two sizes), or a text source with no text row (the loser links no more than the keeper does).
        let bare: (inout Row) -> Void = {
            $0.processingStateRaw = "pending"
            $0.textSourceRaw = ""
        }
        Self.expectDeferred(
            .incomplete,
            keeper: {
                bare(&$0)
                $0.fileSize = 0
            }, loser: bare, "K: a file of size zero, L not")
        Self.expectDeferred(
            .incomplete,
            keeper: {
                $0.textSourceRaw = "pdfText"
                $0.linkedBlobs = [.file, .thumbnail]
            },
            loser: {
                bare(&$0)
                $0.linkedBlobs = [.file, .thumbnail]
            }, "K: a text source, no text row; L complete")
        // No text source says nothing of a text row.
        Self.expectDeleted(
            keeper: {
                $0.textSourceRaw = ""
                $0.processingStateRaw = "pending"
                $0.linkedBlobs = [.file, .thumbnail]
            },
            loser: {
                $0.textSourceRaw = ""
                $0.processingStateRaw = "pending"
                $0.linkedBlobs = [.file, .thumbnail]
            },
            "no text source, no text row")
    }

    /// L links a blob kind that K does not.
    @Test func aLoserThatLinksAKindTheKeeperLacksDefers() {
        Self.expectDeferred(.incomplete, keeper: { $0.linkedBlobs = [.file, .text] }, "K has no thumbnail")
        // The other way round: K links more than L, and L goes.
        Self.expectDeleted(loser: { $0.linkedBlobs = [.file, .text] }, "L has no thumbnail")
    }

    /// B10. L's processing result must be on K.
    @Test func aProcessingResultThatTheKeeperLacksDefers() {
        let processed: (inout Row) -> Void = {
            $0.processingStateRaw = "done"
            $0.textSourceRaw = "vision"
            $0.pageCount = 3
            $0.fileSize = 5_000
        }
        let sameResult = processed
        Self.expectDeleted(keeper: sameResult, loser: processed, "K done with the same result")
        for state in ["pending", "failed", "classify", "processing"] {
            Self.expectDeferred(
                .incomplete,
                keeper: {
                    $0.processingStateRaw = state
                    $0.textSourceRaw = ""
                    $0.pageCount = 3
                    $0.fileSize = 5_000
                    $0.linkedBlobs = [.file, .thumbnail, .text]
                }, loser: processed, "K \(state) against L done with OCR text")
        }
        // The same numbers are not enough: K must be `done`, not a state that is still to write its result.
        for state in ["pending", "failed", "classify", "processing"] {
            Self.expectDeferred(
                .incomplete,
                keeper: {
                    processed(&$0)
                    $0.processingStateRaw = state
                }, loser: processed, "K \(state) with the same numbers")
        }
        Self.expectDeferred(
            .incomplete,
            keeper: {
                processed(&$0)
                $0.pageCount = 4
            }, loser: processed, "another pageCount")
        Self.expectDeferred(
            .incomplete,
            keeper: {
                processed(&$0)
                $0.fileSize = 5_001
            }, loser: processed, "another fileSize")
        Self.expectDeferred(
            .incomplete,
            keeper: {
                processed(&$0)
                $0.textSourceRaw = "pdfText"
            }, loser: processed,
            "another text source")
        // L without a text source has no result to lose, whatever K is.
        Self.expectDeleted(
            keeper: {
                $0.processingStateRaw = "failed"
                $0.textSourceRaw = ""
                $0.pageCount = 0
            },
            loser: {
                $0.processingStateRaw = "done"
                $0.textSourceRaw = ""
                $0.linkedBlobs = [.file, .thumbnail, .text]
            },
            "L without a text source")
    }

    // MARK: Tags

    @Test func aTagTheKeeperLacksDefers() {
        let (a, b) = (uuid(71), uuid(72))
        Self.expectDeferred(.lossy, keeper: { $0.tags = [a] }, loser: { $0.tags = [a, b] }, "a tag K lacks")
        Self.expectDeferred(.lossy, loser: { $0.tags = [b] }, "K has none")
        Self.expectDeleted(keeper: { $0.tags = [a, b] }, loser: { $0.tags = [a] }, "a subset")
        Self.expectDeleted(keeper: { $0.tags = [a, b] }, loser: { $0.tags = [a, b] }, "equal tags")
    }

    // MARK: User fields

    /// Each field of the editor's write set in conflict: L holds a value that is not the default and K holds another.
    @Test func eachUserFieldInConflictDefers() {
        let later = DedupeFixture.epoch.addingTimeInterval(86_400)
        let conflicts: [(String, (inout Row) -> Void, (inout Row) -> Void)] = [
            ("title", { $0.title = "A" }, { $0.title = "B" }),
            // A title has no default: an empty one on L is still a difference.
            ("an empty title", { $0.title = "A" }, { $0.title = "" }),
            ("documentDate", { _ in }, { $0.documentDate = later }),
            ("isInbox", { $0.isInbox = true }, { $0.isInbox = false }),
            ("correspondent", { $0.correspondent = uuid(81) }, { $0.correspondent = uuid(82) }),
            ("documentType", { $0.documentType = uuid(81) }, { $0.documentType = uuid(82) }),
            ("notes", { $0.notes = "x" }, { $0.notes = "y" }),
            ("isFavorite", { $0.isFavorite = false }, { $0.isFavorite = true }),
            ("deadlineDay", { $0.deadlineDay = "2026-12-01" }, { $0.deadlineDay = "2026-12-02" }),
            ("deadlineLabel", { $0.deadlineLabel = "Pay" }, { $0.deadlineLabel = "Send" }),
            ("deadlineSetAt", { $0.deadlineSetAt = later }, { $0.deadlineSetAt = DedupeFixture.epoch }),
            ("deadlineDoneAt", { $0.deadlineDoneAt = later }, { $0.deadlineDoneAt = DedupeFixture.epoch }),
            (
                "deadlineDismissedDay", { $0.deadlineDismissedDay = "2026-01-01" },
                { $0.deadlineDismissedDay = "2026-02-01" }
            ),
            ("archiveSerialNumber", { $0.archiveSerialNumber = 3 }, { $0.archiveSerialNumber = 4 }),
        ]
        // K and L both hold a value, and they differ. (For the fields that must be equal, K's is the first.)
        for (name, keeper, loser) in conflicts {
            Self.expectDeferred(
                .conflict, keeper: { keeper(&$0) }, loser: { loser(&$0) }, "\(name) in conflict")
        }
    }

    /// L at the model default loses nothing, whatever K holds; and equal values are no conflict.
    @Test func aLoserAtTheDefaultIsDeletedWhateverTheKeeperHolds() {
        let later = DedupeFixture.epoch.addingTimeInterval(86_400)
        // K holds a value, L is at its default. (`title` and `documentDate` have no default: equal is required.)
        Self.expectDeleted(
            keeper: {
                $0.isInbox = false
                $0.correspondent = uuid(81)
                $0.documentType = uuid(82)
                $0.notes = "x"
                $0.isFavorite = true
                $0.deadlineDay = "2026-12-01"
                $0.deadlineLabel = "Pay"
                $0.deadlineSetAt = later
                $0.deadlineDoneAt = later
                $0.deadlineDismissedDay = "2026-01-01"
                $0.archiveSerialNumber = 7
            }, "L at the default everywhere")
        // Equal values, none at the default.
        let filled: (inout Row) -> Void = {
            $0.isInbox = false
            $0.correspondent = uuid(81)
            $0.documentType = uuid(82)
            $0.notes = "x"
            $0.isFavorite = true
            $0.deadlineDay = "2026-12-01"
            $0.deadlineLabel = "Pay"
            $0.deadlineSetAt = later
            $0.deadlineDoneAt = later
            $0.deadlineDismissedDay = "2026-01-01"
            $0.archiveSerialNumber = 7
        }
        Self.expectDeleted(keeper: filled, loser: filled, "equal values")
        // L inbox (the default) against K filed.
        Self.expectDeleted(keeper: { $0.isInbox = false }, loser: { $0.isInbox = true }, "L is inbox")
    }

    // MARK: Trash

    @Test func aMixedTrashStateDefers() {
        let day = DedupeFixture.epoch
        Self.expectDeferred(.trash, keeper: { $0.deletedAt = day }, "K trashed, L live")
        Self.expectDeferred(.trash, loser: { $0.deletedAt = day }, "L trashed, K live")
    }

    @Test func aKeeperTrashedEarlierThanTheLoserDefers() {
        let day = DedupeFixture.epoch
        let later = day.addingTimeInterval(3_600)
        Self.expectDeferred(.trash, keeper: { $0.deletedAt = day }, loser: { $0.deletedAt = later }, "K earlier")
        Self.expectDeleted(keeper: { $0.deletedAt = later }, loser: { $0.deletedAt = day }, "K later")
        Self.expectDeleted(keeper: { $0.deletedAt = day }, loser: { $0.deletedAt = day }, "K equal")
    }

    // MARK: Processing

    @Test func aLoserBeingProcessedDefers() {
        Self.expectDeferred(
            .processing,
            keeper: {
                $0.processingStateRaw = "pending"
                $0.textSourceRaw = ""
                $0.linkedBlobs = [.file, .thumbnail, .text]
            },
            loser: {
                $0.processingStateRaw = "processing"
                $0.textSourceRaw = ""
                $0.linkedBlobs = [.file, .thumbnail, .text]
            },
            "processing")
        // A state a newer build wrote may be in flight too.
        Self.expectDeferred(
            .processing,
            keeper: {
                $0.processingStateRaw = "pending"
                $0.textSourceRaw = ""
            },
            loser: {
                $0.processingStateRaw = "someNewState"
                $0.textSourceRaw = ""
            }, "unknown state")
        // The keeper being processed does not stop a loser that holds no result.
        Self.expectDeleted(
            keeper: {
                $0.processingStateRaw = "processing"
                $0.textSourceRaw = ""
            },
            loser: {
                $0.processingStateRaw = "pending"
                $0.textSourceRaw = ""
            }, "K processing")
    }

    // MARK: Dangling references

    @Test func aDanglingReferenceDefers() {
        Self.expectDeferred(.lossy, loser: { $0.hasDanglingReference = true }, "L has one")
        // K's own dangling reference is pass 1's to fix; it holds nothing L loses.
        Self.expectDeleted(keeper: { $0.hasDanglingReference = true }, "K has one")
    }

    // MARK: Reasons are counted once per group

    @Test func aGroupIsCountedOncePerReason() {
        let rows = [
            DedupeFixture.row(1, token: 1), DedupeFixture.row(2, token: 2) { $0.title = "A" },
            DedupeFixture.row(3, token: 3) { $0.title = "B" }, DedupeFixture.row(4, token: 4) { $0.contentHash = "" },
        ]
        let outcome = DedupePlanner.plan(rows)
        #expect(outcome.plan.isEmpty)
        #expect(outcome.counts == DedupeCounts(deferredConflict: 1, inconsistentGroups: 1))
    }
}
