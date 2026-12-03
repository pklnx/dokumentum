import DokumentumKit
import Foundation
import Testing

/// Pass 4's wait on a store that syncs (pklnx/dokumentum-legacy#408): a blob is linked only once it could have been linked for the settle
/// length and an import started after that; a blob with no free document holds no sighting; a copy that arrives, or a
/// new pick of the same `instanceID`, starts the wait again; `.noGate` and `.never` link at once.
struct RelinkSettleTests {
    static let start = Date(timeIntervalSinceReferenceDate: 830_000_000)
    static let day: TimeInterval = 86_400
    static let settle = 7 * day

    /// Y (`instanceID` 1, `id` 1050) without a file, and an unlinked file (10) of its `id`.
    static let early = RepairSnapshot(
        documents: [document(1, id: 1050)], blobs: [blob(.file, 10, documentID: 50)])

    /// The fingerprint as Core would build it, with a stand-in hash: the text itself, its line breaks escaped (the
    /// settle joins two fingerprints of one `id` with a line break).
    static func fingerprint(_ candidate: RelinkCandidate, rows: [String]) -> String {
        RelinkSettle.canonicalText(of: candidate, rows: rows).replacingOccurrences(of: "\n", with: "|")
    }

    /// One run: the candidates of `snapshot` with fingerprints over `rows` (by `id`; every document's `instanceID` by
    /// default, as if each row were the only one of its `instanceID`), the decision, and the planned pass 4.
    static func run(
        _ snapshot: RepairSnapshot, sightings: [UUID: DedupeSighting] = [:], mode: TrashPurgeMode = .importGate,
        now: Date, lastImportStart: Date? = nil, rows: [UUID: [String]]? = nil
    ) -> (settle: RelinkSettlePlan, plan: RepairPlan) {
        let rowsByID =
            rows ?? Dictionary(grouping: snapshot.documents, by: \.id).mapValues { $0.map(\.instanceID.uuidString) }
        let candidates = RelinkSettle.candidates(in: snapshot).map {
            DedupeSettleGroup(id: $0.blob, fingerprint: Self.fingerprint($0, rows: rowsByID[$0.documentID] ?? []))
        }
        let settle = RelinkSettle.plan(
            candidates: candidates, sightings: sightings, mode: mode, now: now, lastImportStart: lastImportStart,
            settle: Self.settle)
        return (settle, RepairPlanner.relinkBlobs(in: snapshot, relinkable: settle.relinkable))
    }

    /// The first sighting holds, also with an import that starts at once; an import that started the settle length after
    /// it releases, one a second earlier holds.
    @Test func aFirstSightingHoldsAndAnImportTheSettleLengthLaterReleases() throws {
        let first = Self.run(Self.early, now: Self.start, lastImportStart: Self.start)
        #expect(first.plan.isEmpty)
        #expect(first.settle.waiting == 1)
        let sighting = try #require(first.settle.sightings[uuid(10)])
        #expect(sighting.firstSeen == Self.start)
        let now = Self.start + 9 * Self.day
        let early = Self.run(
            Self.early, sightings: first.settle.sightings, now: now, lastImportStart: Self.start + Self.settle - 1)
        #expect(early.plan.isEmpty)
        #expect(early.settle.sightings == first.settle.sightings)
        let exact = Self.run(
            Self.early, sightings: first.settle.sightings, now: now, lastImportStart: Self.start + Self.settle)
        #expect(exact.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
        #expect(exact.settle.waiting == 0)
        // No import of this store yet: nothing goes, however long ago the sighting is.
        #expect(Self.run(Self.early, sightings: first.settle.sightings, now: now).plan.isEmpty)
    }

    /// A blob that got linked (by the mirroring, or the run before) drops its sighting.
    @Test func aLinkedBlobDropsItsSighting() {
        let first = Self.run(Self.early, now: Self.start)
        #expect(!first.settle.sightings.isEmpty)
        var linked = Self.early
        linked.blobs[0].linkedDocumentInstanceID = uuid(1)
        let next = Self.run(linked, sightings: first.settle.sightings, now: Self.start + Self.day)
        #expect(next.settle.sightings.isEmpty)
        #expect(next.settle.waiting == 0)
        // So does a blob that is gone.
        let gone = Self.run(
            RepairSnapshot(documents: Self.early.documents), sightings: first.settle.sightings,
            now: Self.start + Self.day)
        #expect(gone.settle.sightings.isEmpty)
    }

    /// `.noGate` (a local store) and `.never` link at once and keep no sighting: `relinkable` is `nil`, every blob.
    @Test(arguments: [TrashPurgeMode.noGate, .never])
    func aModeWithoutTheSettleLinksAtOnce(mode: TrashPurgeMode) {
        let result = Self.run(Self.early, mode: mode, now: Self.start)
        #expect(result.settle.relinkable == nil)
        #expect(result.settle.sightings.isEmpty)
        #expect(result.settle.waiting == 0)
        #expect(result.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
    }

