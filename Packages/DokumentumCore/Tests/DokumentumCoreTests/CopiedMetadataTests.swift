import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Metadata records with copies sharing an `instanceID` meet every background writer that links or checks metadata.
/// Since pklnx/dokumentum-legacy#331 a record with copies is met through its **pick** (`MetadataCopies`: the smallest token): matched,
/// linked, captured and checked through it, whichever copy a document links (plan revision of pklnx/dokumentum-legacy#331, tests 4, 5, 13 and
/// 16). Only **tied** copies (no unique pick: both tokens `nil`) stay absent, as pklnx/dokumentum-legacy#205 and pklnx/dokumentum-legacy#207 made every copy: never
/// captured, never checked, never linked, and a tied tag counts as a user tag. Every case names the pick through
/// `CopyTokens` (`.pickFirst`, `.pickSecond`, `.tied`), and runs once per linked copy (the first- or the
/// second-inserted). Every case lands on its first run and leaves nothing for the next. Stub classifier and stub
/// stages; tests wait for reports.
struct CopiedMetadataTests {
    /// Which copy the document links.
    enum Linked: String, CaseIterable, CustomTestStringConvertible {
        case first, second
        var testDescription: String { "\(rawValue)-inserted" }
    }

    private static func row(_ copies: (instanceID: UUID, first: UUID, second: UUID), _ linked: Linked) -> UUID {
        linked == .first ? copies.first : copies.second
    }

    // MARK: 16a (5). Every exit of the step

    enum Exit: String, CaseIterable {
        case answer, declined, shortText, switchOff, unavailable, notReadyAtTheClaimsEnd, gaveUp
    }

    struct ExitRun: Sendable, CustomTestStringConvertible {
        var exit: Exit
        var linked: Linked
        var tokens: CopyTokens
        var testDescription: String { "\(exit.rawValue), \(linked.testDescription), \(tokens.rawValue)" }
        static let all = Exit.allCases.flatMap { exit in
            Linked.allCases.flatMap { linked in
                CopyTokens.allCases.map { ExitRun(exit: exit, linked: linked, tokens: $0) }
            }
        }
    }

    /// Test 16a (and 5 for `.tied`): a document in `classify` links one copy of a tag, correspondent or type, the pick
    /// or the hidden copy, in both insertion orders, or one of two tied copies: every exit of the step leaves
    /// `classify` on its first writing run, the copy stays linked, and the next run writes nothing (counter-proof:
    /// capture the linked row, `RowState.capture(record)` as on `main` after pklnx/dokumentum-legacy#450, with `copies()` holding only tied groups;
    /// every case where the document links the hidden copy backs off and stays in `classify`).
    @Test(arguments: MetadataKind.allCases, ExitRun.all)
    func everyExitLeavesClassifyOnItsFirstRun(kind: MetadataKind, run: ExitRun) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let failures = store.failures(deviceA)
        let counter = store.failures(deviceA)
        let exit = run.exit
        let id = try store.insertClassify(text: exit == .shortText ? "Datum: 13.11.2026" : billText)
        let copies = try store.insertCopies(kind, "Privat", tokens: run.tokens)
        let linked = Self.row(copies, run.linked)
        try store.linkCopy(id, kind, row: linked)
        struct Broken: Error {}
        let availability: ClassifierAvailability =
            switch exit {
            case .unavailable: .unavailable(.deviceNotEligible)
            case .notReadyAtTheClaimsEnd: .notReady
            default: .available
            }
        let classifier = StubClassifier(availability: availability) { _ in
            switch exit {
            case .declined: throw ClassificationFailure.declined(.refusal)
            case .gaveUp: throw Broken()
            default: return billSuggestion
            }
        }
        if exit == .switchOff { ClassificationSettings(defaultsSuite: failures.defaultsSuite).isEnabled = false }
        let queue = store.classifyingQueue(
            classifier: classifier, failures: failures, classificationFailures: counter, clock: clock)

        var report = await queue.run()
        // The runs before the exit's own write nothing that could back off.
        let waits: [TimeInterval] =
            switch exit {
            case .notReadyAtTheClaimsEnd: [ProcessingClaimRules.takeoverInterval + 1]
            case .gaveUp: [60, 10 * 60]
            default: []
            }
        for wait in waits {
            #expect(report.done == 0 && report.backedOff == 0, "\(exit): \(report)")
            clock.advance(by: wait)
            report = await queue.run()
        }

