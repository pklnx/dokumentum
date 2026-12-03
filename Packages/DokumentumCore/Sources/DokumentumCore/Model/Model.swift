import DokumentumKit
import Foundation
import SwiftData

// The current schema version's models (`DokumentumMigrationPlan.current`). Features name these, never a
// `DokumentumSchemaV<N>`; a new schema version moves the typealiases.
public typealias Document = DokumentumSchemaV5.Document
public typealias DocumentFile = DokumentumSchemaV5.DocumentFile
public typealias DocumentThumbnail = DokumentumSchemaV5.DocumentThumbnail
public typealias DocumentText = DokumentumSchemaV5.DocumentText
public typealias Tag = DokumentumSchemaV5.Tag
public typealias Correspondent = DokumentumSchemaV5.Correspondent
public typealias DocumentType = DokumentumSchemaV5.DocumentType
public typealias SavedView = DokumentumSchemaV5.SavedView

extension Document {
    /// How the document came into the archive. An unknown stored value (from a newer build) reads as
    /// `.file`, and setting the value it reads as leaves the stored string alone: a fallback is never
    /// written back.
    public var source: DocumentSource {
        get { DocumentSource(storedValue: sourceRaw) }
        set {
            guard newValue != source else { return }
            sourceRaw = newValue.storedValue
        }
    }

    /// Where the text comes from. An unknown stored value reads as `.unknown`; setting `.unknown`, or the
    /// value it already reads as, writes nothing.
    public var textSource: TextSource {
        get { TextSource(storedValue: textSourceRaw) }
        set {
            guard newValue != textSource, let stored = newValue.storedValue else { return }
            textSourceRaw = stored
        }
    }

    /// Where the document is in the processing queue. An unknown stored value reads as `.unknown`;
    /// setting `.unknown`, or the value it already reads as, writes nothing.
    public var processingState: ProcessingState {
        get { ProcessingState(storedValue: processingStateRaw) }
        set {
            guard newValue != processingState, let stored = newValue.storedValue else { return }
            processingStateRaw = stored
        }
    }

    /// The document's deadline (pklnx/dokumentum-legacy#12), or `nil` when it has none. **The read rule:** only the first ten characters of
    /// `deadlineDay` are read, as `yyyy-MM-dd` (`DeadlineDay(storedValue:)`), so a later build may append a time; a
    /// value that does not read as a day reads as no deadline, and reading never writes the stored string back.
    public var deadline: DocumentDeadline? {
        guard let day = DeadlineDay(storedValue: deadlineDay) else { return nil }
        return DocumentDeadline(day: day, label: deadlineLabel, setAt: deadlineSetAt, doneAt: deadlineDoneAt)
    }

    /// The day up to which due-date suggestions are dismissed (pklnx/dokumentum-legacy#12), by the read rule of `deadline`; `nil` for none
    /// or a value it cannot read.
    public var dismissedSuggestionDay: DeadlineDay? {
        DeadlineDay(storedValue: deadlineDismissedDay)
    }

    /// The document's archive serial number (pklnx/dokumentum-legacy#14), or `nil` when it has none. **The read rule:** `0` is none, and a
    /// stored value outside `SerialNumber.range` (from another build) reads as none too; reading never writes the
    /// stored value back (`SerialNumber(storedValue:)`).
    public var serialNumber: SerialNumber? {
        SerialNumber(storedValue: archiveSerialNumber)
    }

    /// `false` for a deleted document, whose properties must not be read (SwiftData traps), while a view
    /// may still hold the reference for a moment.
    public var isAlive: Bool { !isDeleted && modelContext != nil }

    /// Marks a change: every user edit, the trash and restore of the shown copy, and every repair change to the
    /// document calls it. It writes **whole milliseconds** (`CopyDates`), and, for a document with copies, the later
    /// of `now` and `latestCopy` plus 1 ms, so the written copy is the pick (the clock rule, pklnx/dokumentum-legacy#339). `latestCopy` is the
    /// latest `modifiedAt` among **all** copies of this `instanceID`, this row included; `nil` without copies.
    public func touch(_ now: Date = Date(), latestCopy: Date? = nil) {
        modifiedAt = CopyDates.writeDate(now: now, latestCopy: latestCopy)
    }
}

extension Tag {
    /// Not merged away by the repair. Tombstones are hidden from every list and picker.
    public var isLive: Bool { mergedIntoID == nil }

    /// How this record's matching rule compares its pattern (pklnx/dokumentum-legacy#10). An unknown stored value reads as `.unknown`;
    /// setting `.unknown`, or the value it already reads as, writes nothing.
    public var matchMode: MatchMode {
        get { MatchMode(storedValue: matchModeRaw) }
        set {
            guard newValue != matchMode, let stored = newValue.storedValue else { return }
            matchModeRaw = stored
        }
    }
}

extension Correspondent {
    /// Not merged away by the repair. Tombstones are hidden from every list and picker.
    public var isLive: Bool { mergedIntoID == nil }

    /// How this record's matching rule compares its pattern (pklnx/dokumentum-legacy#10). An unknown stored value reads as `.unknown`;
    /// setting `.unknown`, or the value it already reads as, writes nothing.
    public var matchMode: MatchMode {
        get { MatchMode(storedValue: matchModeRaw) }
        set {
            guard newValue != matchMode, let stored = newValue.storedValue else { return }
            matchModeRaw = stored
        }
    }
}

extension DocumentType {
    /// Not merged away by the repair. Tombstones are hidden from every list and picker.
    public var isLive: Bool { mergedIntoID == nil }

    /// How this record's matching rule compares its pattern (pklnx/dokumentum-legacy#10). An unknown stored value reads as `.unknown`;
    /// setting `.unknown`, or the value it already reads as, writes nothing.
    public var matchMode: MatchMode {
        get { MatchMode(storedValue: matchModeRaw) }
        set {
            guard newValue != matchMode, let stored = newValue.storedValue else { return }
            matchModeRaw = stored
        }
    }
}

extension SavedView {
    /// The view's criteria by the read rule of `SavedViewFilter(storedValue:)` (pklnx/dokumentum-legacy#15): `.newer` for a version or a
    /// criterion this build does not know, `.unreadable` for anything else it cannot read. Reading never writes the
    /// stored string back, so a filter set by a newer build stays byte for byte.
    public var savedFilter: SavedViewFilter {
        SavedViewFilter(storedValue: filter)
    }
}
