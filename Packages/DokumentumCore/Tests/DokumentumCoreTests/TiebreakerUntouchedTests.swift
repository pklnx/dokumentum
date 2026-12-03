import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// No write changes a token (pklnx/dokumentum-legacy#335, schema V5): the copy-order token is written once, at insert. Every writer of the
/// app leaves the token of every row it touches as it was, the `nil` of a row a V4 build wrote included, because a
/// token that moved would reorder copies on one device and not on another. Each test seeds rows with tokens and rows
/// without, runs one writer, and compares every token of the five entities.
@MainActor
struct TiebreakerUntouchedTests {
    /// The store: a document with a correspondent, a type and two tags, a second document, three saved views, and a
    /// row without a token in each of the five entities (`legacy`, as a V4 build left it).
    @MainActor private struct Seed {
        let store: ProcessingStore
        let document: UUID
        let legacyDocument: UUID
        let tag: UUID
        let otherTag: UUID
        let correspondent: UUID
        let type: UUID
        let views: [UUID]

        var container: ModelContainer { store.container }

        init() throws {
            store = try ProcessingStore()
            document = try store.insert(
                title: "Scan 2027-04-20", stateRaw: "done", device: deviceA, claimedAt: processingStart,
                textSource: .pdfText)
            legacyDocument = try store.insert(
                title: "Alt", stateRaw: "done", device: deviceA, claimedAt: processingStart)
            tag = try store.insertMetadata(.tag, "Strom")
            otherTag = try store.insertMetadata(.tag, "Haus")
            correspondent = try store.insertMetadata(.correspondent, "Stadtwerke Musterstadt GmbH")
            type = try store.insertMetadata(.documentType, "Abrechnung")
            let legacyTag = try store.insertMetadata(.tag, "Alt")
            let legacyCorrespondent = try store.insertMetadata(.correspondent, "Alt")
            let legacyType = try store.insertMetadata(.documentType, "Alt")
            let editor = SavedViewEditor(context: ModelContext(store.container))
            let criteria = try #require(SavedViewCriteria(text: "strom", tokens: [.inbox]))
            views = [
                try editor.create(name: "Eins", criteria: criteria),
                try editor.create(name: "Zwei", criteria: criteria),
                try editor.create(name: "Drei", criteria: criteria),
            ]
            let context = ModelContext(store.container)
            for model in try context.fetch(FetchDescriptor<Document>()) where model.instanceID == legacyDocument {
                model.tiebreaker = nil
            }
            for model in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) where model.instanceID == legacyTag {
                model.tiebreaker = nil
            }
            for model in try context.fetch(FetchDescriptor<Correspondent>())
            where model.instanceID == legacyCorrespondent { model.tiebreaker = nil }
            for model in try context.fetch(FetchDescriptor<DocumentType>()) where model.instanceID == legacyType {
                model.tiebreaker = nil
            }
            for model in try context.fetch(FetchDescriptor<SavedView>()) where model.instanceID == views[2] {
                model.tiebreaker = nil
            }
            try context.save()
            // The document links, so a classification and a matching run have something to keep.
            try store.link(document, .correspondent, correspondent)
            try store.link(document, .tag, tag)
        }

