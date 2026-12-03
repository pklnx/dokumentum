import DokumentumKit
import Foundation
import Testing

struct FallbackTakeoverPlanTests {
    typealias Plan = FallbackTakeoverPlan
    static let old = String(repeating: "a", count: 64)
    static let edited = String(repeating: "b", count: 64)

    static func pick(_ fingerprint: String = old, trash: Bool = false) -> Plan.Pick {
        .init(id: uuid(1), instanceID: uuid(2), fingerprint: fingerprint, isInTrash: trash)
    }

    @Test(arguments: [false, true])
    func eachPickHasOneState(trash: Bool) {
        let source = Self.pick(trash: trash)
        let entry = FallbackTakeoverRecord.Entry(fingerprint: Self.old, kind: .inserted, target: source.instanceID)
        #expect(Plan.classify(source, entry: nil, primary: []) == .pending)
        #expect(Plan.classify(source, entry: entry, primary: []) == .pending, "record alone is no evidence")
        #expect(
            Plan.classify(source, entry: nil, primary: [source])
                == .takenOver(recorded: false, kind: .present, target: source.instanceID))
        #expect(
            Plan.classify(source, entry: entry, primary: [source])
                == .takenOver(recorded: true, kind: .inserted, target: source.instanceID))
        #expect(Plan.classify(Self.pick(Self.edited), entry: entry, primary: [source]) == .changed)
        var other = source
        other.instanceID = uuid(3)
        other.fingerprint = Self.edited
        #expect(Plan.classify(source, entry: nil, primary: [other]) == .changed, "id lookup")
        var fork = source
        fork.instanceID = Plan.forkIdentity(source).documentInstanceID
        fork.id = Plan.forkIdentity(source).documentID
        #expect(
            Plan.classify(source, entry: nil, primary: [fork])
                == .takenOver(recorded: false, kind: .forked, target: fork.instanceID))
        let counts = Plan.Counts([(source, .pending), (source, .changed)])
        #expect(counts.offered == 2)
        #expect(counts.inTrash == (trash ? 2 : 0))
    }

    @Test func aLaterWriteToTheArchiveRowNeverMakesAnEditedFallbackDocumentTakenOver() throws {
        var record = ArchiveFolderTests.document(title: "Before")
        let first = try FallbackFingerprint.hash(.init(document: record, metadata: [], extractedText: nil))
        record.title = "Fallback edit"
        record.modifiedAt += 1
        let fallback = Plan.Pick(
            id: record.id, instanceID: record.instanceID,
            fingerprint: try FallbackFingerprint.hash(.init(document: record, metadata: [], extractedText: nil)))
        record.title = "Archive repair touch"
        record.modifiedAt += 100
        let primary = Plan.Pick(
            id: record.id, instanceID: record.instanceID,
            fingerprint: try FallbackFingerprint.hash(.init(document: record, metadata: [], extractedText: nil)))
        let entry = FallbackTakeoverRecord.Entry(fingerprint: first, kind: .inserted, target: record.instanceID)
        #expect(Plan.classify(fallback, entry: entry, primary: [primary]) == .changed)
    }

    @Test func anEditInTheArchiveAfterTheTakeOverForksNothing() {
        let fallback = Self.pick()
        let entry = FallbackTakeoverRecord.Entry(fingerprint: Self.old, kind: .inserted, target: fallback.instanceID)
        #expect(
            Plan.classify(fallback, entry: entry, primary: [Self.pick(Self.edited)])
                == .takenOver(recorded: true, kind: .inserted, target: fallback.instanceID))
    }

    @Test func aForkedPickCountsAsTakenOver() {
        let fallback = Self.pick()
        let identity = Plan.forkIdentity(fallback)
        let fork = Plan.Pick(id: identity.documentID, instanceID: identity.documentInstanceID, fingerprint: Self.edited)
        let entry = FallbackTakeoverRecord.Entry(fingerprint: Self.old, kind: .forked, target: fork.instanceID)
        for evidence in [nil, entry] {
            let state = Plan.classify(fallback, entry: evidence, primary: [fork])
            #expect(state == .takenOver(recorded: evidence != nil, kind: .forked, target: fork.instanceID))
            let counts = Plan.Counts([(fallback, state)])
            #expect(counts.changed == 0 && counts.takenOver == 1)
        }
    }

    @Test func forkIdentitiesFollowTheContent() {
        let source = Self.pick()
        let first = Plan.forkIdentity(source)
        #expect(first == Plan.forkIdentity(source))
        #expect(first != Plan.forkIdentity(Self.pick(Self.edited)))
        let ids = [
            first.documentID, first.documentInstanceID, first.fileID, first.fileInstanceID, first.textID,
            first.textInstanceID,
        ]
        #expect(Set(ids).count == 6)
        #expect(!ids.contains(source.id) && !ids.contains(source.instanceID))
        for id in ids {
            #expect(id.uuid.6 >> 4 == 8)
            #expect(id.uuid.8 >> 6 == 2)
        }
    }

    @Test func aMatchByIDAloneGetsNoEntry() throws {
        let document = ArchiveFolderTests.document(title: "Equal fields")
        func pick(_ document: ArchiveDocumentRecord) throws -> Plan.Pick {
            .init(
                id: document.id, instanceID: document.instanceID,
                fingerprint: try FallbackFingerprint.hash(.init(document: document, metadata: [], extractedText: nil)))
        }
        let source = try pick(document)
        var other = document
        other.instanceID = UUID()
        #expect(Plan.classify(source, entry: nil, primary: [try pick(other)]) == .changed)
        #expect(
            Plan.classify(source, entry: nil, primary: [source])
                == .takenOver(recorded: false, kind: .present, target: source.instanceID))
    }
}