    /// A run while the clock is behind keeps the sighting's date, and an import start after `now` does not count
    /// (`DedupeSettle`'s rule).
    @Test func aClockThatIsBehindOnlyDelays() throws {
        let sightings = [uuid(10): try #require(Self.run(Self.early, now: Self.start).settle.sightings[uuid(10)])]
        let behind = Self.run(
            Self.early, sightings: sightings, now: Self.start - Self.day, lastImportStart: Self.start + Self.settle)
        #expect(behind.plan.isEmpty)
        #expect(behind.settle.sightings == sightings)
    }

    /// A blob whose `id` has no free document of its kind (a stray second thumbnail; a blob a re-pairing left over)
    /// holds no sighting, and an earlier one is dropped: else it would be linked at once to a copy that arrives without
    /// its own (review B1 of the plan).
    @Test func aBlobWithoutAFreeDocumentHoldsNoSighting() {
        let stray = RepairSnapshot(
            documents: [document(1, id: 1050, linkedBlobs: [.thumbnail])],
            blobs: [blob(.thumbnail, 10, documentID: 50)])
        #expect(RelinkSettle.candidates(in: stray).isEmpty)
        let earlier = [uuid(10): DedupeSighting(fingerprint: "old", firstSeen: Self.start)]
        let result = Self.run(stray, sightings: earlier, now: Self.start + Self.day)
        #expect(result.settle.sightings.isEmpty)
        #expect(result.settle.waiting == 0)
        #expect(result.plan.isEmpty)
        // A blob without a `documentID`, or of an `id` with no document, is none either.
        let orphans = RepairSnapshot(
            documents: [document(1)], blobs: [blob(.file, 11, documentID: nil), blob(.file, 12, documentID: 99)])
        #expect(RelinkSettle.candidates(in: orphans).isEmpty)
    }

    /// A stray thumbnail with no free document for eight days; then a copy Z of its `id` arrives without a thumbnail.
    /// The wait starts at Z's arrival: an import that would have released a sighting from the start does not, one that
    /// starts the settle length after Z's arrival does.
    @Test func anArrivingCopyStartsTheWaitAgain() {
        var sightings: [UUID: DedupeSighting] = [:]
        let stray = RepairSnapshot(
            documents: [document(1, id: 1050, linkedBlobs: [.thumbnail])],
            blobs: [blob(.thumbnail, 10, documentID: 50)])
        for day in 0...8 {
            let result = Self.run(stray, sightings: sightings, now: Self.start + Double(day) * Self.day)
            #expect(result.plan.isEmpty)
            sightings = result.settle.sightings
        }
        var arrived = stray
        arrived.documents.append(document(2, id: 1050, created: 50))
        let arrival = Self.start + 8 * Self.day
        let atArrival = Self.run(
            arrived, sightings: sightings, now: arrival, lastImportStart: Self.start + Self.settle)
        #expect(atArrival.plan.isEmpty)
        #expect(atArrival.settle.sightings[uuid(10)]?.firstSeen == arrival)
        let early = Self.run(
            arrived, sightings: atArrival.settle.sightings, now: arrival + 9 * Self.day,
            lastImportStart: arrival + Self.settle - 1)
        #expect(early.plan.isEmpty)
        let late = Self.run(
            arrived, sightings: atArrival.settle.sightings, now: arrival + 9 * Self.day,
            lastImportStart: arrival + Self.settle)
        #expect(late.plan.operations == [.relink(blob: uuid(10), to: uuid(2))])
    }

    /// Another copy that arrives, of another `instanceID`, starts the wait again. It changes both the free documents and
    /// the rows of the `id`; `theFreeDocumentsAloneRestartTheWait` isolates the first.
    @Test func anotherFreeDocumentStartsTheWaitAgain() {
        let first = Self.run(Self.early, now: Self.start)
        var arrived = Self.early
        arrived.documents.append(document(2, id: 1050, created: 50))
        let later = Self.start + 3 * Self.day
        let next = Self.run(
            arrived, sightings: first.settle.sightings, now: later, lastImportStart: Self.start + Self.settle)
        #expect(next.settle.sightings[uuid(10)]?.firstSeen == later)
    }

    /// The free documents alone (first review of pklnx/dokumentum-legacy#414, N2): Y and Z of one `id` are free, a stray file waits; Z's own
    /// file then gets linked, with the same rows of the `id`. The free set changed, so the wait starts again, and the
    /// import that would have released the old sighting releases nothing. Defence in depth: in a real store a change of
    /// the free set with the same rows needs every row to have been there for the whole wait. *Counter-proof:* the text
    /// without the free documents (the old sighting releases).
    @Test func theFreeDocumentsAloneRestartTheWait() {
        let rows = [uuid(1050): ["row-Y", "row-Z"]]
        let both = RepairSnapshot(
            documents: [document(1, id: 1050), document(2, id: 1050)], blobs: [blob(.file, 10, documentID: 50)])
        let first = Self.run(both, now: Self.start, rows: rows)
        #expect(first.settle.waiting == 1)
        var linked = both
        linked.documents[1].linkedBlobs = [.file]
        let later = Self.start + 8 * Self.day
        let next = Self.run(
            linked, sightings: first.settle.sightings, now: later, lastImportStart: Self.start + Self.settle,
            rows: rows)
        #expect(next.plan.isEmpty, "the old sighting released the blob")
        #expect(next.settle.sightings[uuid(10)]?.firstSeen == later)
    }

    /// Delta review dB1 of the plan: a free Y of `instanceID` 1 holds a sighting; another row of `instanceID` 1 arrives
    /// and becomes the pick, so the free set still reads `{1}`. The rows of the `id` changed, so the wait starts again,
    /// and the import that would have released the old sighting releases nothing.
    @Test func aNewPickOfTheSameInstanceStartsTheWaitAgain() {
        let first = Self.run(Self.early, now: Self.start, rows: [uuid(1050): ["row-Y"]])
        let later = Self.start + 3 * Self.day
        let importStart = Self.start + Self.settle
        // The planning read keeps the pick: the snapshot is the same, one more row of the `id` is in the store.
        let next = Self.run(
            Self.early, sightings: first.settle.sightings, now: later + 5 * Self.day, lastImportStart: importStart,
            rows: [uuid(1050): ["row-W", "row-Y"]])
        #expect(next.plan.isEmpty)
        #expect(next.settle.sightings[uuid(10)]?.firstSeen == later + 5 * Self.day)
        // The same rows in another order are the same view: released.
        let same = Self.run(
            Self.early, sightings: first.settle.sightings, now: later + 5 * Self.day, lastImportStart: importStart,
            rows: [uuid(1050): ["row-Y"]])
        #expect(same.plan.operations == [.relink(blob: uuid(10), to: uuid(1))])
    }

    /// The text: its version, the kind, the `id`, the free documents and the rows, in any order, each part with its
    /// length, so a row identity that holds the separator moves no boundary (delta review 3, d3N1).
    @Test func theTextIsCanonicalAndLengthPrefixed() {
        let candidate = RelinkCandidate(
            blob: uuid(10), kind: .file, documentID: uuid(1050), freeDocuments: [uuid(2), uuid(1)])
        var reordered = candidate
        reordered.freeDocuments.reverse()
        #expect(
            RelinkSettle.canonicalText(of: candidate, rows: ["a", "b"])
                == RelinkSettle.canonicalText(of: reordered, rows: ["b", "a"]))
        #expect(
            RelinkSettle.canonicalText(of: candidate, rows: ["a\nb"])
                != RelinkSettle.canonicalText(of: candidate, rows: ["a", "b"]))
        var thumbnail = candidate
        thumbnail.kind = .thumbnail
        #expect(
            RelinkSettle.canonicalText(of: candidate, rows: []) != RelinkSettle.canonicalText(of: thumbnail, rows: []))
        #expect(RelinkSettle.formatVersion == 1)
        #expect(
            RelinkSettle.canonicalText(of: candidate, rows: ["k"])
                == [
                    "relink-fingerprint v1", "4:file", uuid(1050).uuidString, "free 2", uuid(1).uuidString,
                    uuid(2).uuidString, "rows 1", "1:k",
                ].joined(separator: "\n"))
    }

    /// The candidates are the blobs pass 4 would link now, with the free documents `relinkBlobs` serves.
    @Test func theCandidatesAreWhatPass4WouldLink() {
        let state = RepairSnapshot(
            documents: [
                document(1, id: 1050, created: 8), document(2, id: 1050, created: 7),
                document(3, id: 1050, created: 9, linkedBlobs: [.file]),
            ],
            blobs: [
                blob(.file, 10, created: 2, documentID: 50), blob(.file, 11, created: 1, documentID: 50),
                blob(.text, 12, documentID: 50, linkedTo: 1),
            ])
        let candidates = RelinkSettle.candidates(in: state)
        #expect(candidates.map(\.blob) == [uuid(11), uuid(10)])
        #expect(candidates.allSatisfy { $0.freeDocuments == [uuid(2), uuid(1)] && $0.kind == .file })
    }
}
