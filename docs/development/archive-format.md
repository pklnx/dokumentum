# The archive folder format 1.0

The backup export (pklnx/dokumentum-legacy#17, step 16 of [plan.md](./plan.md)) writes the whole archive into one folder that a person can
read without the app. This page is the format's normative description. The code: DokumentumKit `Archive/ArchiveFolder*.swift`
(records, encoder, dates, names, reader), DokumentumCore `Archive/ArchiveExporter.swift` (the export); how they are
built and tested: [backup.md](./backup.md), "Backup export" and "Backup import". How a folder is imported: "Importing
a folder" below (pklnx/dokumentum-legacy#268); the dedupe by `id` is #32.

Names follow the old app where they fit; no compatibility with its folder format is claimed (maintainer, 2026-11-16).

## Layout

```
Dokumentum Archive 2026-11-16 1432/
  README.txt              what the folder is and how it is laid out (plain text)
  manifest.json           what the folder holds; written last
  tags.json               every tag, tombstones included
  correspondents.json     every correspondent, tombstones included
  document-types.json     every document type, tombstones included
  saved-views.json        every saved view
  documents/<folder>/     one folder per document outside the Trash
    document.pdf          the PDF
    document.json         the document's record
    text.txt              its text, when the text is not empty
  trash/<folder>/         the same, for each document in the Trash
```

- The top-level name is `Dokumentum Archive yyyy-MM-dd HHmm` in the time zone of the exporting device, in English on
  every device (not localized, as `README.txt` and every other name of the format; pklnx/dokumentum-legacy#270). An existing name gets ` 2`,
  ` 3`, ….
- **Complete or not.** The export writes into `<name>.partial` and renames it to `<name>` after `manifest.json`, its
  last file. A folder named `….partial`, a folder without `manifest.json`, and a manifest whose `complete` is not
  `true` are incomplete: an export that was stopped (a killed process leaves its `….partial` folder; a cancelled or
  failed export removes it). A reader refuses them.
- `trash/` holds every document with `deletedAt` set, also one past its 30 days that the purge has not deleted yet (it
  is still in the store).
- `documents/` and `trash/` always exist, also empty.

## Encoding

- Every file is UTF-8. JSON is pretty-printed with **sorted keys**; slashes are not escaped.
- **Every key is written**; an absent optional is `null`. A reader ignores keys it does not know.
- JSON keys are the model's property names (plan.md, section 3.3).
- `id` and `instanceID` and every reference are UUID strings in upper case, as `UUID.uuidString` writes them.
- **Dates** are ISO 8601 in UTC with milliseconds, `2026-11-16T13:32:05.123Z`, **rounded down** (toward the past) to
  the millisecond, also before 1970 (0.3 ms before 1970 is `1969-12-31T23:59:59.999Z`). A value one microsecond or
  less below a whole millisecond counts as that millisecond (the rule of `SavedViewOrder`: a date the CloudKit
  mirroring brought back as exactly `n` ms can arrive a rounding error below it). Years outside 0000–9999 carry a sign
  and at least four digits (`-0001`, `+10000`). So two records whose `createdAt` differ by less than a millisecond can
  read as equal: in the archive their order falls to `instanceID`, which can differ from the store's. The widest years
  a string may name are those an `Int64` of milliseconds holds: the writer's `milliseconds` are an `Int64` (a date
  beyond clamps into it), so it names no wider one, and the reader refuses a wider year — the file then reads as
  unreadable — instead of overflowing.
- **Stored values are written unchanged**, in their stored form: the frozen enums as their raw strings
  (`textSourceRaw`, `processingStateRaw`, `sourceRaw`, `matchModeRaw`, also a value this build does not know),
  `deadlineDay` and `deadlineDismissedDay` as the stored strings (a later build may append a time), a saved view's
  `filter` verbatim, `archiveSerialNumber` as the stored `Int` (only `0`, which is "none", is written as `null`; every
  other value as it is, also outside 1…999,999).

## manifest.json

| Key | Value |
|---|---|
| `format` | `"dokumentum-archive"` |
| `version` | `"1.0"`. A reader of 1.x reads every 1.y; a higher major version is refused as newer |
| `exportedAt` | when the export started (a date as above) |
| `app` | `{ "version", "build" }` of the exporting app |
| `counts` | `{ "documents", "trash", "tags", "correspondents", "documentTypes", "savedViews" }`: the folders in `documents/` and `trash/` and the entries of each metadata file |
| `complete` | `true` |

## document.json

Every field of `Document` but the device-local ones (below):

| Key | Value |
|---|---|
| `id`, `instanceID` | the record's identities (below) |
| `title`, `originalFileName`, `contentHash`, `notes` | strings as stored. `contentHash` is the SHA-256 of the **original imported bytes**, not of `document.pdf` (a text layer replaces the PDF) |
| `createdAt`, `modifiedAt`, `documentDate` | dates |
| `deletedAt`, `deadlineSetAt`, `deadlineDoneAt` | dates or `null` |
| `isInbox`, `isFavorite` | booleans |
| `pageCount`, `fileSize` | integers as stored |
| `textSourceRaw`, `processingStateRaw`, `sourceRaw` | raw strings |
| `deadlineDay`, `deadlineLabel`, `deadlineDismissedDay` | strings as stored |
| `archiveSerialNumber` | integer or `null` (for `0`) |
| `correspondent`, `documentType` | the target's `instanceID` or `null` |
| `tags` | the tags' `instanceID`s, sorted |
| `file` | `{ "id", "instanceID", "createdAt" }` of the `DocumentFile` record the PDF comes from, or `null` |
| `text` | `{ "id", "instanceID", "createdAt" }` of the `DocumentText` record `text.txt` comes from, or `null` |
| `pdfSHA256` | SHA-256 of `document.pdf` as written, 64 lower-case hex characters; `null` without `document.pdf` |
| `pdfByteCount` | the size of `document.pdf` in bytes; `null` without it |

`pdfSHA256` and `pdfByteCount` let anyone check the backup without the app (`shasum -a 256 document.pdf`).

- **`document.pdf`** is the file record's `pdfData`, byte for byte. A file record without data (still downloading)
  writes `file` but no `document.pdf`.
- **`text.txt`** is the text record's `extractedText`: UTF-8, pages separated by a form feed (`U+000C`), as stored.
  It is written only when the text is not empty, so "no text record" and "an empty text" both have no `text.txt`;
  `text` in `document.json` tells them apart (`null` for no record).

**A PDF or text the document does not link.** When the document links no file (or no text) record, the export uses,
in this order: the **repair's assignment** (`RepairPlanner.relinkBlobs`: the documents in keeper order, each without a
linked record, get one unlinked record whose `documentID` names their `id`), then the record that a **younger copy**
of the document (sharing its `instanceID`) links. Otherwise the document is written without it, and the export's
report lists it as "without PDF" or "without text". No unlinked record is written for two documents.