        #expect(report.done == 1, "\(exit): \(report)")
        #expect(report.backedOff == 0, "\(exit)")
        #expect(try store.classified(id).stateRaw == "done")
        #expect(try store.linkedRows(id, kind).contains(linked), "the linked copy stays linked")

        clock.advance(by: 60)
        let next = await queue.run()

        #expect(next.saves == 0 && next.backedOff == 0 && next.done == 0, "\(next)")
    }

    // MARK: 2. The classifier's names meet copies

    /// The answer's correspondent and type exist only as two live copies each, the younger inserted first or the
    /// older. With a pick (pklnx/dokumentum-legacy#331) the names resolve to the pick, which is linked; tied copies are resolved as if they
    /// did not exist, so a new correspondent and type are linked (pklnx/dokumentum-legacy#207). Neither copy is changed (counter-proofs: the
    /// old `withoutCopies` creates new records next to a pick; resolving tied copies on all live records backs off in
    /// the order where the check keeps the other copy).
    @Test(arguments: [true, false], CopyTokens.allCases)
    func aCorrespondentAndATypeThatOnlyCopiesCarry(youngerFirst: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        let gap: TimeInterval = youngerFirst ? -60 : 60
        let correspondent = try store.insertCopies(
            .correspondent, "Stadtwerke Musterstadt GmbH", gap: gap, tokens: tokens)
        let type = try store.insertCopies(.documentType, "Abrechnung", gap: gap, tokens: tokens)

        let report = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()

        #expect(report.classified == 1, "\(report)")
        #expect(report.backedOff == 0)
        let row = try store.classified(id)
        #expect(row.stateRaw == "done")
        #expect(row.correspondent == "Stadtwerke Musterstadt GmbH" && row.documentType == "Abrechnung")
        let document = try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container)))
        if tokens == .tied {
            #expect(document.correspondent?.instanceID != correspondent.instanceID, "a new correspondent")
            #expect(document.documentType?.instanceID != type.instanceID, "a new type")
            #expect(try store.correspondents() == Array(repeating: "Stadtwerke Musterstadt GmbH", count: 3))
            #expect(try store.documentTypes() == ["Abrechnung", "Abrechnung", "Abrechnung"])
        } else {
            #expect(document.correspondent?.id == ProcessingStore.pickAndHidden(correspondent, tokens).pick)
            #expect(document.documentType?.id == ProcessingStore.pickAndHidden(type, tokens).pick)
            #expect(try store.correspondents() == Array(repeating: "Stadtwerke Musterstadt GmbH", count: 2))
            #expect(try store.documentTypes() == ["Abrechnung", "Abrechnung"])
        }
        try expectLive(store, .correspondent, correspondent, name: "Stadtwerke Musterstadt GmbH")
        try expectLive(store, .documentType, type, name: "Abrechnung")
    }

    /// The answer's tag exists only as two live copies: with a pick, the pick is the one live "Strom" and is linked;
    /// tied copies give no classifier tag, and no new tag (tags are never created; counter-proof: the old
    /// `withoutCopies` links nothing next to a pick).
    @Test(arguments: [true, false], CopyTokens.allCases)
    func aTagThatOnlyCopiesCarry(youngerFirst: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        let tag = try store.insertCopies(.tag, "Strom", gap: youngerFirst ? -60 : 60, tokens: tokens)

        let report = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()

        #expect(report.classified == 1, "\(report)")
        #expect(report.backedOff == 0)
        #expect(try store.classified(id).tags == (tokens == .tied ? [] : ["Strom"]))
        if tokens != .tied {
            #expect(try store.linkedRows(id, .tag) == [ProcessingStore.pickAndHidden(tag, tokens).pick])
        }
        #expect(try store.tagCount() == 2)
        try expectLive(store, .tag, tag, name: "Strom")
    }

    /// Fix round 1 of pklnx/dokumentum-legacy#207 (review B P1, A-N3 = B-N2): two live copies "Strom" and one distinct live "Strom". Tied
    /// copies are resolved as if they did not exist, so the distinct tag is the only candidate and is linked; with a
    /// pick there are two live "Strom" (the pick and the distinct one), so `MetadataMatcher.tag` links none
    /// (counter-proofs: resolve tied copies on all live records, links none; dedupe the live records by `instanceID`
    /// for tied copies, keeps a copy as a second "Strom" and links none either).
    @Test(arguments: [true, false], CopyTokens.allCases)
    func aDistinctLiveTagNextToCopies(youngerFirst: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        let copies = try store.insertCopies(.tag, "Strom", gap: youngerFirst ? -60 : 60, tokens: tokens)
        let distinct = try store.insertMetadata(.tag, "Strom")

        let report = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()

        #expect(report.classified == 1, "\(report)")
        #expect(report.backedOff == 0)
        let document = try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container)))
        #expect((document.tags ?? []).map(\.instanceID) == (tokens == .tied ? [distinct] : []))
        try expectLive(store, .tag, copies, name: "Strom", documents: 0)
    }

    /// Both copies are still live under `name`, and, with `documents`, that many documents link them together.
    private func expectLive(
        _ store: ProcessingStore, _ kind: MetadataKind, _ copies: (instanceID: UUID, first: UUID, second: UUID),
        name: String, documents: Int? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let context = ModelContext(store.container)
        let id = copies.instanceID
        let rows: [(name: String, isLive: Bool, documents: Int)] =
            switch kind {
            case .tag:
                try context.fetch(FetchDescriptor<DokumentumCore.Tag>(predicate: #Predicate { $0.instanceID == id }))
                    .map { ($0.name, $0.isLive, $0.documents?.count ?? 0) }
            case .correspondent:
                try context.fetch(FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == id }))
                    .map { ($0.name, $0.isLive, $0.documents?.count ?? 0) }
            case .documentType:
                try context.fetch(FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID == id }))
                    .map { ($0.name, $0.isLive, $0.documents?.count ?? 0) }
            }
        #expect(rows.count == 2, sourceLocation: sourceLocation)
        #expect(rows.allSatisfy { $0.name == name && $0.isLive }, "\(rows)", sourceLocation: sourceLocation)
        if let documents {
            #expect(rows.map(\.documents).reduce(0, +) == documents, "\(rows)", sourceLocation: sourceLocation)
        }
    }

    // MARK: 5. T13: a tag with tied copies is a user tag

    /// The document's tag is one of two tied copies of a rule tag whose rule matches the text, alone or next to a live
    /// rule tag whose rule matches too (plan review B1 of pklnx/dokumentum-legacy#207): the copy counts as a user tag, so the classifier's
    /// unique live tag "Strom" is not added (counter-proof A: read the copy's rule, and "Strom" is added in both;
    /// counter-proof CP1: leave copies out of the rules without counting them as user tags, and "Strom" is added next
    /// to the live tag).
    @Test(arguments: [false, true], Linked.allCases)
    func aTagWithTiedCopiesIsAUserTag(nextToALiveRuleTag: Bool, linked: Linked) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        try store.insertMetadata(.tag, "Strom")
        let copies = try store.insertCopies(.tag, "Energie kopiert", rule: (.any, "Stadtwerke"), tokens: .tied)
        try store.linkCopy(id, .tag, row: Self.row(copies, linked))
        if nextToALiveRuleTag {
            let energie = try store.insertRule(.tag, "Energie", .any, "Stadtwerke")
            try store.link(id, .tag, energie)
        }

        let report = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()

        #expect(report.classified == 1, "\(report)")
        #expect(report.backedOff == 0)
        #expect(
            try store.classified(id).tags
                == (nextToALiveRuleTag ? ["Energie", "Energie kopiert"] : ["Energie kopiert"]))
    }

    // MARK: 16b. `hasUserTag` reads the pick

    /// Test 16b: the document links the hidden copy of a tag. (i) The pick has a rule that matches the text and the
    /// hidden copy none: the tag is a rule tag, so the classifier's "Strom" is added. (ii) The hidden copy has the
    /// matching rule and the pick none: the tag is a user tag, so nothing is added. Both in both insertion orders
    /// (counter-proof: evaluate the linked row's rule in `hasUserTag`; both results flip).
    @Test(arguments: [true, false], CopyTokens.picked)
    func hasUserTagReadsThePick(pickHasTheRule: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        try store.insertMetadata(.tag, "Strom")
        let copies = try store.insertCopies(.tag, "Energie kopiert", tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        try store.setRowRule(.tag, row: pickHasTheRule ? pick : hidden, .any, "Stadtwerke")
        try store.linkCopy(id, .tag, row: hidden)

        let report = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()

        #expect(report.classified == 1 && report.backedOff == 0, "\(report)")
        #expect(try store.classified(id).tags == (pickHasTheRule ? ["Energie kopiert", "Strom"] : ["Energie kopiert"]))
        #expect(try store.linkedRows(id, .tag).contains(hidden), "the hidden copy stays linked")
    }

    // MARK: 7 (16d). The check still covers the rows

    /// The document links one copy of a tag (the pick, the hidden copy, or a tied copy) and the live rule tag
    /// "Energie"; a rule edit of "Energie" in the write's window still makes it back off, and the next run lands with
    /// the edit kept (plan review N1 of pklnx/dokumentum-legacy#207, R4; counter-proof: skip the whole tag capture when any linked tag has
    /// copies, and the first run lands over the edit).
    @Test(arguments: Linked.allCases, CopyTokens.allCases)
    func aRuleEditOfALiveTagNextToACopyInTheWindowBacksOff(linked: Linked, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        try store.insertMetadata(.tag, "Strom")
        let copies = try store.insertCopies(.tag, "Privat", tokens: tokens)
        try store.linkCopy(id, .tag, row: Self.row(copies, linked))
        let energie = try store.insertRule(.tag, "Energie", .any, "Stadtwerke")
        try store.link(id, .tag, energie)
        let hooks = ProcessingQueue.Hooks(
            beforeCheck: once({ $0 == ProcessingQueue.Write.classification }) {
                try store.setRule(.tag, energie, .any, "Telekom")
            })
        let queue = store.classifyingQueue(classifier: StubClassifier(), clock: TestClock(), hooks: hooks)

        let first = await queue.run()

        #expect(first.backedOff == 1, "\(first)")
        #expect(first.classified == 0)
        #expect(try store.classified(id).stateRaw == "classify")

        let next = await queue.run()

        #expect(next.classified == 1, "\(next)")
        #expect(next.backedOff == 0)
        #expect(try store.rawRule(.tag, energie)?.pattern == "Telekom", "the edit stays")
        #expect(try store.classified(id).tags == ["Energie", "Privat"])
    }

    /// Test 16d: the document links the **hidden** copy, and the pick's rule (a tag) or name (a correspondent, a type)
    /// is edited in the write's window. The write captured the pick, so it backs off, and the next run lands with the
    /// edit kept, in both insertion orders (counter-proof: not capturing linked records with copies, pklnx/dokumentum-legacy#207's rule for
    /// every copy, makes the first run land over the edit).
    @Test(arguments: MetadataKind.allCases, CopyTokens.picked)
    func anEditOfThePickInTheWindowBacksOff(kind: MetadataKind, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        try store.insertMetadata(.tag, "Strom")
        let copies = try store.insertCopies(
            kind, "Privat", rule: kind == .tag ? (.any, "Stadtwerke") : nil, tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        try store.linkCopy(id, kind, row: hidden)
        let hooks = ProcessingQueue.Hooks(
            beforeCheck: once({ $0 == ProcessingQueue.Write.classification }) {
                if kind == .tag {
                    try store.setRowRule(.tag, row: pick, .any, "Telekom")
                } else {
                    try store.renameRow(kind, row: pick, to: "Umbenannt")
                }
            })
        let queue = store.classifyingQueue(classifier: StubClassifier(), clock: TestClock(), hooks: hooks)

        let first = await queue.run()

        #expect(first.backedOff == 1 && first.saves == 0, "\(first)")
        #expect(try store.classified(id).stateRaw == "classify")

        let next = await queue.run()

        #expect(next.classified == 1 && next.backedOff == 0, "\(next)")
        if kind == .tag {
            #expect(try store.rowRule(.tag, row: pick) == RawRule("any", "Telekom"), "the edit stays")
            #expect(try store.classified(id).tags == ["Privat"], "the pick's new rule does not explain the tag")
        } else {
            #expect(try store.rowName(kind, row: pick) == "Umbenannt", "the edit stays")
        }
        #expect(try store.linkedRows(id, kind).contains(hidden))
    }

    /// Fix round 1 of pklnx/dokumentum-legacy#207 (review A P3, A-N1): the document already links a live correspondent or type without
    /// copies, and one copy of a tag (the pick, the hidden copy or a tied copy). A rename of that record in the write's
    /// window still makes the write back off, and the next run lands with the rename kept (counter-proof: review A's
    /// M3, skip the capture of the linked correspondent and type, and the first run lands over the rename).
    @Test(arguments: [MetadataKind.correspondent, .documentType], CopyTokens.allCases)
    func aRenameOfALinkedRecordNextToACopyInTheWindowBacksOff(kind: MetadataKind, tokens: CopyTokens) async throws {
        for linked in Linked.allCases {
            let store = try ProcessingStore()
            defer { store.remove() }
            let id = try store.insertClassify()
            let known = try store.insertMetadata(kind, "Meine Wahl")
            try store.link(id, kind, known)
            let copies = try store.insertCopies(.tag, "Privat", tokens: tokens)
            try store.linkCopy(id, .tag, row: Self.row(copies, linked))
            let hooks = ProcessingQueue.Hooks(
                beforeCheck: once({ $0 == ProcessingQueue.Write.classification }) {
                    try store.renameMetadata(kind, known, to: "Umbenannt")
                })
            let queue = store.classifyingQueue(classifier: StubClassifier(), clock: TestClock(), hooks: hooks)

            let first = await queue.run()

            #expect(first.backedOff == 1 && first.saves == 0, "\(linked): \(first)")
            #expect(try store.metadataName(kind, known) == "Umbenannt", "the rename was written over")
            #expect(try store.classified(id).stateRaw == "classify")

            let next = await queue.run()

            #expect(next.classified == 1 && next.backedOff == 0, "\(linked): \(next)")
            #expect(try store.metadataName(kind, known) == "Umbenannt")
            #expect(try store.detected(id).stateRaw == "done")
        }
    }

    // MARK: 16c. A copy that is a tombstone

    /// Test 16c (fix round 1 of pklnx/dokumentum-legacy#207, A-N2 = B-N1): the document links the live one of two records sharing an
    /// `instanceID`, and the other is a merge's tombstone (pklnx/dokumentum-legacy#205's B1 shape), for every kind. The tombstone is the pick
    /// (`.pickFirst` with the tombstone first, `.pickSecond` with it second), the hidden copy, or tied with the live
    /// one. The write lands on its first run, the live copy stays linked (a tombstone pick counts as a user tag), and
    /// the next run writes nothing (counter-proofs: capture the linked row; with the tombstone as the pick the check
    /// reads the tombstone and the write backs off on every run. Review A's M1 = B's O2, count tied copies on live
    /// records only; with the tombstone tied and first the check keeps the tombstone and backs off).
    @Test(arguments: MetadataKind.allCases, CopyTokens.allCases)
    func aLiveCopyNextToATombstoneCopyLands(kind: MetadataKind, tokens: CopyTokens) async throws {
        for tombstoneFirst in [true, false] {
            let store = try ProcessingStore()
            defer { store.remove() }
            let clock = TestClock()
            let id = try store.insertClassify()
            let keeper = try store.insertMetadata(kind, "Woanders")
            let copies = try store.insertCopies(kind, "Privat", tokens: tokens)
            let (tombstone, live) = tombstoneFirst ? (copies.first, copies.second) : (copies.second, copies.first)
            try store.mergeCopy(kind, row: tombstone, into: keeper)
            try store.linkCopy(id, kind, row: live)
            let queue = store.classifyingQueue(classifier: StubClassifier(), clock: clock)

            let first = await queue.run()

            #expect(first.done == 1 && first.backedOff == 0, "tombstone first \(tombstoneFirst): \(first)")
            #expect(try store.classified(id).stateRaw == "done")
            #expect(try store.linkedRows(id, kind).contains(live), "the live copy stays linked")
            if kind == .tag {
                // A tombstone pick, or tied copies, make the tag a user tag; a live pick without a rule too.
                #expect(try store.classified(id).tags == ["Privat"])
            }

            clock.advance(by: 60)
            let next = await queue.run()

            #expect(next.saves == 0 && next.backedOff == 0 && next.done == 0, "\(next)")
        }
    }

    // MARK: 4. Matching on copies

    enum Writer: String, CaseIterable { case textWrite, bulkRun }

    struct WriterRun: Sendable, CustomTestStringConvertible {
        var writer: Writer
        var tokens: CopyTokens
        var testDescription: String { "\(writer.rawValue), \(tokens.rawValue)" }
        static let all = Writer.allCases.flatMap { writer in
            CopyTokens.allCases.map { WriterRun(writer: writer, tokens: $0) }
        }
    }

    /// Runs `writer` twice on `id`: the first run must land without a back-off, the second must change nothing.
    /// Returns the bulk run's `copiedRules` (0 for the text write).
    private func runTwice(
        _ writer: Writer, _ store: ProcessingStore, changes: Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Int {
        switch writer {
        case .textWrite:
            let queue = store.queue(deviceA, stage: textStage(), clock: TestClock())
            let report = await queue.run()
            #expect(report.done == 1 && report.backedOff == 0, "\(report)", sourceLocation: sourceLocation)
            let next = await queue.run()
            #expect(next.saves == 0 && next.backedOff == 0, "\(next)", sourceLocation: sourceLocation)
            return 0
        case .bulkRun:
            let report = try #require(await store.matchingRun().run())
            #expect(
                report.changed == (changes ? 1 : 0) && report.skipped == 0, "\(report)", sourceLocation: sourceLocation)
            let next = try #require(await store.matchingRun().run())
            #expect(next.changed == 0 && next.skipped == 0, "\(next)", sourceLocation: sourceLocation)
            return report.copiedRules
        }
    }

    /// Inserts the document `writer` runs on.
    private func insertDocument(_ writer: Writer, _ store: ProcessingStore) throws -> UUID {
        switch writer {
        case .textWrite: try store.insert(device: deviceA, claimedAt: processingStart)
        case .bulkRun: try store.insertWithText(billText)
        }
    }

    /// Test 4 (and 5 for `.tied`): a tag, a correspondent or a type with two copies, a matching rule on both, and a
    /// text that matches. With a pick the document links the pick, the write lands on its first run in both insertion
    /// orders, and the next run writes nothing; tied copies are no rule (`copiedRules` 1) and never linked
    /// (counter-proofs: `RowRecords.fetchMetadata` without `MetadataCopies.ordered` backs off in the order where the
    /// check keeps the other copy, the pklnx/dokumentum-legacy#205 failure; the old `withoutCopies` never applies the rule; treating a tied
    /// group as having a pick, its first row, backs off in one insertion order).
    @Test(arguments: MetadataKind.allCases, WriterRun.all)
    func aRuleOnCopiesLinksThePick(kind: MetadataKind, run: WriterRun) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try insertDocument(run.writer, store)
        let copies = try store.insertCopies(kind, "Stadtwerke", rule: (.any, "Stadtwerke"), tokens: run.tokens)

        let copied = try await runTwice(run.writer, store, changes: run.tokens != .tied)

        if run.tokens == .tied {
            #expect(try store.linkedRows(id, kind).isEmpty, "tied copies are never linked")
            if run.writer == .bulkRun { #expect(copied == 1) }
        } else {
            #expect(try store.linkedRows(id, kind) == [ProcessingStore.pickAndHidden(copies, run.tokens).pick])
            #expect(copied == 0)
        }
    }

    /// Test 4, N2: the pick is merged into another record, and the hidden copy is live with the matching rule, in
    /// both insertion orders: nothing is linked, `copiedRules` is 0, and the run writes nothing (counter-proof: filter
    /// by `isLive` before the pick, in `RuleRecords.add` and `live()`; the hidden copy's rule applies and links it, and
    /// the check then reads the tombstone pick and backs off on every run).
    @Test(arguments: MetadataKind.allCases, Writer.allCases)
    func aTombstonePickAppliesNoRule(kind: MetadataKind, writer: Writer) async throws {
        for tokens in CopyTokens.picked {
            let store = try ProcessingStore()
            defer { store.remove() }
            let id = try insertDocument(writer, store)
            let keeper = try store.insertMetadata(kind, "Woanders")
            let copies = try store.insertCopies(kind, "Stadtwerke", rule: (.any, "Stadtwerke"), tokens: tokens)
            try store.mergeCopy(kind, row: ProcessingStore.pickAndHidden(copies, tokens).pick, into: keeper)

            let copied = try await runTwice(writer, store, changes: false)

            #expect(try store.linkedRows(id, kind).isEmpty, "\(tokens)")
            #expect(copied == 0)
        }
    }

    /// The document already links one copy of a tag, correspondent or type (either insertion, for every `CopyTokens`),
    /// and the tag rule "Strom" matches: the text write and the bulk run land on the first run, the copy stays linked,
    /// and the next run changes nothing. They put only what the fill links into the check, never the document's
    /// earlier links (counter-proof: capture the document's linked rows in `MetadataFill.applyRules`; the cases on the
    /// copy the check does not keep back off).
    @Test(arguments: MetadataKind.allCases, WriterRun.all)
    func theTextWriteAndTheBulkRunLandWithALinkedCopy(kind: MetadataKind, run: WriterRun) async throws {
        for linked in Linked.allCases {
            let store = try ProcessingStore()
            defer { store.remove() }
            try store.insertRule(.tag, "Strom", .any, "Strom")
            let id = try insertDocument(run.writer, store)
            let copies = try store.insertCopies(kind, "Privat", tokens: run.tokens)
            let row = Self.row(copies, linked)
            try store.linkCopy(id, kind, row: row)

            _ = try await runTwice(run.writer, store, changes: true)

            #expect(try store.matched(id).tags.contains("Strom"), "\(linked)")
            #expect(try store.linkedRows(id, kind).contains(row), "the copy stays linked")
        }
    }

    // MARK: 13. The classification input

    /// Test 13: two copies of a correspondent, linked by 2 and 3 documents, give one name, the pick's, with 5 uses, so
    /// it ranks ahead of a record with 4; a tombstone pick next to a live hidden copy gives no name; tied copies give
    /// none (counter-proofs: counting per row ranks it behind "Telekom"; filtering by `isLive` before the pick lists
    /// the hidden copy's name).
    @Test(arguments: CopyTokens.allCases, [false, true])
    func theClassifierIsAskedForThePickWithTheUsesOfEveryCopy(tokens: CopyTokens, tombstonePick: Bool) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        let copies = try store.insertCopies(.correspondent, "Stadtwerke", tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        try store.renameRow(.correspondent, row: hidden, to: "Stadtwerke versteckt")
        for (row, count) in [(copies.first, 2), (copies.second, 3)] {
            for _ in 0..<count { try store.linkCopy(try store.insert(title: "Linked"), .correspondent, row: row) }
        }
        let telekom = try store.insertMetadata(.correspondent, "Telekom")
        for _ in 0..<4 { try store.link(try store.insert(title: "Telekom"), .correspondent, telekom) }
        if tombstonePick { try store.mergeCopy(.correspondent, row: pick, into: telekom) }

        let input = try #require(ProcessingQueue.readClassificationInput(of: id, in: store.container))

        let names = input.known.correspondents
        switch (tokens, tombstonePick) {
        case (.tied, _):
            #expect(names == ["Telekom"], "\(names)")
        case (_, true):
            #expect(names == ["Telekom"], "\(names)")
        case (_, false):
            #expect(names == ["Stadtwerke", "Telekom"], "\(names)")
        }
    }

    // MARK: The repair

    /// A copied loser: two live copies "Stadtwerke" and an older distinct "Stadtwerke", one document on each copy, for
    /// every `CopyTokens`. Run 1 merges the pick and moves **both** documents in the same pass (N1 of the plan review
    /// of pklnx/dokumentum-legacy#331: `touched` collects the documents of every row of the loser), run 2 writes nothing; no pass meets
    /// another save (counter-proof: collect only the pick row's `documents` in `touched`; run 2 then repoints the other
    /// copy's document).
    @Test(arguments: CopyTokens.allCases)
    func aCopiedLoserIsMergedWithoutMeetingAnotherSave(tokens: CopyTokens) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let context = ModelContext(store.container)
        let keeper = Correspondent(name: "Stadtwerke", createdAt: processingStart.addingTimeInterval(-3 * hour))
        context.insert(keeper)
        try context.save()
        let keeperID = keeper.instanceID
        let copies = try store.insertCopies(.correspondent, "Stadtwerke", tokens: tokens)
        let onFirst = try store.insert(title: "On the first copy")
        try store.linkCopy(onFirst, .correspondent, row: copies.first)
        let onSecond = try store.insert(title: "On the second copy")
        try store.linkCopy(onSecond, .correspondent, row: copies.second)

        let reports = try (1...2).map { run in
            try RepairRun.perform(
                in: store.container, now: processingStart.addingTimeInterval(Double(run) * hour),
                hasCompletedImport: true, dedupe: .never, sightings: nil)
        }

        for report in reports {
            #expect(!report.passes.contains { $0.metAnotherSave }, "\(report.passes)")
            #expect(report.skipped.isEmpty, "\(report.passes)")
        }
        #expect(reports[0].saves > 0, "\(reports.map(\.saves))")
        #expect(reports[1].saves == 0 && reports[1].plan.operations.isEmpty, "\(reports[1].plan)")
        for document in [onFirst, onSecond] {
            #expect(try store.detected(document).correspondentID == keeperID)
        }
        #expect(try store.correspondents().count == 3, "no row is deleted")
    }

    /// A copied keeper (plan review N3 of pklnx/dokumentum-legacy#207, R2): the classifier names a correspondent and a type that only two live
    /// copies carry, in either insertion order. Tied: the write creates new records, and the repair's first run merges
    /// them into the copies without meeting another save. With a pick (pklnx/dokumentum-legacy#331): the write links the pick, and the repair
    /// has nothing to do. Either way the document ends on a copy for both kinds, and the next run writes nothing.
    @Test(arguments: [true, false], CopyTokens.allCases)
    func aCopiedKeeperTakesTheClassifiersNames(youngerFirst: Bool, tokens: CopyTokens) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertClassify()
        let gap: TimeInterval = youngerFirst ? -60 : 60
        let correspondent = try store.insertCopies(
            .correspondent, "Stadtwerke Musterstadt GmbH", gap: gap, tokens: tokens)
        let type = try store.insertCopies(.documentType, "Abrechnung", gap: gap, tokens: tokens)
        let classified = await store.classifyingQueue(classifier: StubClassifier(), clock: TestClock()).run()
        #expect(classified.classified == 1 && classified.backedOff == 0, "\(classified)")

        let reports = try (1...2).map { run in
            try RepairRun.perform(
                in: store.container, now: processingStart.addingTimeInterval(Double(run) * hour),
                hasCompletedImport: true, dedupe: .never, sightings: nil)
        }

        for report in reports {
            #expect(!report.passes.contains { $0.metAnotherSave }, "\(report.passes)")
            #expect(report.skipped.isEmpty, "\(report.passes)")
        }
        #expect(reports[0].plan.operations.count == (tokens == .tied ? 2 : 0), "\(reports[0].plan)")
        #expect(reports[1].saves == 0 && reports[1].plan.operations.isEmpty, "\(reports[1].plan)")
        let document = try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container)))
        #expect(document.correspondent?.instanceID == correspondent.instanceID)
        #expect(document.documentType?.instanceID == type.instanceID)
        let context = ModelContext(store.container)
        let copiedCorrespondent = correspondent.instanceID
        let copiedType = type.instanceID
        let newCorrespondents = try context.fetch(
            FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID != copiedCorrespondent }))
        let newTypes = try context.fetch(
            FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID != copiedType }))
        #expect(newCorrespondents.count == (tokens == .tied ? 1 : 0) && newCorrespondents.allSatisfy { !$0.isLive })
        #expect(newTypes.count == (tokens == .tied ? 1 : 0) && newTypes.allSatisfy { !$0.isLive })
    }
}