        /// Every row of the five entities, by entity and `instanceID`: its token, or "nil".
        func tokens() throws -> [String: String] {
            let context = ModelContext(container)
            var tokens: [String: String] = [:]
            func add(_ entity: String, _ instanceID: UUID, _ token: UUID?) {
                tokens["\(entity) \(instanceID)"] = token?.uuidString ?? "nil"
            }
            for row in try context.fetch(FetchDescriptor<Document>()) {
                add("Document", row.instanceID, row.tiebreaker)
            }
            for row in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) {
                add("Tag", row.instanceID, row.tiebreaker)
            }
            for row in try context.fetch(FetchDescriptor<Correspondent>()) {
                add("Correspondent", row.instanceID, row.tiebreaker)
            }
            for row in try context.fetch(FetchDescriptor<DocumentType>()) {
                add("DocumentType", row.instanceID, row.tiebreaker)
            }
            for row in try context.fetch(FetchDescriptor<SavedView>()) {
                add("SavedView", row.instanceID, row.tiebreaker)
            }
            return tokens
        }

        /// The tokens before, which hold both kinds of row (the test would pass for any writer otherwise).
        func baseline() throws -> [String: String] {
            let tokens = try tokens()
            #expect(tokens.values.contains("nil") && tokens.values.contains { $0 != "nil" })
            #expect(tokens.count >= 2 + 3 + 2 + 2 + 3, "\(tokens.keys.sorted())")
            return tokens
        }
    }

    /// Every token of `before` is still there with its value (a writer may add rows, never change one).
    private func expectUnchanged(
        _ before: [String: String], in seed: Seed, _ what: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let after = try seed.tokens()
        for (key, token) in before { #expect(after[key] == token, "\(what): \(key)", sourceLocation: sourceLocation) }
    }

    /// Every `DocumentEditor` change, on the document with the links, and a name that exists already.
    @Test func everyDocumentEditorWriteLeavesEveryToken() throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let before = try seed.baseline()
        let editor = DocumentEditor(context: ModelContext(seed.container))
        let day = try #require(DeadlineDay(storedValue: "2027-05-01"))
        let changes: [DocumentEditor.Change] = [
            .title("Neuer Titel"), .documentDate(Date(timeIntervalSince1970: 1_700_000_000)), .inbox(false),
            .correspondent(seed.correspondent), .correspondent(nil), .documentType(seed.type), .documentType(nil),
            .tag(seed.otherTag, true), .tag(seed.tag, false), .deadline(day, label: "Zahlen"), .deadlineLabel("Frist"),
            .deadlineDay(day), .deadlineDone(true), .dismissDeadlineSuggestion(day), .clearDeadline(dismissing: day),
            .notes("Notiz"), .favorite(true), .serialNumber(7), .serialNumber(nil), .assignNextSerialNumber,
        ]
        var saved = 0
        for change in changes {
            let outcome = try editor.apply(change, to: seed.document)
            #expect(outcome == .saved || outcome == .unchanged, "\(change) \(outcome)")
            if outcome == .saved { saved += 1 }
            try expectUnchanged(before, in: seed, "\(change)")
        }
        #expect(saved >= 15, "most changes are real writes, not no-ops: \(saved) of \(changes.count)")
        // The legacy document too: a write to a row without a token does not give it one.
        try editor.apply(.title("Alt, neu"), to: seed.legacyDocument)
        try expectUnchanged(before, in: seed, "the legacy document")
        // A name that exists already returns its row; a new name makes a row with a token of its own.
        #expect(try editor.createMetadata(kind: .tag, name: "Strom") == seed.tag)
        #expect(try editor.createMetadata(kind: .correspondent, name: "Alt") != seed.correspondent)
        let created = try editor.createMetadata(kind: .documentType, name: "Neu")
        try expectUnchanged(before, in: seed, "createMetadata")
        let after = try seed.tokens()
        #expect(try #require(after["DocumentType \(created)"]) != "nil")
    }

    /// A matching rule's save writes the mode and the pattern only.
    @Test func aMatchingRuleSaveLeavesEveryToken() throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let before = try seed.baseline()
        let editor = MatchingRuleEditor(context: ModelContext(seed.container))
        try editor.save(.tag, seed.tag, mode: .any, pattern: "Strom Gas")
        try editor.save(.correspondent, seed.correspondent, mode: .exact, pattern: "Stadtwerke")
        try editor.save(.documentType, seed.type, mode: .regex, pattern: #"Abrechnung\s+\d+"#)
        try expectUnchanged(before, in: seed, "the rule editor")
    }

    /// A rename and a move write `name` and `sortOrder` only, on a view with a token and on one without.
    @Test func renamingAndMovingASavedViewLeavesEveryToken() throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let before = try seed.baseline()
        let editor = SavedViewEditor(context: ModelContext(seed.container))
        #expect(try editor.rename(seed.views[0], to: "Eins, neu") == .saved)
        #expect(try editor.rename(seed.views[2], to: "Drei, neu") == .saved)
        try expectUnchanged(before, in: seed, "rename")
        #expect(try editor.move(seed.views[2], to: 0) == .saved)
        #expect(try editor.move(seed.views[0], to: 2) == .saved)
        try expectUnchanged(before, in: seed, "move")
    }

    /// Trash and restore write `deletedAt` and `modifiedAt` only.
    @Test func trashingAndRestoringLeaveEveryToken() throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let before = try seed.baseline()
        let start = Date(timeIntervalSinceReferenceDate: 810_000_000)
        let trash = DocumentTrash(context: ModelContext(seed.container), now: { start })
        let both: Set<UUID> = [seed.document, seed.legacyDocument]
        #expect(try trash.moveToTrash(both) == both)
        try expectUnchanged(before, in: seed, "moveToTrash")
        #expect(try trash.restore(both) == both)
        try expectUnchanged(before, in: seed, "restore")
    }

    /// The repair's apply: two tags that differ only in case are merged (one becomes a tombstone, the documents are
    /// relinked), and no token of either changes.
    @Test func theRepairsApplyLeavesEveryToken() throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let context = ModelContext(seed.container)
        let twin = DokumentumCore.Tag(name: "strom", createdAt: Date(timeIntervalSince1970: 1_900_000_000))
        context.insert(twin)
        try context.save()
        try seed.store.link(seed.legacyDocument, .tag, twin.instanceID)
        let before = try seed.baseline().merging(["Tag \(twin.instanceID)": twin.tiebreaker?.uuidString ?? "nil"]) {
            $1
        }
        #expect(before.count == 13)

        let report = try RepairRun.perform(
            in: seed.container, now: Date(), hasCompletedImport: true, dedupe: .never, sightings: nil)

        #expect(report.passes.contains { !$0.applied.isEmpty }, "the repair changed something: \(report.passes)")
        try expectUnchanged(before, in: seed, "the repair")
    }

    /// The processing queue's writes: the claim, the text result, the classification (which fills the correspondent,
    /// the type and the tag from rows that exist) and the matching of the rules, in one run.
    @Test func theProcessingQueueAndTheClassificationLeaveEveryToken() async throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let clock = TestClock()
        let pending = try seed.store.insertClassify()
        try seed.store.edit(pending) { document, _ in document.processingStateRaw = "pending" }
        try seed.store.setRule(.tag, seed.otherTag, .any, "Jahresabrechnung")
        let before = try seed.baseline()
        let classifier = StubClassifier()
        let queue = seed.store.classifyingQueue(classifier: classifier, clock: clock)

        let report = await queue.run()

        #expect(report.classified == 1, "\(report)")
        #expect(try seed.store.classified(pending).correspondent == "Stadtwerke Musterstadt GmbH")
        try expectUnchanged(before, in: seed, "the processing queue")
    }

    /// "Apply Matching Rules": links the tag, the correspondent and the type a rule names.
    @Test func aMatchingRunLeavesEveryToken() async throws {
        let seed = try Seed()
        defer { seed.store.remove() }
        let text = try seed.store.insertWithText("Stadtwerke Musterstadt: Ihre Jahresabrechnung Strom")
        try seed.store.setRule(.tag, seed.tag, .any, "Strom")
        try seed.store.setRule(.correspondent, seed.correspondent, .any, "Stadtwerke")
        try seed.store.setRule(.documentType, seed.type, .any, "Jahresabrechnung")
        let before = try seed.tokens()

        let report = try #require(await seed.store.matchingRun().run())

        #expect(report.changed >= 1, "\(report)")
        #expect(try seed.store.matched(text).tags == ["Strom"])
        try expectUnchanged(before, in: seed, "the matching run")
    }
}