## tags.json, correspondents.json, document-types.json, saved-views.json

Each is an array of every record of its kind in the store, **tombstones included**, in keeper order (`createdAt`, then
`instanceID`). They are written after the documents, so every reference a document wrote and every chain resolves
inside the folder.

| File | Keys |
|---|---|
| `tags.json` | `id`, `instanceID`, `name`, `colorHex`, `createdAt`, `mergedIntoID`, `mergedAt`, `matchModeRaw`, `matchPattern`, `parent` (the parent tag's `instanceID` or `null`) |
| `correspondents.json`, `document-types.json` | `id`, `instanceID`, `name`, `createdAt`, `mergedIntoID`, `mergedAt`, `matchModeRaw`, `matchPattern` |
| `saved-views.json` | `id`, `instanceID`, `createdAt`, `name`, `sortOrder`, `filter` (the stored JSON string, verbatim) |

## Identities and references

- Every record carries `id` and `instanceID`. **`instanceID` is the handle of one record**; records can share an `id`
  (plan.md, section 3.3) until the dedupe (#32), and all of them are written.
- **Relationships name the target's `instanceID`**, as the store holds them: `correspondent`, `documentType`, `tags`
  and a tag's `parent`.
- **`mergedIntoID` names the target's `id`** (as the repair's merge writes it); set means tombstone. **The resolution
  rule** (`MetadataChains`, `RepairPlanner.swift`): among the records of the same kind that share the target `id`, the
  tombstone itself left out, take the first live record in keeper order (`createdAt`, then `instanceID`); if none is
  live, the first tombstone, and follow it on. A chain that runs in a circle ends at the circle's keeper-order minimum.
  A chain whose last `mergedIntoID` names an `id` no record of its kind has ends "missing".
- **Copies:** records of one entity that share an `instanceID` are one record. For **documents** the exporter writes the
  **pick** (`DocumentCopies`, the last modified copy, pklnx/dokumentum-legacy#339), and the folders are in keeper order (`createdAt`, then
  `instanceID`) of the picks. For **tags, correspondents and types** it writes the pick too (`MetadataCopies`, the
  smallest token, pklnx/dokumentum-legacy#331), the copy every reader shows, so both orders of a fetch give the same bytes; for saved views and
  unlinked blobs it writes the copy with the **oldest `createdAt`**, and on a tie which copy is written is unspecified. The format version is unchanged, and the
  importer's rule for archive records (below) stays: it reads no token and no `modifiedAt`, which an archive does not
  hold.
- `documentID` on file and text records is the document's `id`; it is not written, because the record sits inside its
  document's own folder (the folder is the link).

## Document folder names

`<documentDate yyyy-MM-dd> <title> (<8 hex>)`, such as `2026-11-16 Stromrechnung (3f2a9c01)`:

- the document date's day in the time zone the app shows dates in (the exporting device's current one);
- the title without the whitespace around it; an empty one becomes the original file name, then `Untitled` (in English
  on every device, as the top-level name);
- in it, `/ : \ * ? " < > |` and control characters are replaced by `_` (a character that holds such a scalar is
  replaced whole), and so are a leading `.` and trailing dots and spaces;
- cut at a character (grapheme) boundary so the whole name stays within **255 UTF-8 bytes in its composed and its
  decomposed form** alike: Foundation writes file names decomposed (`Ä` as `A` + `U+0308`), which a file listing then
  shows;
- the first 8 hex characters of the `instanceID`, lower case. A name that clashes with one already used in the same
  folder, compared case- and normalization-insensitively, takes more of them (9, 10, … 32).

The folder name is for people; a reader finds the document by `document.json`'s `instanceID`.

## Left out

| What | Why |
|---|---|
| Thumbnails (`DocumentThumbnail`, `Document.thumbnail`) | rebuilt from the PDF |
| `processingDeviceID`, `processingClaimedAt` | device-local: which device claimed the document for processing |
| `documentID` and `document` of file and text records | the document's own folder is the link |
| `pdfData`, `extractedText` | not JSON values: they are `document.pdf` and `text.txt` |
| `Tag.children`, `Tag.documents`, `Correspondent.documents`, `DocumentType.documents` | inverses: the other side (`parent`, a document's `tags`, `correspondent`, `documentType`) is written |
| `tiebreaker` of `Document`, `Tag`, `Correspondent`, `DocumentType` and `SavedView` (schema V5, pklnx/dokumentum-legacy#335) | device-independent copy order, not part of the format: an import makes a new one, so two devices that import one folder get copies that differ only in it. `ArchiveGoldenTests` keeps the folder byte for byte as it was before V5 |
| Reminders' delivery state, the Spotlight state, the trash purge's sightings, processing counters | device-local, kept outside the store |
| Later copies sharing an `instanceID` | one record per `instanceID` (above) |
| Files, thumbnails and texts that belong to no document | orphans, #4's subject |

The schema's part of this list is `ArchiveFormat.propertiesNotInJSON`; a test walks the current schema and fails for
a property that is neither a key of its JSON nor in that list, so a new schema field is written or listed here.

`ArchiveGoldenTests` compares a seeded export with the committed folder `ArchiveGolden/`. A deliberate format change
replaces that folder: run the test with `DOKUMENTUM_ARCHIVE_GOLDEN_DIRECTORY=<folder>`, which writes the export's files
there instead of comparing, and copy them into `ArchiveGolden/`.

## Reading a folder

`ArchiveFolder.read(at:)` (DokumentumKit) refuses `….partial`, a missing manifest, `complete` other than `true`
(`incomplete`), another `format` or an unreadable version (`notAnArchive`), a major version other than 1
(`newerVersion`), and a JSON file that does not decode (`unreadable`, with its path). It **tolerates and reports**
references it cannot resolve: a document's correspondent, type or tag, or a tag's parent, whose `instanceID` no record
has, and a tombstone chain that ends missing. It resolves chains by the rule above (`chainEnd(of:)`).

## Importing a folder

The import (pklnx/dokumentum-legacy#268; DokumentumKit `ArchiveImportPlan` and `ArchiveIntegrity`, DokumentumCore `ArchiveImporter`)
**inserts what the store does not have and never changes a field of an existing record.** It is not atomic: it saves
in whole units and is repeated to continue.

**Which folders are imported.** By the folder's kind first: a `….partial` name or a manifest whose `complete` is not
`true` is *incomplete*; a folder without `manifest.json` or with another `format` is *not an archive* (also a folder
inside an archive); a higher major version is *newer*; a JSON file that does not decode is *unreadable*. None of
them is imported. Reported, and imported all the same: manifest `counts` the folder does not hold, references the
folder cannot resolve (the document is then imported without them), and an `instanceID` the folder holds twice
(for metadata and saved views the oldest copy counts, as in "Copies"; of two document folders the older one, oldest
`createdAt` first, is imported and the other listed, see "Order and groups").

**Identities.** `id`, `instanceID` and `createdAt` come from the archive, also for the `file` and `text` records.
**Presence is by `instanceID`, and for documents then by `id` (pklnx/dokumentum-legacy#381):** a document whose `id` the store holds under
another `instanceID` is a copy of a document the store has (#32) and is not inserted, also when its values differ
(maintainer decision of 2026-11-22). Tags, correspondents, document types and saved views are present by `instanceID`
only: records of these kinds that share only an `id` are all inserted (the dedupe never deletes them). Inside the
archive, documents that share only an `id` are all inserted into a store that has none of them (below).

**Documents.** A document is one unit with its file and text, decided by the document's `instanceID` and then its
`id`, in the order below:

| The store has | The document is |
|---|---|
| a document with this `instanceID` (under any `id`) | skipped and listed; never updated and never given a file or a text, even if it has none. One that is in the Trash here while the archive's is not is listed apart |
| no such document, but a document with this `id` under another `instanceID` | skipped and listed as already present, also when it differs (the archive keeps it, and the list names its folder). When every entry of the `id` (one per `instanceID`, the copy the list shows) is in the Trash here while the archive's is not, listed apart with the documents in the Trash here |
| neither, but a `DocumentFile` or `DocumentText` with the archive's `file` or `text` `instanceID` | not inserted, nothing linked, listed as a conflict (it can be transient: a record can sync in before its document) |
| none of these | inserted with its file, its text and a freshly rendered thumbnail, unless it is damaged |

**Order and groups (pklnx/dokumentum-legacy#381).** The documents are taken oldest first (`createdAt`, then `instanceID`, then the folder's
path); of two folders with one `instanceID` the first in that order is the unit and the other is listed as a
duplicate. The archive's documents of one `id` are **one group**: it takes its turn at its oldest member, every
member is decided before anything of the group is saved (so the members do not see each other's document rows), and
the group's inserts are saved together. So a kill never leaves part of a group, which a later import could not tell
from a copy the dedupe deleted. Into a store without the `id`, every member is inserted, unless it is a duplicate,
damaged or in conflict; the second of two members with one `file` or `text` `instanceID` (no export writes that) is a
conflict, as it would be after the first's save. The import decides each group again after reading its files and
inserts a member only if it is to be inserted at both decisions.

- **A member left out stays out** (named residual): a member that a first import leaves out because it is damaged or
  in conflict, while the rest of its group is inserted, is skipped by its `id` by every later import, also after the
  archive is fixed. It is listed as already present, so nothing is lost silently, and the archive keeps it.

- **Damaged** (listed, never inserted, the rest is imported): `document.pdf` has another size than `pdfByteCount` or
  another SHA-256 than `pdfSHA256` (checked before the summary and again on the bytes that are inserted), cannot be
  read, is missing although `document.json` names its checksum or its size (`pdfSHA256` or `pdfByteCount`, either
  alone), or is there although `document.json` does not describe it (`file`, `pdfSHA256` and `pdfByteCount`); or
  `text.txt` is not UTF-8.
- **Every key of `document.json` is written as stored**: `createdAt` and `modifiedAt`, `deletedAt` (a trashed
  document returns to the Trash), the raw strings, `archiveSerialNumber` (`null` is `0`).
- `file` without `document.pdf`: the document is inserted without a file record and listed "without PDF". `text`
  without `text.txt` is a text record with an empty text; `text` `null` is no text record.
- **Processing:** `processingStateRaw` as stored. A document that is not `done` gets the importing device's claim
  (`processingDeviceID`, `processingClaimedAt`), a `done` one none. One that is not `done` and has no text record
  is listed: processing waits for a text record for ever.

**Tags, correspondents and document types: the existing record of the same name is used.** For each record of the
archive, in this order:

1. **Present** (a store record of its kind with its `instanceID`): skipped; references link it.
2. **Same name** (a live archive record only): it is not inserted, and everything that named it links the live store
   record of that name instead, which keeps every field. The archive record's `id`, `instanceID`, `createdAt`, the
   spelling of its name, its matching rule and, for a tag, its colour are not imported. "Same name" is the repair's
   merge rule (`RepairPlanner.mergeSameNames`): names compared with case, diacritics and width folded and trimmed, an
   empty name never; correspondents and document types among all live records; tags only under the same parent, top
   down from the roots (among the live store tags whose parent is the record the archive tag's parent ended at);
   of several store records of the name, the first in keeper order.
3. **Otherwise inserted** as archived, a tag under the record its parent ended at. Under a parent the import inserts
   there is nothing to match, so its subtree is inserted. A tag in a cycle of inserted tags, or whose parent the folder
   lacks, is inserted (without a parent in the second case). A tag whose parent is a tombstone that maps (see
   Tombstones) is no tag in a cycle: it goes through step 2 and this step under the record the tombstone's chain ends
   at, whichever of the two is older, also when the tombstone's own parent leads back to the tag. Two archive records of
   one name with no store match are both inserted; only when two different archive parents ended at one parent and each
   brings a child of one name is the child inserted once and the second mapped to it.

- **Tombstones.** A store tombstone is never a match, and an archive tombstone is never matched by name. An archive
  tombstone whose chain (resolved inside the folder) ends at a record that step 2 mapped, or at a tag that step 3
  joined to another inserted tag, is not inserted and maps to the same record; every other one is inserted as archived.
- All tags to insert are saved in one save with their parents; then the correspondents, then the document types.

**Saved views.** A present view (`instanceID`) is skipped. An inserted view's `filter` is written **verbatim** unless
a chip names a record that step 2 mapped or a tag that step 3 joined: then that chip's `id` becomes the
`instanceID` of the record it was mapped to, chips that
end at one record become one, and the filter is written in the stored form (sorted keys, no whitespace). A filter
this build reads as newer or unreadable is always written verbatim, and counted.

**Not restored:** what "Left out" lists, and an archive document of an `id` the store holds under another
`instanceID` (above): it is a copy of a document the store has, also when its values differ, as a document of a
present `instanceID` is never overwritten. Once the trash purge has removed every row of an `id`, the archive's
documents of that `id` are inserted again; after a purge of one `instanceID` while another of the `id` remains, the
purged one is not. The importing device's own state that is keyed by `instanceID` (trash
sightings, processing failure counters, reminder delivery, the Spotlight state) applies to an imported record again.
