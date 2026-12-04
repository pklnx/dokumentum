# Data model

The schema versions, the store, the list query, the trash and its retention, and the CloudKit rules.
The other topics: [index.md](./index.md).

## Data model and sync

The model is `DokumentumSchemaV5` in `Packages/DokumentumCore/Sources/DokumentumCore/Model/`, eight `@Model` classes
that `NSPersistentCloudKitContainer` mirrors to the private database of `iCloud.space.pklnx.Dokumentum` (record types
`CD_<entity>`). V2 (pklnx/dokumentum-legacy#10, part 1a) is V1 plus the matching rule of a tag, correspondent or document type: `matchModeRaw`
(frozen enum `MatchMode`, `""` for no rule) and `matchPattern`, both `String` with the default `""`. V3 (pklnx/dokumentum-legacy#12, part 1) is
V2 plus one deadline per document, five `Document` fields: `deadlineDay` (`String`, `""` for no deadline),
`deadlineLabel` (`String`, `""`), `deadlineSetAt` and `deadlineDoneAt` (`Date?`), and `deadlineDismissedDay` (`String`,
`""`; due-date suggestions are dismissed up to this day). V4 (pklnx/dokumentum-legacy#14 and pklnx/dokumentum-legacy#15, part 1) is V3 plus three `Document` fields,
`notes` (`String`, `""` for none), `isFavorite` (`Bool`, `false`) and `archiveSerialNumber` (`Int`, `0` for none), and
the entity `SavedView` (below). V5 (#32, part 1a, pklnx/dokumentum-legacy#335) is V4 plus the copy-order token `tiebreaker` (`UUID?`, **no
default**) on `Document`, `Tag`, `Correspondent`, `DocumentType` and `SavedView`; the blob models get none, because they
are never compared and a blob follows its document. Each `init` assigns `UUID()`, as it does for `instanceID`; nothing
sets it later, so no edit, repair, processing, trash or matching write touches it, and the archive format does not hold
it (an import makes a new one). A row a V4 build wrote, or that migrated from V4, holds `nil` for good, and Kit's
`CopyOrder` treats it as unordered: a token cannot be backfilled, because two devices would each make their own. **Both
devices need the V5 build before either one creates a record**, or stale `nil` rows make the Export state dumps differ
for good ([sync.md](./sync.md), "Sync lab"). V1 to V4 stay in the code for the migration. Features name the typealiases
in `Model.swift` (`Document`, `Tag`, …), never a schema version. Fields and reasons: [plan.md](./plan.md), section 3.3.

**The dates of a new document** (#32, part 1b-W, pklnx/dokumentum-legacy#339): `Document.init` gives `createdAt`, `modifiedAt` and `documentDate` one
**whole-millisecond** value (`CopyDates.wholeMilliseconds`), and `touch` writes whole milliseconds, so the copy order reads
dates that survive any rounding of the mirroring and "never edited" (`modifiedAt == createdAt`) stays an exact compare on
every device. Blob rows keep the `createdAt` they are given. [sync-repair.md](./sync-repair.md), "Whole milliseconds and the
clock rule", has the reasons.

**A deadline is a day, not a `Date`** (pklnx/dokumentum-legacy#12, T2): ISO 8601 `yyyy-MM-dd`, a calendar day with no time zone (a `Date` at
Berlin midnight reads as the day before in London), which sorts in day order and reads plainly in a dump. Kit's
`DeadlineDay` is the value, `DocumentDeadline` (day, label, `setAt`, `doneAt`) what `Document.deadline` returns.
**The read rule**, frozen like the enums: `Document.deadline` and `Document.dismissedSuggestionDay` read only the first
ten characters of the string (`DeadlineDay(storedValue:)`), so a later build may append a time (`2026-11-27T14:00`)
without a schema change. A value that does not read as a day (`""`, `garbage`, `2026-02-30`) reads as none, and
reading never rewrites it. `DeadlineDay.storedValue` writes exactly ten characters: only the years 1000–9999 are days.
The accessors only read; `DocumentEditor` writes these fields (pklnx/dokumentum-legacy#12, part 2a; see [deadlines.md](./deadlines.md), "Deadlines"), and
nothing automatic (processing, repair, rules, classifier, detection) writes them. `RowState.DocumentRow` holds all
five, so a background writer's whole-row save backs off instead of writing an old deadline back ("Concurrent saves
(I6)" in [sync-repair.md](./sync-repair.md)).

**Notes, favorites and serial numbers** (pklnx/dokumentum-legacy#14, part 1; the UI follows in parts 2 and 3). All three are fields of
`Document`, so they merge per field, last writer wins, like `isInbox`; nothing new is per device.
- **`notes`** is Markdown typed by hand, capped by Kit `NoteLimits` at **2,000 characters** (`String.count`, what the
  user sees) and **8,000 UTF-8 bytes** (`utf8.count`, what bounds the stored size; one grapheme cluster can hold any
  number of combining marks). Part 1 had 10,000 characters and 20,000 bytes; gate G1's re-measure in part 2 lowered
  them (below). Both caps are checked when a note is saved; a longer stored note (another build) is shown
  as it is, never cut or written back. A field, not an entity of its own: a separate note record would bring back the
  blob problems (two devices adding the first note offline make two records for one document). The cost is that every
  list read loads every note (SwiftData reads every column, pklnx/dokumentum-legacy#29); gate G1 measured it (below). A capped note stays
  inline in its record: the mirroring moves a value to its `CD_<attribute>_ckAsset` field only if it would not fit
  within the record's 1 MB (Apple, "Reading CloudKit Records for Core Data").
- **`isFavorite`** is a flag, like `isInbox`.
- **`archiveSerialNumber`** is the number on the paper original, `0` for none. **The read rule:**
  `Document.serialNumber` reads it through Kit `SerialNumber(storedValue:)`: `1…999,999` are numbers, `0` and any value
  outside the range (another build) read as none, and reading never writes the stored value back. It is not unique
  (CloudKit allows no constraint): the editor refuses a number another document of this store has, trashed ones
  included, and a number given out on two devices offline is shown after sync, never rewritten (part 3, "Favorites and
  archive serial numbers" in [library-ui.md](./library-ui.md)). **Only the shown copy holds a number** (pklnx/dokumentum-legacy#339, maintainer,
  2026-11-21): of copies sharing an `instanceID` the pick counts, and a hidden copy's number counts for nothing while that
  copy stays hidden; "Assign Next Number" still reads every row, so a hidden number can only raise the next one. **Risk R3:** offline assignment on both devices can give
  out the same number; it is shown and never rewritten. A trashed document, expired ones included, keeps its number
  reserved until the purge (Q8); after the purge the number can be given out again, which happens when the purged
  document had the highest number.

**Gate G1, the list cost of notes** (pklnx/dokumentum-legacy#14, Revision 1 R1.4, the coordinator's RN1): `ListQueryNotesMeasurement` (Core,
off unless `DOKUMENTUM_MEASURE_LIST_NOTES` names a case; an unknown case fails the run), 5,000 documents in a store on
disk, the build machine, debug `swift test`, the three list reads of a save (the snapshot on the main context, the search
index's metadata, Spotlight's documents), median of 5 rounds after a cold round. Case (0) is the same file at the last
V3 commit, compiled with `-Xswiftc -DG1_V3_BASELINE` (the file's header gives the run). Memory is the `phys_footprint`
delta of the cold round with the three results held; "with copies" also holds two retained copies of every note, the
shape part 2 gives `LibrarySnapshot` and `SearchIndex.metadataFields` (part 1 maps no note). Measured 2026-11-15 on
`main` after pklnx/dokumentum-legacy#240 + V4, three runs per case:

| Case | Per save | Memory, three reads held | Memory, with copies |
|---|---|---|---|
| (0) V3 store, no field (four runs) | 606–646 ms | 15 MB | — (V3 has no notes) |
| (a) V4, every note empty | 637–644 ms | 16 MB | 18 MB |
| (b) 5 % with 500 characters | 637–650 ms | 15–16 MB | 17–18 MB |
| (c) every note at both caps (10,000 "ä", 20,000 bytes; 95 MB of notes) | 1,213–1,225 ms | 26 MB | 239 MB |
| (c) at 2,000 characters and 8,000 bytes, for the record | 893–896 ms | 61 MB | 141 MB (one run's 73 MB is an allocator artifact: freed memory reused) |

The like-for-like cost of the empty column is (0) against (a) without copies: 15 against about 16 MB, and +2 %, +5 %
and −1 % per save. The gates held in part 1: (b) is within 10 % of (a) (at most +1.4 %), (c) is under twice (a)
(1.90–1.92 times), and (c)'s retained figure, 239 MB, is under 250 MB, so part 1 keeps 10,000 characters and 20,000
bytes. **The 250 MB limit applies to the refresh peak** (the coordinator's decision on pklnx/dokumentum-legacy#14 after PR pklnx/dokumentum-legacy#249's review A):
on a save, part 2 builds the new snapshot while the old one and the index's metadata are still held, so a third copy
exists for a moment. A probe of that shape in case (c) gave **460.8 MB** (review A of PR pklnx/dokumentum-legacy#249). So before part 2
merges, G1 (c) is measured again with part 2's real code, in a fresh process that only opens an existing store; if the
refresh peak is above 250 MB, part 2 lowers `NoteLimits` to 2,000 characters and 8,000 bytes (a constant, no
migration: no build writes notes before part 2).

**G1 (c) re-measured with part 2's code** (pklnx/dokumentum-legacy#243, the coordinator's G1 decision): `NotesRefreshMeasurement` (Core, off
unless `DOKUMENTUM_MEASURE_NOTES_REFRESH` is set). One process writes the case's store (`build:<case>`), and a fresh
`swift test` process opens it (`measure:<case>`), so nothing was allocated before its `before` (review B's N3 of PR
pklnx/dokumentum-legacy#249). It holds what the app holds: `StoreLibrarySource.snapshot()`, a `SearchIndexer` built to `.ready`, the Spotlight
pass's read; then one note edit through `DocumentEditor`, the new snapshot while the old one is held, the Spotlight read,
and the indexer's own update. The refresh peak is the lifetime maximum `phys_footprint` (`proc_pid_rusage`) minus the
figure before the store was opened. The build machine, debug `swift test`, 5,000 documents, three fresh processes per case,
2026-11-15:

| Case | After the launch | After one save | Refresh peak |
|---|---|---|---|
| (a) every note empty | 28–29 MB | 41–43 MB | 56–57 MB |
| (c) 10,000 "ä", 20,000 bytes (95 MB of notes) | 274–281 MB | 253–272 MB | **452–460 MB** |
| (c) at 2,000 characters and 8,000 bytes (2,000 four-byte emoji, 38 MB of notes) | 155–156 MB | 206–207 MB | **237–238 MB** |

The peak at 10,000 / 20,000 is above 250 MB (the launch alone holds more than 250 MB: the snapshot and the index's
metadata are two copies, and the index build reads the metadata twice), so **part 2 lowered `NoteLimits` to 2,000
characters and 8,000 bytes**, the fallback fixed before the run. Measured again at those caps the peak is 237–238 MB,
under 250 MB with a margin of about 5 %. The iPhone is not measured.

**Saved views** (pklnx/dokumentum-legacy#15, part 1; the UI is part 4, see [library-ui.md](./library-ui.md), "Saved views in the window"). `SavedView` has `id`, `instanceID`, `createdAt`, `name`
(`""` shows as "Untitled view"), `sortOrder` (`Int`) and `filter` (`String`), and no relationship: the criteria name
tags, correspondents and types by `instanceID` inside `filter`.
- **`filter` is versioned JSON**, Kit `SavedViewCriteria` (the search's text, at most 500 characters and 2,000 UTF-8
  bytes, part 4 after review B6 of pklnx/dokumentum-legacy#249: one grapheme cluster can hold any number of combining marks; and at most 20
  chips: `tag`, `correspondent`, `documentType` with an `id`, `inbox`, `favorites`), written with sorted keys and no
  whitespace: `{"text":"strom","tokens":[{"id":"…","kind":"tag"}],"v":1}`. **The read rule**, the frozen-enum rule for
  a structure: `SavedView.savedFilter` reads it through `SavedViewFilter(storedValue:)` as `.filter`, `.newer` (a
  higher `v`, or a key or chip kind this build does not know, at the top level or in a chip) or `.unreadable` (not JSON,
  a required key missing or of the wrong type, `""`). An unknown key reads as `.newer`, not as ignored, so a newer
  build's narrowing criterion never makes a view show more. Reading never writes, and a rename or a move writes only
  `name` or `sortOrder`, so a newer build's string stays byte for byte. **A later build keeps writing `v: 1` while it
  uses only version-1 criteria**, so older builds can still read its views. **`v` stays an integer in every later
  format:** this build reads a fractional or string `v` (`1.5`, `"2"`) as `.unreadable`, not as `.newer`.
- **The order** (Kit `SavedViewOrder`): by `sortOrder`, then `createdAt` in whole milliseconds, then `instanceID`, the
  same on every device. Milliseconds (part 4, review B2 of pklnx/dokumentum-legacy#249), because the mirroring brings a date back cut to them
  while the creating device keeps the full value; a value within a microsecond below a whole millisecond counts as it.
  A new view gets the highest number plus 1,024; a move gives the moved view the midpoint of its new neighbours and
  writes that one record; when no integer is left between them, every view is renumbered in steps of 1,024 in one save.
  An `Int`, not a `Double`: `scripts/check-cloudkit-schema.py` knows no `double`. A synced number near `Int.max` or
  `Int.min` never traps: an append past `Int.max` takes the highest number (the new view sorts last by `createdAt`),
  and a move past either end renumbers.

**`RowState` and the new fields.** `RowState.DocumentRow` holds `notes`, `isFavorite` and `archiveSerialNumber` **with
no default values** (review B1 of pklnx/dokumentum-legacy#14's plan): a row built field by field before V4 fails to compile instead of
holding `""`, `false` and `0`, which would read as changed on every check (the trash purge's re-check would never purge
such a document). The same holds for `tiebreaker` (V5), which `DocumentRow`, `TagRow` and `MetadataRow` capture: nothing
writes it after the insert, but a whole-row save of the repair writes the column too. `SavedView` is excluded whole in
`RowState.excluded`, its `tiebreaker` included: no background writer reads or writes it.

**One source for the current version.** `DokumentumMigrationPlan.current` (the last of `schemas`) is the version
`ArchiveStore.schema` opens, the model `DebugSchemaInitializer.makeContainer(at:)` creates the CloudKit Development
schema from, and the model `RowStateTests` checks; `DebugSchemaInitializerModelTests` checks that the initializer's
model is `ArchiveStore.schema`'s. A new version therefore needs no edit in those places.

**CloudKit rules.** Every attribute has a default or is optional; every relationship is optional and has an
inverse; nothing is `@Attribute(.unique)`; no delete rule is `deny`; no relationship is ordered. Synced enums
are raw `String`s read through typed accessors with a fallback (`source`, `textSource`, `processingState`,
`matchMode`); a setter never writes a fallback back. The deadline days follow the same rule (`deadline`,
`dismissedSuggestionDay`), and so do the serial number (`serialNumber`) and a saved view's criteria (`savedFilter`).
`SchemaTests` checks the model,
`scripts/check-schema-snapshots.py` the committed snapshots.

**No field is encrypted** (pklnx/dokumentum-legacy#54, item 3; the maintainer's decision of 2026-12-01). No attribute of V1 to V5 sets
`allowsCloudEncryption`, so every field is a plain CloudKit field, and every snapshot attribute reads `encrypted=no`.
Two checks hold this: `scripts/check-schema-snapshots.py` refuses a snapshot attribute with `encrypted=yes`, and
`scripts/check-cloudkit-schema.py` refuses any `ENCRYPTED` field in the exported Development schema before the
Production deploy ([release.md](./release.md), M3). So the archive's records, the text included, have iCloud's
standard data protection: they are end-to-end encrypted only when the account has Advanced Data Protection on. The
PDFs and thumbnails (`pdfData`, `imageData`, external storage) travel as CloudKit assets either way; field encryption
covers record fields, not assets, so without Advanced Data Protection they are not end-to-end encrypted whatever V1
decides. Whether a field is encrypted is part of its CloudKit type and cannot change on a deployed field: encrypting a
field after Production means a new, encrypted attribute in a new version, a one-time pass that copies the data over,
and the old plaintext field kept. An encrypted attribute also needs `check-cloudkit-schema.py` to compare encryption
with the export first; only then may `check-schema-snapshots.py` accept `encrypted=yes`.

**Large data in records of their own.** `Document` holds no large field; its one text field beyond the short scalars is
the capped `notes` (above). The PDF (`DocumentFile`), the thumbnail (`DocumentThumbnail`) and the extracted text
(`DocumentText`) are one each per document, behind to-one cascade relationships. SwiftData on 27 ignores
`propertiesToFetch` (measured on pklnx/dokumentum-legacy#29), so this shape is what keeps lists light. **A document's file and text are created
once, at import**, in the same save as the document, the text with an empty `extractedText`. Later steps write `pdfData`
and `extractedText` in place and never insert a second file or text; processing requires `text != nil`. A second one
that still arises (two devices before syncing) stays unlinked and is counted by the repair, never deleted. **The
thumbnail too is made at import** (pklnx/dokumentum-legacy#6, part 4, T5), in the same save: page 1, crop box and rotation applied, JPEG at
quality 0.7, 480 px on the long side (`Thumbnail`, about 8 KB); a page that cannot be rendered leaves it out and the
import still succeeds. Processing makes one only for a document imported before step 5 that the re-queue pass recorded
(N3, "Thumbnail backfill" in [processing.md](./processing.md)), never for a document imported since, so a device that
has the document before its thumbnail (records arrive in any order) never makes a second one. The text layer does not
change how a page looks, so a thumbnail is never made again.

**The text's type** (pklnx/dokumentum-legacy#54, item 2; the maintainer's decision of 2026-12-01). `DocumentText.extractedText` stays a
`String` in V1 to V5 (`type=string external=no` in every snapshot); case C7 of the two-device protocol's run 1
(the Sync lab build of 2026-11-18; [sync.md](./sync.md), "Results") counts as that decision, so release.md's M1 change and
reset for C7 do not apply. The figures:
- **Size.** The stored text is capped at 500,000 UTF-8 bytes (`ExtractedText.byteLimit`, cut at a page boundary;
  `TextExtractionTests` pins it). The search benchmark's synthetic corpus (`SyntheticCorpus`: 60 % of documents with one
  page, 30 % with 2 to 5, 9 % with 6 to 20, 1 % with 30 to 100, about 2,000 characters a page) has about 37 MB of text
  for 5,000 documents, about 7.4 KB a document ([search.md](./search.md)). The longest, about 100 dense pages, hold
  about 200 to 400 KB; only a longer text is cut.
- **Sync.** A CloudKit record holds at most 1 MB of non-asset fields. A text at the cap plus the record's IDs and dates
  fits inline with about twice that headroom. Above the limit the mirroring moves a value to its
  `CD_extractedText_ckAsset` field: it gives every variable-length attribute, `String` and `Data` alike, such an asset
  field (Apple, "Reading CloudKit Records for Core Data"; `scripts/check-cloudkit-schema.py` expects it). C7 measured
  that path: the Sync lab's **Write large text** in the Sync lab build of 2026-11-18 (`SyncLabActions.writeLargeText`) wrote about 2 MB into
  `extractedText` with no cap, in one save, and the text arrived on the other device after about 2 minutes with no
  failed event. One dump hash, read after case Z, was reported for both devices, so the other device holds what the
  writer stored, and the write had no cap: about 2 MB arrived, which cannot travel inline, so it went through the
  asset field.
- **Why not `Data` with external storage.** It would turn the field `CD_extractedText` from STRING into BYTES, a
  non-additive change: V1 to V5 edited in place with every snapshot (step 6 below), "Reset Development Environment" and
  a clean slate on both devices before the soak, and every reader and writer of the text changed to decode UTF-8
  (processing, matching, search and the key paths of `SearchHistory`, Spotlight, the archive export and import, the
  dedupe, the fallback archive, the Sync lab). For sync it gives nothing the asset field does not already give. Locally
  the list never reads `DocumentText` (`DocumentListQuerySQLTests`), and the readers that need the text read all of it
  either way; external storage would only keep up to 500 KB a row out of the SQLite file.

Lifting the 500,000-byte cap is a separate change without a schema change (pklnx/dokumentum-legacy#31, T13); it would rely on the asset path
C7 exercised.

**The store.** `ArchiveStore` is the one boundary around it. `StoreChoice` decides per launch:

| Launch | Store |
|---|---|
| A test run (`TestEnvironment.isRunningTests`) | in memory, never synced |
| DEBUG build with `-UITestSeed YES` / `-UITestEmptyStore YES` | in memory, with sample data / empty |
| With the CloudKit entitlement (every iOS build; a signed macOS build) | `Application Support/Dokumentum/Dokumentum.store`, mirrored to CloudKit |
| Without it (an unsigned macOS build) | the same file, local only |

If CloudKit cannot open, the same file opens locally; if that fails too, `Dokumentum-local.store` next to it. That
second fallback is for a store that cannot be created or opened (for example a folder that cannot be made, or a failed
migration of a compatible store); it is never used for a refused store (below).

### Room before a save

**Why** (#61): `DocumentFile.pdfData` and `DocumentThumbnail.imageData` use external storage. A save that writes one of
them as an external file (an insert of a file or thumbnail record, or an assignment of either attribute) first writes an
interim file of the blob's size; on a full disk Core Data then raises `NSInternalInconsistencyException` instead of
throwing, and the app ends. Saves that write no external file (the claim, deferral, `failed` and Try again writes, trash,
restore and purge, the repair's relinks, detail edits and autosave, the archive import's metadata and saved-view saves)
throw on a full disk, which their callers handle.

**The sites.** Every save in release code that writes either attribute:

| # | Where | What it writes |
|---|---|---|
| S1 | `DocumentImporter.commit` (every import: picker, ⌘O, drag and drop, share queue, Add File, images, scan, photo cleanup) | a new `DocumentFile` and, if rendered, a `DocumentThumbnail` |
| S2 | `ProcessingQueue.process`, the result write | the text layer (`pdfData`) and/or a backfilled thumbnail ([processing.md](./processing.md)) |
| S3 | `ArchiveImporter.insertGroup` (the backup import and the fallback takeover) | a `DocumentFile` and a `DocumentThumbnail` per inserted document of a group |
| S4 | CloudKit's own import context | `pdfData` and `imageData` of arriving records; no app code runs before its save |

The `#if DEBUG` writers (the Sync lab, the fixture seeder, the UI tests' fallback archive and archive import, the debug
fallback seed) write small synthetic data and are **not checked**. A new writer of either attribute is checked against
this list.

**The rule** (`StoreRoom`, in `Store/StoreRoom.swift`). S1 to S3 reserve their bytes (the PDFs and thumbnails the save
writes) before the save and go ahead only when `free.combined − reserved ≥ bytes + 64 MiB` (`TextLayer.roomMargin`)
and `free.plain − reserved ≥ bytes` (skipped when `plain` cannot be read). The figures come from one resource read,
`TextLayer.volumeFree`, on the store file's folder: `important` (`volumeAvailableCapacityForImportantUsage`), `plain`
(`volumeAvailableCapacity`), `combined` = the larger. The margin covers the inline rows, the WAL growth of one save and
whatever the system needs right then; the plain condition makes sure the file fits without counting purgeable space. A
free space that cannot be read lets the save go on; a store in memory is not checked. A refusal is logged with both
figures, the bytes and the reserved bytes (numbers only).

**Reservations.** A process-wide registry of reserved bytes per store file, behind one lock. `reserve` reads the free
space under the lock and grants only when the bytes fit beside the reservations held on that store, so two saves on
different actors never both pass with the same free space. The save runs while its reservation is held; it is released
when the save returns, saved or not.

**Without room:**
- S1: the import is `.failed(.noRoom)`; nothing is inserted and no hand-off stays. A duplicate needs no room and stays a
  duplicate. The notice and Add File show "… was not imported: there is not enough free storage …", a scan "… was not
  saved: … scan the pages again". A share item stays in the queue ([capture.md](./capture.md)).
- S2: the result is deferred like the stage's own deferral, with a room wait that needs both figures
  ([processing.md](./processing.md), "Room for the layer").
- S3: the import ends `.noRoom` (the takeover too): earlier groups stay, and importing again continues
  ([backup.md](./backup.md)).

**The hand-off** (`ProcessingHandOff.hasRoom`, [processing.md](./processing.md)) uses the same rule with the
reservations of its store: the PDF import's `incoming-` write needs 2 × the PDF + its thumbnail (the hand-off and the
commit's save), the image import's copy fallback, which runs inside the commit's reservation, its own size beyond the
reservations held. It reads the reservations before the free space, so a save that releases its reservation between
the two reads is counted twice, never in neither. So a PDF import that wrote a hand-off passes the commit's check,
unless a writer outside the app took the room in between.

**Known residuals** (not checked, bounded):
- **CloudKit's own saves (S4)** cannot be checked or turned into an error. Every app save now leaves at least 64 MiB
  free, so this change does not make S4 more likely; whether S4 raises on a full disk is not known (it cannot be probed
  without a disk image). One line is in the collected 1.0 device checks.
- **CloudKit's export** may stage an asset file of the blob's size for each new `pdfData` after the import's save,
  outside the margin. Not verified; the same device check covers it.
- **The stage's layer write** does not subtract `StoreRoom` reservations (the stage does not know the store). A
  reservation is held only for one synchronous save, the stage reads the free space again per chunk, its chunk files
  are ordinary files (a full disk throws, `Kept.noRoom`), and the next app save checks again with them on disk. The
  residual is a save that started just before a chunk took its room.
- **Writers outside the app** (other apps, iOS) can take room between the check and the save; the 64 MiB margin covers
  ordinary cases.
- **iOS's purgeable space:** a purge that iOS does not finish in time for the margin.
- **A share item that already has no attempts left** when a run reaches it (a crash during an earlier attempt, or a
  give-back and a move to `Failed/` that both failed) moves to `Failed/` as unreadable: the cause is not recorded.

### Inspecting and taking over the second fallback

**Part 1 of pklnx/dokumentum-legacy#54 item 11** is Core and Kit; **part 2** wires it into the app (the take-over bar,
[library-ui.md](./library-ui.md), "The take-over of the second fallback"); **part 3** releases taken-over documents
from the fallback file ("The release" below), the only delete of the three. `LaunchResult.fallbackURL`
names the launch's own fallback (nil for in-memory and refused launches). `FallbackArchive.inspect` runs off the main
actor, checks compatibility before opening, and returns `none`, `unavailable(reason)` or `holds(Holding)`. An absent
file creates nothing; a refused or unreadable file is left alone. A compatible older file opens locally, through the
lightweight migration plan, exactly as a fallback launch would. Inspection uses fresh contexts with autosave off and
never saves either store. A fallback URL that equals the primary's file (standardized, symlinks resolved) counts as no
fallback (`none`).

`DocumentCopies.picks` chooses each document, including the Trash. Kit's `FallbackTakeoverPlan.classify` decides in
this order: unchanged recorded content with its target present; a content-derived fork present; equal content under
the same instanceID; a different copy under the instanceID or id; no copy. These are respectively taken over
(recorded), taken over (unrecorded), taken over (unrecorded), changed and pending. Only pending and changed are
offered. Dates never establish that edited fallback content was taken over. A later edit in the primary does not
invalidate evidence for unchanged fallback content.

**Fingerprint version 1.** SHA-256 of `dokumentum-fallback-fingerprint 1\n` followed by `ArchiveFormat.encoder()`'s
JSON of `FallbackFingerprint.Content`. It holds every `document.json` field from the exporter's shared builder,
with relationships replaced by normalized names: correspondent and type at their chain end, tags as sorted root-to-end
paths separated by U+001F. The document's relationship fields are null/empty. File and text identities, dates, the
stored PDF's checksum and byte count, and the SHA-256 of UTF-8 text come **only from the pick's own links**, never
from unlinked-blob assignment or another copy. Missing text and empty text differ. Dates use whole archive
milliseconds; `modifiedAt` participates. Thumbnails, claims and copy-order tokens are outside the archive format.
Every waiting fallback PDF is hashed on each inspection, off the main actor, one PDF at a time.
`FallbackFingerprintTests.versionOneIsPinned` pins one fixed content's exact hash (N1 of the review of pklnx/dokumentum-legacy#430): a new
`document.json` field, an encoder option or a change of the prefix, the names or the text hash fails it, and needs
version 2, since every recorded entry would stop matching.

**The take-over record.** `Dokumentum-local.takeover.json`, beside the fallback, is sorted-key JSON with `format: 1`,
both files' `NSStoreUUID`s, and entries keyed by fallback instanceID: fingerprint, kind (`inserted`, `forked`, `present`),
target instanceID, nullable `firstExportLaunch` and nullable `firstExportAccount` (the CloudKit user the mark was set
under; added by the amendment for N2 of the review of pklnx/dokumentum-legacy#438, so a record written before it decodes with `null`). Missing, damaged, wrong-version and foreign-store records carry
no evidence. Inspection replaces damaged/foreign records and records only the fork-present and equal-content rows;
an id-only match with another instanceID is changed and gets no entry. Without both store identifiers, nothing is
recorded. Unreadable evidence, and evidence whose write failed, is unavailable for the session: no write or
take-over, and the app shows no notice in that session (part 2's `FallbackTakeoverModel`).

`FallbackTakeoverRecordStore` is the only file owner. Its initializer is internal; the app's take-over model creates one
per session through `FallbackArchive.makeRecordStore` (`FallbackTakeoverModel.live`, part 2), and no other app code
does, and shares it with every inspection and take-over. Its actor methods are synchronous,
with **no await between read and write**, and use `Data.write(options: .atomic)` for the first write and replacements.
Tests refuse live paths before reading/writing; the writer's injected stand-in live folder and spy make even the
guard's counter-proof safe. Only a take-over run or an inspection creates or replaces the record (`addEntries`,
`replaceInvalid`); `markFirstExport` and `removeEntry` change a **valid** record only and refuse a missing, damaged,
foreign or unavailable one (`NotValid`) without writing (N6 of the review of pklnx/dokumentum-legacy#430). After each successful write the
owner logs the entries that write set (`FallbackExportObservations.entriesWritten`), for the release gate's order.
The inspection's re-observation leaves an equal entry and its export mark alone; the take-over's `afterSave` writes
new evidence for the rows its save really inserted, so its entry always replaces the stored one with the export mark
cleared and is logged as written, also when it equals the stored one (B1 of the review of pklnx/dokumentum-legacy#438: a row inserted again
after the earlier one left the archive needs new exports).

The take-over reuses export and import, behind two Core gate reads, with content-derived UUIDv8 fork identities for
changed picks (six roles, SHA-256 of source instanceID, fingerprint and role). It keeps whole committed groups, and
records only IDs the importer's `afterSave(Step, inserted:)` says that save inserted, after rechecking the source
fingerprint. A record write failure ends the run before the next group. The temporary export is removed on every
end. The import's normal metadata mapping, saved-view rewrite, row-state guard, claims and followers apply.

**Extra-copy residuals, never data loss:** a missing/damaged record after the primary was processed, repaired or
edited can make a later take-over fork it; a record write that fails during a run leaves at most one committed group
without evidence and can have the same effect. Two fingerprint cases also produce extra copies: an unlinked PDF/text
that export assigns and import links compares differently without a covering entry; and a metadata rename in a later
fallback launch changes every referencing document's fingerprint. A kill between save and evidence is recovered by
the next equal-content inspection, unless one of those differences intervenes.

**The release** (part 3; `Store/FallbackRelease.swift`, Kit's `FallbackReleaseGate`). It deletes rows of **the
fallback file only**, one document at a time; nothing in the main archive is ever deleted, and the fallback file itself
is never deleted (Q2). An empty fallback means **no `Document` rows**: the unlinked files and texts the exporter
assigned stay (N6 of the plan review), and so do tags, correspondents, types and saved views.
- **The gate**, over observations, never dates. A local archive (choice `.local`, opened `.local`): at once. A
  CloudKit archive: an export of the archive's own store (`CloudSyncEvent.storeIdentifier`) whose *start* this
  process observed after the entry was written and whose end succeeded marks the entry's `firstExportLaunch` with
  this launch; another such export in a later launch releases. **A later launch is another record owner**: the app
  creates its one owner per process through `FallbackArchive.makeRecordStore`, whose launch is the process's
  (`FallbackExportObservations.processLaunch`), so two owners of one process would still share a launch (N3 of the
  second review of pklnx/dokumentum-legacy#438). An export's end closes its start, so a successful end after a failed end of the same
  identifier counts for nothing. An entry this process did not write counts as written
  before every export it observes (an earlier launch wrote it). The app feeds the events in on the notification's
  posting thread (`CloudSyncEvents.observe`), so the log's order is the order of the notifications. No account or
  iCloud off: no export, so nothing is released. **Both exports count for one iCloud account only** (the amendment
  for N2 of the review of pklnx/dokumentum-legacy#438; the store identifier stays when the account changes): each pass reads the current
  account (the CloudKit user of the sync monitor's latest applied answer, `currentUserRecordID`, while the account is
  available; never an earlier answer's user, D2 of the delta review of pklnx/dokumentum-legacy#438) and marks with it
  (`firstExportAccount`). While it is not known, nothing is marked or released. A mark of another account, or a mark
  without one (written before the amendment), is never released on: the pass clears it (`restartGate`), logs the
  entry as written now, and the gate starts over under the current account. An export observed before the process
  first saw another account than before (`accountChanged` in the log) counts for nothing. The UI-test fixture's launch (`allowsRelease == false`) never
  releases, and neither does a test run, which gets no model.
- **The step**, inside the record owner (`FallbackTakeoverRecordStore.release`), synchronous, nothing awaited: the
  record read again (valid, with the entry), the gate asked again, both files' store identifiers checked against
  the record's, the fallback pick read in a fresh context and its fingerprint computed, the archive's rows of the
  entry's target read in another fresh context (never saved); only on `FallbackTakeoverPlan`'s first row (fingerprint
  equal to the entry's, the target present) are all fallback rows of the pick's `instanceID` deleted (the linked file,
  text and thumbnail by the cascade) and the fallback context saved; then the entry is removed. The step fingerprints
  the chosen copy (`DocumentCopies.pick`) only and deletes **every** row of that `instanceID`; a local fallback
  normally holds one row per `instanceID`, and further rows are older copies of the same document (N4 of the review of
  pklnx/dokumentum-legacy#438). A pending, changed or unrecorded pick, one edited after the inspection, and one whose archive row has gone are
  kept. Before its steps the pass drops the entries without a fallback row (a kill between the save and the entry's
  removal leaves one) and the entries whose target has no row in the archive: such a document reads as pending again.
- **The binding to the archive's rows** (B1 of the second review of pklnx/dokumentum-legacy#438). An entry is bound to the archive's rows of
  its target as stored (`targetRows`: each row's `persistentModelID` in its encoded form, sorted), set where the entry
  is written (the take-over's `afterSave`, the inspection's step 4). A store never gives an identifier twice, so a
  target deleted and inserted again (a backup import, a take-over that died before its entry write, sync bringing it
  back), also with no pass in between or inside a running export, has other rows. Each pass binds every entry to the
  rows its target has now (`rebind`): rows that differ, or an entry without rows (written before the binding), clear
  the export marks and count as written now, so only exports observed after that count. The step compares the rows it
  reads with the entry's again, in the same fresh context, and keeps the document when they differ. The encoded
  identifier (`x-coredata://<store UUID>/Document/p<n>` inside the system's encoding) was measured to be the same
  string after the store file was opened again in another container, and different for a row inserted again; a change
  of its encoding by the system, or a migration that renumbered rows, would only make the rows differ, which restarts
  the gate and never releases. A row that sync brings back is restarted too, which only delays.
- **When:** after every inspection and take-over run, and after every successful export of the archive's store the
  app observes; passes never overlap each other, an inspection or a run.
- **Residuals, all toward keeping data:** a taken-over document deleted in the archive before its release (emptied
  from the Trash, purged by the trash purge, a dedupe loser of its `instanceID`, removed by an account change) reads
  as pending and is offered again; taken over again, it lands where it was (the Trash for a trashed one). Without an
  iCloud account the release never comes, so such a document is offered again on every launch until iCloud is back.
  A dedupe loser of two imported copies that **share an `id`** comes back as **changed** (the archive holds its `id`
  under the other copy's `instanceID`) and a new take-over forks it under a new `id`: an extra copy that stays, never
  a loss (N3 of the review of pklnx/dokumentum-legacy#430; `FallbackReleaseTests` R8). The documents stay in both files while the gate
  waits. Whether two observed exports cover a take-over that the mirroring exports in several batches is device
  check 3's measurement (#41). A tag, correspondent or type of a document can be lost in one narrow case: when the
  archive's record it maps to is deleted between the import's mapping and its save, the importer inserts the document
  without that link (`ArchiveImporter`, `dropped`), the entry still records the fallback's fingerprint, and the
  release deletes the fallback's copy. Only that assignment is lost; the document, its file and text are in the
  archive, and the tag, correspondent or type itself stays in the fallback (N3 of the review of pklnx/dokumentum-legacy#438). A target that
  leaves the archive (the entry is dropped) and comes back **edited** on another device makes the fallback's
  unchanged copy read as changed, so a later take-over forks it: an extra copy, never a loss (D1 of the delta review
  of pklnx/dokumentum-legacy#438). One case defeats the binding to the archive's rows: the archive's store file **alone** is put back to an
  older state with the same `NSStoreUUID` (a file-level restore of that one file, while the fallback and its record
  stay), and a later insert of the target happens to get the primary key of the row the entry was bound to; the entry
  then names the new row and an old mark could cover it. No app path does this, and a device restore brings the
  record back together with the store (D-N3 of the second delta review of pklnx/dokumentum-legacy#438).
- **Debug aids** for the device checks: `-DebugSeedFallbackArchive <n>` (and `-DebugSeedFallbackPDFMegabytes <m>`)
  writes `n` synthetic documents into the launch's own fallback, only when it is absent or holds none, never in a test
  run or on a `-UITest*` launch; the Sync lab's line "Fallback" ([sync.md](./sync.md), "This device").

**The downgrade guard** (pklnx/dokumentum-legacy#54, item 1). Before a store file is opened, `StoreCompatibility.check` reads its metadata and
compares the model with every version in `DokumentumMigrationPlan.schemas`. The verdict is `absent` (the file is empty, or its
name is missing inside a folder that exists: a first launch), `compatible(isCurrent:)`, `tooNew` (matches no known version and carries a version identifier
above the current one), `incompatible` (matches no known version) or `unreadable` (the file exists and is not empty, but
its metadata cannot be read: a mode-000 file, junk; or the path cannot be stat'ed, or a directory or a link sits at the store
path, or a link in the folder path is broken). The last three are refused: `ArchiveStore.open` throws
`StoreRefused`, and `makeContainer` returns `.refused` at once, for the CloudKit, the local and the fallback step alike,
so no migration, no empty store and no fallback store ever follows. The app then shows the refused screen (PR B of pklnx/dokumentum-legacy#54)
on a throwaway store: `openAtLaunch` returns a `LaunchResult` whose choice is `ArchiveStore.refusedLaunchChoice`,
`.inMemory(seed: false)` (an empty store in memory, no sample documents), and which names the refusal and the refused
file (`LaunchRefusal`: the reason, and the archive's or the second fallback's file, for "Try Again" only; never logged).
`DokumentumApp.openStore` is the one place that reads the requested choice (`ArchiveStore.currentChoice()`); `init` gets the
effective one only, so no later use of the requested choice compiles.
- **What a refusal switches off.** By choice, because the effective choice is in memory: the repair, the trash purge, the
  processing queue and its background tasks, the reminder reconcile (the system's notification centre is never created),
  Spotlight, sync, and the settings suite (the in-memory one). By flag (`LaunchStore.allowsExternalWork`), because the
  in-memory choice alone would leave them on:
  - **the backup import gate is closed on purpose** (`ArchiveImportGate.decide` is `.open` for an in-memory store; a backup
    restored into the throwaway store would be lost);
  - the share queue is not imported (`ShareQueueImporter.forApp` is `nil`; the extension keeps queueing, and the queue is
    imported after the update);
  - every App Intent throws `IntentServicesError.storeRefused` before it touches anything (`IntentServices.require`);
  - the Sync lab runs nothing and shows `Store refused: <reason>`; "Add Sample Documents" does nothing.
  By branch: the library window's root (`LibraryRootView`) and the Mac's Settings window show the refused screen, not the
  library or the panes, so no import, export, scan or drop target exists, and the menu commands that read a library
  window's focused values stay disabled. A pending background-processing task that launches a refused app finds a handler
  that completes it at once (`BackgroundProcessing.registerIdle`).
- **The screen** (`StoreRefusedView`): `tooNew` ("Dokumentum needs an update") and `incompatible` have no button, since
  waiting does not change the file. `unreadable` has "Try Again", which checks the refused file again: still unreadable, **or
  `absent`**, keeps the refusal ("Your archive still can't be read."; `absent` after an `unreadable` refusal means the file is
  gone, and opening on that could make an empty store next to one that is still there);
  another refusal shows that reason; a readable store (current or older) shows "Your archive can be opened now" with one
  button, "Close Dokumentum" on the iPhone and "Quit Dokumentum" on the Mac. Nothing ends by itself in the foreground; the
  next launch opens the store.
- **The `unreadable` rule on the iPhone.** A launch refused as `unreadable` while protected data is unavailable (the device
  is locked, in practice a background launch before the first unlock after a restart) exits at once with status 0
  (`RefusedLaunchExit`, decided by `LaunchRefusalPolicy.endsAtOnce`), at `UIApplication.didFinishLaunchingNotification`: in
  `App.init` the application state reads `.active` and `UIApplication.shared` is nil, and at the notification a foreground
  launch reads `.background` too, so protected data tells the launches apart, the state does not. Only `init` runs before the
  exit, on the throwaway store with everything above off. `tooNew` and `incompatible` never exit. The log line
  `Refused launch: <reason>, protected data <yes|no>, <exiting|screen>` is written for every refused iOS launch. The Mac has
  no exit. **`AddFileIntent` and `FindDocumentsIntent` run in the background: before the first unlock a refused launch ends
  with the exit, not with the intent's error.** Not measured: that the notification is posted for a background launch, and
  the value of protected data there (#41's device check).
- `absent` is decided by `lstat` of the store, never by `fileExists` and never by the metadata error code (the read of an
  existing store with mode 000 fails with 260, the same code as a missing file). `absent` is ENOENT under a real folder, or a
  0-byte file. Every other stat error is `unreadable(NSPOSIXErrorDomain <errno>)`: 13 (a folder that cannot be searched), 20
  (a parent that is a file), 62 (a link loop), 63 (a name that is too long), 5 (an I/O error), 1 (not permitted). A
  directory or any link at the store path, dangling or not, is `unreadable(notAFile)`; a link is never followed or opened. After ENOENT the check goes up to the
  nearest existing ancestor: a folder, or a link to one, is `absent`; a link that does not resolve (a gone volume) is
  `unreadable(brokenLink)`. errno is read inside the closure of the stat call. A dangling link at the store path used to read
  as `absent`: the open failed and the second fallback opened an empty store beside it (pklnx/dokumentum-legacy#352). `-wal` and `-shm` are not
  stat'ed; a faulty one beside an existing store fails the metadata read, which is `unreadable`. **Known limit:** any
  existing folder is trusted, so an empty mount point reached through a valid folder link, or a gone volume with no link in
  its path, reads as `absent`; neither can happen in the app's container.
- The check never adds the store to a coordinator, so it cannot migrate. It writes the file's `-shm` (and creates `-wal`
  and `-shm` if missing), never the store or a live `-wal`. A refused store stays byte-identical, a live `-wal`
  included; the open that a guard-less build would try checkpoints a live `-wal` (the store's bytes change, its content
  does not). Without the guard, only a checkpointed store stays byte-identical.
- `ArchiveStore.open` throws `SwiftDataError` for a newer store without the guard (Core Data logs 134504, "Cannot use
  staged migration with an unknown model version"); with a plan without stages SwiftData would rewrite the store to the
  older model instead. That is why a version is added to `schemas`, never removed.
- There is no read-only mode: the open fails with 134504 with stages and 134110 without.
- A development store written before an in-place change of a version (Production freezes a version, below) matches no
  version any more and is refused as `incompatible`: it needs the clean slate ([release.md](./release.md)).
- The guard protects only builds that contain it: an older build still opens, and may damage, a newer store.
- Every launch that opens a store on disk logs `Store check: <verdict>` (public, no path) once, and `Fallback store
  check: <verdict>` if it reaches the fallback; a refusal also logs `Store refused: <reason>, prewarm <yes|no>`
  (whether `ActivePrewarm` is `1`: iOS may prewarm an app before the first unlock), and on the iPhone `Refused launch:
  <reason>, protected data …`. **A refused launch is not a crash any more**: on a development device the app shows
  the refused screen, and the log names the cause. `tooNew` means the device ran a newer build before: install a newer
  build, or do the clean slate. `incompatible` means a clean slate (nothing in the file is lost by the guard itself).
  `unreadable`: tap "Try Again"; if the store reads, close the app and open it again; only if it stays `unreadable` is it a
  clean slate. The device is unlocked when the screen shows (a locked background launch exits at once), so the old advice
  "unlock and launch again" is gone. In the soak log a visible refused screen counts as a defect of the build under test,
  with the verdict next to it; a background `unreadable` exit leaves no crash report.
- Tests: `RefusedLaunchTests` (the effective choice, the deciders it switches off, the launch store's flags and the
  background rule), `StoreRefusedModelTests`, `StoreRefusedTextTests`, `LaunchOpeningTests` (the launch helper on the real
  argument handling and gate), `RefusedLaunchIntentTests`, `RefusedLaunchExitTests` (iOS) and the UI test
  `StoreRefusedSmokeTests` (`ui-tests.md`); `StoreDowngradeGuardTests` (future stores are written with Core Data from a copy of the current model: an
  extra attribute or entity, with and without the version identifier `99.0.0`, checkpointed and with a live `-wal`;
  junk and mode-000 stores are refused as `unreadable` through `open` and `makeContainer`, with no fallback file and
  the file's hash unchanged; stat errors, links at the store path and broken folder links, pklnx/dokumentum-legacy#352).

The store is in the app's own container, never in the app group. UI tests pass the launch arguments as
`-key value` pairs: a bare flag swallows the next argument. Tests get containers from
`DokumentumCoreTestSupport` (`TestSupport.makeContainer()`, `makeContainerOnDisk()`), which keeps them alive
until the end of the run.

**The live-path guard (pklnx/dokumentum-legacy#54, item 8).** It keeps tests from opening or creating a store where the user's archive lives.
- **Where it acts.** `ArchiveStore.refuseLiveStorePath(url, isRunningTests:)` throws `LiveStorePathRefused` when
  `isRunningTests && isLiveStorePath(url)`. It runs first in `ArchiveStore.open` and first in `StoreCompatibility.check`,
  so `makeContainer` reaches it through its default opener and check; a test that injects its own opener is
  responsible itself. Outside test runs nothing changes. `isLiveStorePath` has one more caller, the share queue's
  `ShareQueueImporter.queue`, behind `TestEnvironment.isIsolated &&`; DEBUG UI-test launches evaluate it there. The real
  group container is matched by its written path and returns before the physical resolution.
- **What is live.** Anything inside `<Application Support>/Dokumentum` (store, fallback, `-wal`, `-shm`,
  `.Dokumentum_SUPPORT`), any path with a `Group Containers` component or containing `/Shared/AppGroup/`, and any path
  containing `group.space.pklnx.dokumentum`. Case is ignored: the data volume may ignore it, and ignoring it can only
  over-refuse.
- **Two forms.** The path is judged as written (standardized), then as the file system reaches it
  (`LiveStorePath.physicalPath`), against both forms of the live folder. The physical form resolves the **raw** path, not
  the standardized one, which has already lost a link in front of a `..`.
- **Links.** The physical form walks the ancestors from the full path upwards; the first prefix `realpath` resolves is the
  base, and the missing parts are added back. A prefix that `realpath` cannot resolve and that is a link is followed
  through its text (`readlink`) for every error except ELOOP: a link whose target cannot be resolved (a folder that cannot
  be searched, the sandbox) is judged by where it points, not by its own name. At most 32 links; `/System/Volumes/Data` is
  dropped from the base.
- **Failing closed.** A path that cannot be resolved with certainty is live: `..` or `.` after a name that does not exist,
  more than 32 links, a link that cannot be read. A live folder that cannot be resolved is compared by its written form
  only, so it never makes every path live.
- **Known limits.** A hard link to a live file (it needs a write in the live folder first), a mount (needs root), and a
  link changed between the guard and the open (the test controls that).
- **Direct opens.** A test that opens a store without `ArchiveStore.open` uses `TestSupport.addTestStore(to:at:)` (Core Data)
  or `TestSupport.openTestContainer(for:migrationPlan:at:)` (SwiftData), which refuse a live path first. So does the
  refused-store fixture writer (`UITestRefusedStore.write(reason:in:)`, in every run). `scripts/check-project.py` fails any
  other Swift file that opens or touches a store file directly (`STORE_OPEN_FILES`, see [checks.md](./checks.md)). Tests:
  `ArchiveStoreLocationTests`, and `LaunchOpeningTests` for the fixture.

**The list query.** `DocumentListQuery` is the only list fetch of documents and returns `DocumentSummary`
values (inbox, all, trash). `DocumentListQuerySQLTests` records the SQL of the fetch with `SQLLog` and fails if
a statement names `ZDOCUMENTTEXT`, `ZDOCUMENTFILE` or `ZDOCUMENTTHUMBNAIL`. Core Data's SQL can be read only
under `swift test` (in the `xctest` runner of `xcodebuild` it logs none, measured on pklnx/dokumentum-legacy#29), so that test runs
in `swift test --package-path Packages/DokumentumCore` and is skipped in Xcode. Core Data reads the SQL
setting once per process, when the first persistent container or store is created, even a container that never
loads a store (pklnx/dokumentum-legacy#275). Rule: a test that creates any Core Data container calls `SQLLog.enable()` first (the
container helpers do). A container created before it leaves the log off for the whole process; the first
`SQLLog.Recording` of a process therefore records a canary fetch and throws `RecordingError.logOff` if nothing
was logged, instead of every recording being empty. Only `logOff` is remembered for the process; any other error
of the canary fails that one recording, and the next checks again. With the log on, every test's store logs its
SQL, and late in a run the process's log holds about 130 000 entries. A read of the log returns all of them,
whatever start position, date or thread it asks for, and takes 5–6 s; a `SQLLog.Recording` therefore runs in
an `os_activity` of its own and reads only that activity's entries, which the log filters itself (about 1 s a
read). It still keeps only its own thread's statements: work it dispatches to a queue carries the activity, and
the thread check keeps that out. One recording per thread at a
time: a second `Recording()` while one runs on the same thread throws, and so does the first one's `statements()`
(pklnx/dokumentum-legacy#221, `SQLLogTests`).

**The trash and its retention.** `DocumentTrash` (DokumentumCore) and the automatic purge (`TrashPurger`, pklnx/dokumentum-legacy#16 part 1b,
below) are the only code outside DEBUG tools that deletes a `Document` (pklnx/dokumentum-legacy#3, part 4). What moving to the trash and
restoring change, the expiry, the restore cutoff, the importer's rule (Q8), Empty Trash and its window (B4), and what
goes with a deleted document, also across devices, are in [sync.md](./sync.md), "The trash and its retention" (moved
there with pklnx/dokumentum-legacy#31, part 2, as pklnx/dokumentum-legacy#16's plan says). The purge itself follows here.

**The automatic purge** (pklnx/dokumentum-legacy#16, part 1b, pklnx/dokumentum-legacy#237; plan §1 and §2). `TrashPurger` (DokumentumCore `Trash/`) deletes expired
documents with their linked file, thumbnail and text, off the main actor, like the repair (I6):
- **Purge time:** `max(deletedAt, firstSeen) + 30 days + 7 days` (37 × 24 h) by this device's clock
  (`TrashRetention.purgeTime`). `firstSeen` is this device's **sighting** (`TrashSightings`, the pattern of
  `ClaimSightings`): when it first saw the document in the trash with this `deletedAt`, in its own `UserDefaults`,
  never synced, keyed by `instanceID` and `deletedAt`, a sighting in the future moved to now, and pruned once the
  document is gone or no longer trashed with that `deletedAt`. So a `deletedAt` that a slow clock wrote never purges
  early, and a fresh install purges old trash later than the other device, never earlier. The sightings are kept per
  device, not per store: each run replaces them with the rows of the store it read, so switching between a local and a
  CloudKit store between launches drops the other store's sightings, and that store's trash starts its 37 days again
  at its next sighting. This only delays a purge, never brings one forward.
- **A run** (`TrashPurge.perform`): it reads the trashed documents' rows once (no blob table, `TrashPurgeSQLTests`),
  each with its `persistentModelID`, and plans with Kit's `TrashPurgeRules`. For each batch of at most 50 due rows, in
  one synchronous step with nothing awaited, it fetches each row **by its `persistentModelID`** in a fresh context,
  captures its whole `RowState.DocumentRow` and compares it with the plan's read; a row that changed in any field
  (restored, trashed again, edited, touched by the repair) is skipped in this run, and one that is gone (Empty Trash,
  the other device's purge) too. It deletes exactly the unchanged objects and saves once per batch. A failed save rolls
  its batch back, keeps the sightings and logs the code; the next run retries. A second run finds nothing due and saves
  nothing. The log holds counts only.
- **Copies sharing an `instanceID`** are planned, re-checked and deleted each by its own `persistentModelID`, never
  through `RowState.read` (which keeps the pick, `DocumentCopies`, pklnx/dokumentum-legacy#339) and never by `instanceID`: a live pick never hides
  a trashed younger copy, and a due copy never takes a younger one that is not due. After a copy is purged, every reader
  switches to the remaining copy **by the pick** (`CopyOrder.pick`, pklnx/dokumentum-legacy#344), so the document can reappear in its list or in
  the Trash, and Add File then returns it (delta review N5 of pklnx/dokumentum-legacy#240). That is correct. **Mixed trash** (maintainer,
  2026-11-21): a document trashed on one device before the other copy arrived has a trashed pick that hides the live copy
  (the list collapses the union of the live and the trashed rows to the pick, so it shows one row, in the Trash). When the
  purge deletes the trashed pick, or **Empty Trash deletes it at once**, the live copy is the pick and the document is back
  in the library. **Between the expiry and the purge the document is shown nowhere**: `LibraryModel.reload` drops an
  expired trashed row after the collapse, and the live copy stays hidden until the purge deletes the pick; then it
  returns. Nothing is lost; the alternative would delete a live copy, which neither the purge nor Empty Trash does.
  `CopyTrashTests` pins the store side for both, `CopyListTests` and `LibraryTrashTests` the list side (pklnx/dokumentum-legacy#344). Trash and
  restore touch only the pick ([sync-repair.md](./sync-repair.md)).
- **Purge mode** (`TrashPurgeMode.decide`, once per launch, from the choice and the opened store together, B1):

  | Launch | Mode |
  |---|---|
  | a test run, every in-memory store, every `-UITest*` launch (`-UITestLocalStore` on disk included) | no scheduler |
  | choice `.local` (no CloudKit entitlement), opened `local` or `local fallback` | purge, no gate |
  | choice `.cloudKit`, opened `CloudKit` | purge with the import gate |
  | choice `.cloudKit`, opened `local` or `local fallback` (the synced file without the mirroring) | never purge; sightings only |
  | choice `.local`, opened `CloudKit` (cannot happen: a local choice never opens the mirroring) | never purge |

- **The import gate** (CloudKit, N2): a document is deleted only if the last successful CloudKit import **of this
  store** in this app session started at least one hour after its purge time. `CloudSyncEvent` and `CloudImportEvent`
  carry the event's `started` and `storeIdentifier`, and `TrashPurgeScheduler` counts only events whose identifier is
  its own store's: `ArchiveStore.storeIdentifier(of:)`, the store file's `NSStoreUUIDKey` from
  `NSPersistentStoreCoordinator.metadataForPersistentStore`, read once the container opened (delta plan review item 3).
  `StoreIdentifierTests` checks that value against the store's own `NSPersistentStoreRemoteChange` and its persistent
  history; a wrong one would keep the gate shut forever, and pklnx/dokumentum-legacy#155's T-D (b) checks it on the device. Another container
  in the process (the Debug `DebugSchemaInitializer`) never opens the gate. The repair counts the same way (pklnx/dokumentum-legacy#248):
  `RepairScheduler` follows only imports of its own store's identifier, so that other container never sets the flag
  the revive rule needs, and without an identifier (the metadata read failed on a mirrored store the container holds
  open — unreachable in practice; the purge accepts the same for its gate) no import counts, so the revive rule waits
  and the import-end restart of the shared observer is gone for that store: the remote change, a local save, an
  activation or the next launch still refresh. With no such import, nothing is deleted.
  An import start later than the run's clock does not count (`TrashPurgeRules.plan`), and the scheduler drops it at
  its next run, so an import recorded while the clock ran fast never opens the gate once the clock is corrected: the
  gate waits for a fresh import that started after the purge time.
- **Triggers** (`TrashPurgeScheduler`, wired in `DokumentumApp` next to the repair): launch, debounced store changes, the
  end of each import of its own store, a scene becoming active, and one wake timer at the next purge time (injected sleep
  and clock). On a CloudKit store the wake cannot purge, since the gate needs a later import: it only updates the
  sightings, and the purge follows the next import's end (N8). A Mac that stays open while nothing changes sees no
  import and purges at its next launch or import. One run at a time; a request during a run queues exactly one more.
  No iOS background task.
- **Why the grace:** a purge is a record deletion, and a restore that reaches the server after it cannot be merged with
  it (pklnx/dokumentum-legacy#155's C4 and T-C measure what happens then). The design keeps the two apart: no device restores after expiry (the
  cutoff in Core), and no device purges before expiry + 7 days by its own clock, a CloudKit store only after a later
  import. So a restore made on the other device while offline is safe if it syncs within 7 days minus the clock
  difference of the two devices, minus at most the daylight-saving hour: expiry by the local day can come up to about
  one hour after `deletedAt + 30 × 24 h` (review A of pklnx/dokumentum-legacy#246, probe P1b over every time zone) (`TrashTwoDeviceSimulationTests`, `TrashTwoStoreTests`).
- **Residuals** (documented, not guarded):
  - a restore made on a device that stays offline after the document's expiry for longer than the grace minus the
    clock difference, and an edit on a device that has not synced for more than 37 days: CloudKit decides the outcome
    (C4, T-C): the document is lost, or comes back without its file;
  - a clock difference between the devices larger than 7 days defeats the other device's cutoff: a late offline
    restore is purged (pinned by the simulation's case (e));
  - a forward jump of the purging device's clock passes `deletedAt + 37` and `firstSeen + 37` at once, and the gate
    compares by the same clock, so the trash can be purged early; nothing in the app sees the true time without a
    server;
  - **the window in one store** (B4, probes P1 and P6): a save of another context that commits between a batch's
    re-check and its save is lost in that row, and the document is deleted (`TrashPurgeRaceTests` pins it). In the purge
    that save can only be an import newer than the gate's, so it was exported after an import that started an hour
    after the purge time (a restore in it was made after the cutoff, or exported outside the grace); a local restore,
    which the cutoff refuses; or a repair `touch()`, harmless on a document being deleted. The window is milliseconds.
  - an older build on the other device (before part 1a) neither hides nor refuses expired documents: a restore there is
    safe if it syncs within the grace.
- **Debug only:** `-TrashRetentionMinutes <n>` (`TrashRetentionArgument`) replaces the 30 days by `n` minutes for
  pklnx/dokumentum-legacy#155's case T-D: a document expires `n` minutes after its move (the library, the restore cutoff and the importer all
  read it), the grace is `n` minutes and the gate's margin `n` minutes, so the purge time is `2n` minutes after the
  later of the move and the sighting, and a CloudKit store needs an import that started `3n` minutes after the move.
  The library hides an expired document at its next read (the day change does not fire for minutes). Release builds
  do not contain it and always use 30 days.

**Adding schema version N** (only with a real model change: identical versions have the same checksum):
1. Copy the models into `DokumentumSchemaV<N>` (version `N.0.0`) and change them additively: new attributes
   optional or defaulted, new relationships optional with an inverse.
2. Add it to the end of `DokumentumMigrationPlan.schemas` (a version is added, never removed: the downgrade guard
   compares a store with every version in the list) with one `.lightweight(fromVersion:toVersion:)` stage; it
   becomes `DokumentumMigrationPlan.current`. A conversion of synced data is a one-time pass behind a flag, never a
   custom stage.
3. Move the typealiases in `Model.swift` to V(N).
4. Write the snapshot: `DOKUMENTUM_SCHEMA_DUMP_DIRECTORY=$PWD/Packages/DokumentumCore/Tests/DokumentumCoreTests/Schema
   swift test --package-path Packages/DokumentumCore --filter SchemaTests` writes `schema-v<N>.txt` for every
   version of the plan (`SchemaTests` compares each with its committed file). Review the diff against
   `schema-v<N-1>.txt`: only added lines. `scripts/check-cloudkit-schema.py` then compares an export with the new
   snapshot by default.
5. Add a `StoreMigrationTests` case that writes a store with V(N-1) and opens it with V(N): `writeEveryAttribute`
   sets every attribute of V(N-1) generically and the relationships it names (extend that list for a new
   relationship; the case fails while one is left empty), and the case checks every value after the open. The V1
   case (`aV1StoreWithEveryFieldOpensWithTheCurrentVersion`) opens V1 with the current version through every stage:
   add V(N)'s fields to its counts and its list, and to the V2 case's
   (`aV2StoreWithEveryFieldOpensWithTheCurrentVersion`). A case that pins an older stage opens its store through a
   plan cut to that version (`PlanUpToV3`, `PlanUpToV4`: once a later version exists the full plan opens the store as
   that one, and a read with the older models fails with error 134100).
6. A change of an earlier version that is not in Production yet (release.md, M1, case C7) is made identically in
   every later version, so each stage stays lightweight.

**Production freezes a version.** Until step 8 nothing is in Production, and V1 may still change in place (with its
snapshot, in the same PR, with the reason, and identically in V2 to V5 and their snapshots, step 6 above; a non-additive
change also needs "Reset Development Environment" in the CloudKit Console, a maintainer step). Before the deploy the
Development schema is exported and compared field by field with the newest snapshot
(`scripts/check-cloudkit-schema.py`, [release.md](./release.md), M3). The PR that records step 8's deploy adds every
version up to the deployed one (`1`–`5` once V5 is in the build) to `Schema/production-versions.txt`; from then
on `check-schema-snapshots.py --base <sha>` fails if one of those snapshots changes. V1 to V4 stay listed because
the migration tests write real V1 to V4 stores. Deploying the schema to Production is the maintainer's.

**Development schema.** CloudKit creates record types when records are first saved, or all at once through
`DebugSchemaInitializer.run()` (DEBUG, from the Sync lab, on a temporary store; never at launch and never
from tests or an unsigned build).

**Across devices** (pklnx/dokumentum-legacy#31, part 2): the Debug **Sync lab**, "Export state", the two-device protocol (runs 1 and 2), its
results and the known behaviour between the iPhone and the Mac are in [sync.md](./sync.md).
