# Sync across devices

How Dokumentum's data behaves between the iPhone and the Mac, how the Debug **Sync lab** works, and the two-device
protocol that measures it (pklnx/dokumentum-legacy#2, part 4; pklnx/dokumentum-legacy#31, part 2). The model, the store, the repair and the processing queue are in
[data-model.md](./data-model.md), "Data model and sync"; the product rules in [plan.md](./plan.md), section 3.2.

The results table at the end is filled from the maintainer's runs, with the build SHA and the date. Until a case has
run, everything this page says about CloudKit's behaviour across devices is the expectation, not a measurement.

## Accounts and environments

Maintainer decisions of 2026-11-02 (pklnx/dokumentum-legacy#2), with the maintainer's Mac in place of an earlier Mac (pklnx/dokumentum-legacy#1, PR pklnx/dokumentum-legacy#107) and the
account-change check moved to the simulator (pklnx/dokumentum-legacy#31, P4).

| Use | Devices | iCloud account | CloudKit environment |
|---|---|---|---|
| The two-device protocol (runs 1 and 2 below): "two devices sync" and the conflict tests | the test iPhone and the maintainer's Mac, Xcode development builds of the PR head | the maintainer's own, the same on both (CloudKit syncs only within one account) | Development: Production data is never touched |
| Account change and sign-out (U3) | iOS simulator on the maintainer's Mac | the Dev Apple Account (never the maintainer's own) | Development |
| TestFlight, from step 8 | the maintainer's iPhone and Mac | the maintainer's own | Production (real data) |

- Development builds talk to CloudKit **Development** (`aps-environment` development), TestFlight builds to
  **Production**. After the first TestFlight install, no development build goes onto the maintainer's devices again:
  it would replace the TestFlight app and open its Production-backed store (pklnx/dokumentum-legacy#2, P3). The soak (#2, M2) still runs on
  development builds, before that install.
- The protocol writes **synthetic documents only** (pklnx/dokumentum-legacy#2, P2). The documents already in Development from pklnx/dokumentum-legacy#1 step 9 and
  pklnx/dokumentum-legacy#4 M1 (2026-11-11) stay and take part (R0); the Sync lab never writes to them directly.
- No TestFlight build of Dokumentum is installed on either device during the protocol.
- **Classification is switched back on before any sitting ends** (step Z). The Sync lab's **Classify on this device**
  writes #1's per-device setting `classification.enabled` into the app's defaults, the same setting as the app's own
  switch "Suggest metadata with Apple Intelligence" (Settings › Suggestions, #1 part 3, pklnx/dokumentum-legacy#139). Debug and Release
  builds share the bundle ID (`space.pklnx.Dokumentum`), so a TestFlight build installed on the same device later
  reads the value the development build left. The TestFlight app has the switch in its settings, so a switch left
  off can be turned on there, but nothing in that app says that the protocol turned it off: classification would
  stay silently off until someone looks. Z therefore stays part of every sitting.

## What the status shows

The sidebar footer's line and the "iCloud Sync" detail are described in [sync-repair.md](./sync-repair.md), "The sync status"
(pklnx/dokumentum-legacy#31, part 1). For the protocol:
- **"Checking iCloud…"** until CloudKit answers the account question or the first sync event ends.
- **"iCloud account changed"** means a CloudKit user (`userRecordID`) that differs from the last one seen **while the
  app ran**. A switch while the app was not running is not shown as a change: the previous user is kept in memory
  only.
- **"Last synced"** is the later of the last successful import and export event. It needs
  `NSPersistentCloudKitContainer.eventChangedNotification` under SwiftData; step 0 of run 1 checks that it is posted.
- The detail view shows a problem's CloudKit code ("CKError 25"), so a screenshot is enough for a diagnosis.

## Known behaviour

What the code does across devices by design, and what the protocol measures. Each item names the case that checks
it.

- **What is deleted automatically** (pklnx/dokumentum-legacy#16, part 1b; #32): expired trash, and copies of a document. The purge deletes
  a document 37 days after its move at the earliest, on a CloudKit store only after a later import ("The trash and
  its retention" below; T-D checks it across devices). The dedupe (pass 6) deletes copies sharing an `id` (from two
  devices) down to the minimal row where nothing would be lost: on a local store at once, on a CloudKit store only
  after the settle and only with the CloudKit switch on (`-DedupeOnCloudKit` in a Debug build until #42); groups it
  defers keep their rows and are counted in the Sync lab ([sync-repair.md](./sync-repair.md), "The dedupe (apply)").
  Nothing else is: tombstones (merged tags, correspondents and types) and orphans (a file, thumbnail or text without
  its document) stay, hidden and counted by the repair, until #4 decides what happens to orphans. The library list
  shows one row per `instanceID`, the pick ([sync-repair.md](./sync-repair.md), pklnx/dokumentum-legacy#344). The Sync lab shows the counts.
- **A document can arrive before its file, thumbnail or text.** Records arrive in any order: the library shows
  "Still downloading" while the file is missing, and processing waits for the file data and the text record (S1
  records the order).
- **Two texts for one document** can arise when two devices create one before syncing; the second stays unlinked and
  is counted (`documentsWithTwoTexts`), never deleted. K1–K3 and R1 check that the processing queue does not cause
  one.
- **A revived tombstone**: the repair revives a merged tag, correspondent or type when the chain's end is gone after a
  completed import (C5, C6 observe the merges).
- **Residual windows.** The repair and the processing queue re-read a row before they save (I6, T6), but a save on
  the **other device** that has not arrived yet cannot be seen. Whether CloudKit then merges per field or writes the
  whole record, and by edit time or by export order, is what C1, C2, L1–L3 and (run 2) M1/M2 measure.
- **Double processing after an offline takeover** (K3): a device that was offline and processes its own claim while
  the other one took it over produces the same document twice; the result write's exact-claim check drops one result
  on each device, and the last export wins. Recorded: whose text and file remain, and whether the two OCR texts
  differed.
- **The re-queue flag is per device** (`processingRequeue.textV1`, never synced; R). A device whose pass ran before
  CloudKit delivered step 3's documents never re-queues them; only the other device's pass can (N-e of pklnx/dokumentum-legacy#6). R0 records
  both flags before run 1.
- **Search after a remote import** (Q): the index follows the store's history; a text that arrives through CloudKit
  is found once its record arrived (no relaunch). A miss shows its cause in the Sync lab's "Search index" line (the
  last history error code).
- **Dates are compared at millisecond precision.** CloudKit stores dates in milliseconds, while the writing device
  keeps its full value, so "Export state" writes whole milliseconds. A difference that remains at 1 ms (if CloudKit
  truncates instead of rounding) is recorded in the results, not hidden.
- **The trash across devices**: "The trash and its retention" below. T-A–T-C check moving, restoring and Empty Trash
  across devices, T-D the purge.
- **Per device, never synced, and outside every dump hash:** the processing failure counters and claim sightings, the
  re-queue flag, the classification switch, the purge's trash sightings (pklnx/dokumentum-legacy#16), the dedupe's sightings (pklnx/dokumentum-legacy#363), the
  deadline reminders' notifications (pklnx/dokumentum-legacy#12) and the Spotlight index (pklnx/dokumentum-legacy#13). Each device keeps its own; Export state's last
  section lists the failure counters, the claim sightings, the re-queue flag, the trash sightings and the dedupe's
  sightings.
- **Writers that run with classification off.** With **Classify on this device** off, the text write of a processed
  document still runs the matching rules (pklnx/dokumentum-legacy#10) and then detection (pklnx/dokumentum-legacy#11): it can set a correspondent, type or tags by a
  rule, and fill an empty date and correspondent (creating a correspondent) from the text. The lab's pages without
  **Letter page** give neither anything (`SyncLabGeneratorTests`), and R0 turns off every rule that could match lab
  text, so these writers leave the protocol's documents alone.

### The trash and its retention

Moved here from the development docs (pklnx/dokumentum-legacy#3 T7; pklnx/dokumentum-legacy#16's plan). `DocumentTrash` (DokumentumCore) and the automatic purge
(`TrashPurger`, pklnx/dokumentum-legacy#16 part 1b; data-model.md, "The automatic purge") are the only code outside DEBUG tools that deletes a
`Document` (pklnx/dokumentum-legacy#3, part 4); the Sync lab's **Delete directly** is the Debug exception. Moving to the trash and restoring
set or clear `deletedAt` and `touch()` the document; nothing else changes, so a restored document keeps its inbox
state and metadata. Moving an already trashed document keeps its `deletedAt`; a restore clears it, and the next move
starts a new 30 days. Empty Trash deletes only the documents its confirmation counted, after reading them again in a
context of its own: one restored or trashed meanwhile stays. The delete runs in a second fresh context, as the
purge's does (pklnx/dokumentum-legacy#247): it fetches each document the read found by its `persistentModelID` with its file, thumbnail and
text rows loaded, checks once more that it is still trashed, deletes and saves once, with nothing awaited. So a
document restored before that fetch stays, and another save that deletes the same document and its blobs (the other
device's purge or Empty Trash, imported) is no crash (`DocumentTrashRaceTests`). Up to the window between that delete
and its save, a save of another context is lost in that row (the row-wins behaviour of I6; plan of pklnx/dokumentum-legacy#16, B4, probes P1
and P6). The purge has the same window, and the same reasoning covers it (data-model.md, the purge's residuals).

- **Expiry** (pklnx/dokumentum-legacy#16, part 1a; maintainer decisions Q1, Q2 and Q8): a trashed document is **removed from the Trash** on
  the local calendar day `day(deletedAt) + 30`, read in the device's current time zone (Kit `TrashRetention`; a
  time-zone change can move it by a day, a daylight-saving change cannot). From that day on it is not listed or
  counted, not found by the Trash's search, not in Empty Trash's confirmation, and opens as gone from Spotlight or a
  reminder. `LibraryModel.reload` drops it from the snapshot, so all of these follow from one place; at the day change
  (`dayMayHaveChanged`) the library reads again when a listed trashed document has reached its expiry, so it leaves an
  open detail too.
- **The restore cutoff:** `DocumentTrash.restore` refuses an expired document in Core, for every caller (the Sync
  lab's restore included: it uses the launch's rule and moment, as the library does), and logs the refusal as a count.
  `LibraryTrash` then reads the library again, so a row that expired while shown leaves, with no alert (Q2).
- **The importer (Q8):** `DocumentImporter.existingDocument(withHash:)` reads every document with the hash (few rows,
  `Document` only, `ImportSQLTests`) and returns the oldest one that has not expired. So the file of an expired
  document imports as a **new document**; one day before expiry it is still "already in the archive, in the Trash".
  Until the purge, the expired document and the new one share a `contentHash`. This reaches the share queue through
  the same importer.
- **One day source:** the library, the restore cutoff (through `LibraryTrash`) and the importer read the rule at
  `AppDay`'s day (`AppDay.retentionMoment()`, nonisolated, as the importer runs off the main actor), so `-UITestToday`
  applies to all three. The rule has an interval form for the Debug override `-TrashRetentionMinutes` (data-model.md, the
  purge's "Debug only" item; case T-D); every reader goes through `TrashRetention.isExpired(deletedAt:at:)`.
- **What the user is told (Q2, R9):** a document is removed from the Trash after 30 days. Its data (PDF, thumbnail,
  text) is deleted **on day 37 at the earliest, and only on a device whose purge can run**: never on a device that
  does not purge (a test or UI test launch, an in-memory store, a CloudKit choice whose store opened locally, a
  CloudKit store that sees no successful import: no account, "Sync off", or no import event under SwiftData, step 0),
  and on a CloudKit store only after an import that started an hour after the purge time. Until then the expired
  document stays in the store, invisible, and keeps using iCloud space. Empty Trash counts only what the Trash lists
  and leaves expired documents to the purge.
- **What goes with a document:** its linked PDF, thumbnail and text, by the model's cascade; tags, correspondents and
  types stay. **A PDF or its text that is not linked to its document at that moment is not deleted** (it can still be
  arriving by sync, or arrive after the delete): it stays as a hidden orphan that the repair counts, until #4 decides
  what happens to orphans (plan of pklnx/dokumentum-legacy#3, T7).

## The Sync lab

Debug builds only (`Dokumentum/Features/SyncLab/`; `scripts/check-project.py` checks that every file there is one
`#if DEBUG` block, and a Release build contains none of it). Open it on the **Mac** from the menu **Debug › Sync
Lab…** (a window of its own), on the **iPhone** from the sidebar's ladybug menu, **Sync Lab** (a sheet). Its texts are
English and are not translated.

On a store on disk the lab's first write of a launch asks first ("Write to the synced store?"). Everything it writes
goes through the app's own code (the importer, the editor, the trash), except five Debug writes:
1. **Legacy document**: a document as step 3 left it (`done`, no text, no thumbnail), for R.
2. **Delete directly** (no trash), for S3.
3. **Write large text** (N MB into a `done` document's text, past the 500,000-byte cap), for C7.
4. **Reset re-queue flag** (this device's per-device flag, not synced), for R.
5. **Move tag** under another tag, for C6 (the app has no tag editing yet).

Writes 2, 3 and 5 and the lab's **Empty lab trash** accept **only lab records**: documents whose original file name
starts with `SyncLab-`, tags whose name does. Everything the lab creates gets that prefix (tags, correspondents and
types too, so "Stadtwerke" becomes "SyncLab-Stadtwerke"); nothing else in the store can be deleted or overwritten by
it. Edits through the editor and the trash (title, date, tags, move to the trash, restore) are offered on every row,
as in the app; the trash and the restore use the launch's Trash rule (30 days, or `-TrashRetentionMinutes` in T-D), so
the lab refuses to restore an expired document as the app does.

Two **device settings** (never synced) change only with a store on disk, after the same question: the re-queue flag
(write 4) and **Classify on this device**, #1's per-device switch `classification.enabled` (on unless set). It is
the same setting as the app's switch "Suggest metadata with Apple Intelligence" (Settings › Suggestions; on the Mac
⌘, , on the iPhone the gear in the sidebar): the lab writes the suite the app's settings and the processing queue
use, the app's settings show the lab's change when they open, and the lab's line "Classification" follows a change
made there. With an in-memory store both are disabled.

Sections:
- **This device:** the short device ID, the store that opened, the takeover interval in effect (120 s with
  `-ProcessingTakeoverSeconds 120`, else 21600 s), the re-queue flag, the processing scheduler (held, paused,
  running or idle, and the last run's counts), the repair's last counts (orphans, two files/thumbnails/texts, `id`
  duplicates, tombstones; the copies of tags, correspondents and types sharing an `instanceID`, tied ones and those that
  differ, pklnx/dokumentum-legacy#331, never resolved; the blobs pass 4 holds back) with **Run repair now**, the **Trash rule** (30 days, or
  the minutes of `-TrashRetentionMinutes`), the **Trash purge** (its mode, its store's identifier, the start of the last successful
  import of that store, the last run's counts: purged of due, trashed, waiting, skipped as changed, gone and failed
  batches, and the next wake; for T-D), the **Dedupe** (pass 6, pklnx/dokumentum-legacy#363: the mode, *held by the mode* under `never` and
  under `importGate` with the CloudKit switch off, where the count never runs down, or the switch on with
  `-DedupeOnCloudKit`; the settle, seven days or the minutes of `-DedupeSettleMinutes`; the start of the last successful
  import of its store; and the last run's counts: rows deleted, saves, groups *held by the mode* or *settling*, groups
  held as changed or incomplete, failed batches and the deferred groups by reason; for the dedupe's device check), the
  **Fallback** line (pklnx/dokumentum-legacy#54 item 11, part 3; for the take-over's device checks on #41): the inspection's verdict of the
  second fallback (`none`, `unavailable(<reason>)` for a file the guard refuses or that cannot be read, Q1, or
  `readable`), the pending and changed documents, the taken-over ones `waiting for export` (none observed in this launch
  yet) and `waiting for a later launch` (the first export was observed in this launch), those `released` in this
  launch, the take-over record's state (`valid`, `missing`, `damaged`, `foreign`, `unavailable(<code>)`) and `exports
  this launch` (successful exports of the archive's store since the launch started; information only); "release off"
  on the UI-test fixture's launch. The release counts the two exports for one iCloud account: it marks with the
  CloudKit user of the monitor's latest applied answer (`currentUserRecordID`; "CloudKit user" shows the last one
  known), waits while the account is not available or that answer carried no user, and starts over (counted as
  `waiting for export`) when the mark belongs to another account or to none
  ([data-model.md](./data-model.md), "The release"). `-DebugSeedFallbackArchive <n>` (with `-DebugSeedFallbackPDFMegabytes <m>` for
  PDFs of about `m` MB) writes `n` synthetic documents into this device's second fallback before the store opens, only
  when that file is absent or holds no document, so the bar offers them; never in a test run or on a `-UITest*`
  launch. The search index (state, counts, last history error), the raw sync status,
  the CloudKit user (short) and the **event log** (kind, start, end, ok or the error codes, and the event's store:
  *this store* or *other store*, so the second container's events after **Initialize CloudKit schema** are told
  apart; newest first).
  **Classify on this device** turns #1's classification on or off on this device (the line "Classification" shows
  it); with it off, processing ends in `done` without suggestions.
  **Hold processing on this device** stops processing on this device until it is turned off or the app quits: an
  import still writes its claim, file and text record, but nothing is processed. It writes no data; scene changes
  and background tasks do not end it; on the iPhone an import while held asks for no background "Processing
  documents" task.
- **Create:** a *text document* (N pages of real text, with tags, a correspondent and a type by name), a *scan-like
  document* (N rendered page images, imported as a scan: Vision OCR and the text layer run), a *large file* (about
  20 MB of noise images) and a *legacy document*. Each gets a fresh **unique word** (`syncw` and 6 letters, shown with
  **Copy**) on every page, for the search cases. **Letter page** (text and scan-like documents, off by default) makes
  page 1 read like a letter (sender, date, amount) for M1/M2 only; without it no page offers the classifier a
  correspondent, type or date.
- **Documents:** every document, trashed ones included: title, state, claim (this device, another device's short ID,
  or none, with its age), text source, pages, file size. Tap a row for its actions: **Read text, file and
  thumbnail** (length, hash prefix, text layer yes/no), set title, date, inbox, tags, correspondent, type, move to
  the trash or restore; for lab documents also **Write large text** and **Delete directly**. **Empty lab trash** at
  the top deletes the trashed **lab** documents through the app's trash code; other trashed documents stay (the
  message names how many).
- **Metadata:** create a tag, correspondent or type; move a lab tag under another (or to the top level).
- **Search probe:** searches the app's index as the library's search field does, with the hits' titles.
- **Export state:** the dump, with **Copy hash** (only the 64-character dump hash, to paste or compare), **Copy dump**
  and **Share dump**. Its first line is `dump sha256=… dates=…`: two devices agree when these are equal. **Dates**
  chooses how dates become whole milliseconds: *round to nearest ms* (the default) or *truncate to ms*; both devices
  must use the same (step 0 decides which). The next eight lines give one hash per entity (Document, DocumentFile,
  DocumentThumbnail, DocumentText, Tag, Correspondent, DocumentType, SavedView), so a difference is found per entity.
  Records follow, every field of the newest schema (V4: the notes, favorites, archive serial numbers, deadlines,
  matching rules and saved views; V5: a `tiebreaker` line on `Document`, `Tag`, `Correspondent`, `DocumentType` and
  `SavedView`), dates in milliseconds, files, thumbnails and texts as length and SHA-256
  only. The last section (this device's ID, re-queue flag, failure counters, claim sightings, the purge's trash
  sightings, the dedupe's sightings: `dedupeSightings store=…`, then per group `dedupeSighting <id> fingerprint=<first
  12 characters> firstSeen=<ms>`) is not in any hash. A dump holds notes and saved views' filters in full: it is posted only from Development
  with synthetic data, **never once real data exists** (release.md, "Real data on GitHub").
- **The `tiebreaker` line (V5, pklnx/dokumentum-legacy#335)** is the copy-order token ([data-model.md](./data-model.md), "Data model and
  sync"). Equal hashes then prove that both devices hold the same tokens, and records that are equal in everything
  else (copies of one imported folder) sort by their token, so the dump is the same on both. **Both devices must run
  the V5 build before either one creates a record**: a row a V4 build wrote or received holds `nil` for good, so a
  device that received such a row while it ran V4 reads `nil` where the other device may hold a token, and the dumps
  differ until the row is replaced. The first Export state after the update also measures whether the mirroring
  fetches unchanged records after a model upgrade (not verified yet). A V5 device that edits a row it holds with a
  stale `nil` may export `nil` and clear the token on the other device; the hashes then show it (not verified on
  CloudKit).
- **CloudKit schema:** **Initialize CloudKit schema** (only with the CloudKit store) creates every record type in
  Development, for a look in the CloudKit Console.

## Running the protocol

### Before run 1 (P7)
1. The iPhone is registered for development and has the app group in its profile (pklnx/dokumentum-legacy#1 steps 3 and 9, pklnx/dokumentum-legacy#4 M2/M3 for the
   iPhone). The Mac passed on 2026-11-11.
2. Both devices signed in to the maintainer's own iCloud account; iCloud Drive need not be on.
3. **Once only, before the new build is installed (V4 open).** Run 1's build is the first one with schema V4 on these
   devices, and its first launch migrates each older Development store for good (release.md, M1: "the first open of
   an older store by a newer build"). So first, with the build that is installed now, on each device that has a
   Development store: open the app and write down the number of documents in the library (All Documents) and in the
   Trash, and the sidebar footer's line. R0 compares them after the first launch of the new build.
4. On the maintainer's Mac: check out the part-2 PR head (`gh pr checkout <number>`), note its number for
   the results table's "Build" column ("#N head"), open `Dokumentum.xcodeproj`, scheme **Dokumentum**,
   configuration Debug (Xcode's Run uses it).
5. Run once on **My Mac** and once on the **iPhone** (by cable, so Airplane mode later does not cut Xcode off; after
   the first install the iPhone app can also be started from the home screen).
6. For K1–K3 only, the Mac needs the takeover argument: **Product › Scheme › Edit Scheme… › Run › Arguments**, add
   `-ProcessingTakeoverSeconds 120`. It is read at launch only: every relaunch of the Mac in K1–K3 goes through
   Xcode's Run, or from Terminal:
   `open -n <path to Dokumentum.app> --args -ProcessingTakeoverSeconds 120 -ApplePersistenceIgnoreState YES`.
   A launch from the Dock does not carry it. Check "Takeover interval: 120 s" in the Sync lab before each K case.
   The only other argument is T-D's `-TrashRetentionMinutes 2`, on the Mac alone, from T-D's start to its end (see
   T-D); no other case needs one.

### How each case is recorded
- **A** is the Mac, **B** the iPhone, unless a case says otherwise. **Offline** means Airplane mode on the iPhone and
  Wi-Fi off on the Mac.
- **Before and after** each case: on both devices wait until the Sync lab's event log shows no event `running`, then
  **Export state** on both, then **Copy hash** on both and paste the two hashes into one note or message to compare
  them (each device has its own pasteboard). If the hashes still differ after 5 minutes, note it and copy both dumps
  (Copy dump) into the results comment; the entity lines show where they differ.
- Times come from the event log. Record per case: expected, what A showed, what B showed, the two dump hashes (first
  12 characters), and anything unexpected (a screenshot of the "iCloud Sync" detail if the footer shows a problem).
- The protocol can stop between cases and continue another day; record which case was last. **Every stop, planned
  or early, first runs step Z** (classification on, both devices); the next sitting turns it off again on both, as
  in R0, before its first case.

## Run 1, short form (the merge gate; maintainer, 2026-11-16; about 65 minutes, one sitting)

The full run below takes about 3½ hours, mostly waiting for iCloud. The merge gate is this short form: the cases only
two real devices can show. Everything else below stays described and is **optional**: run it on soak days when it is
convenient, or before the first TestFlight build where noted; the soak's daily equal dump hashes (release.md) cover
the fields the left-out cases write.

1. **Before run 1**, steps 1–5 (prerequisites, install), with step 3 (once only: the counts with the old build,
   V4 open) before the install of step 4. About 10 minutes.
2. **R0** (V4 open, classification off on both, rules inactive) and **0** (preflight: the Mac syncs at all; the dates
   setting of the dump). About 10 minutes.
3. **S1, S2** (a document with metadata arrives; an edit arrives back). About 5 minutes.
4. **C2** (same field edited offline on both) and **C4** (delete against edit): the two conflicts whose outcome only
   CloudKit decides. About 10 minutes.
5. **T-A** (a move to the trash and a restore arrive on the other device). About 3 minutes.
6. **T-D (b)** only (a purge with no restore propagates with its file; the device check of the purge's store
   identifier), with T-D's setup and its "Right after T-D" step. About 12 minutes.
7. **C7** (size) with its recovery: it decides whether `extractedText` must change before the schema is frozen,
   and the soak needs that settled before its day 1 (release.md, M1 and the soak's setup). About 15 minutes.
   Decided after run 1: no change, `extractedText` stays `String` ([data-model.md](./data-model.md), "The text's
   type"; pklnx/dokumentum-legacy#54, item 2).
8. **Z** (classification on, both devices; rules restored). About 2 minutes.

Results: the rows of these cases in the results table, posted on pklnx/dokumentum-legacy#31 (T-D also on pklnx/dokumentum-legacy#16, V4 open also in release.md's
M1 results); every other row is marked "optional, not run" or filled later.
**M1/M2 (run 2)** stay required before the first TestFlight build, not for this merge; they can run on a soak day.

## Run 1, full form (optional except as noted; about 3½ hours, in two or three sittings)

Order of the full form: **R0, 0, S1–S3, U1, Q** (DW1), then **C1–C6, T-A–T-C, K, L, T-D, R, C7** (DW2; T-D, pklnx/dokumentum-legacy#16's case, after L3,
so L3's trashed document is not purged before L3 is recorded; C7 last because a stalled upload could hold up the cases
after it), then **M1, M2**, then **U2, U3**, and last **Z** (classification on, both devices).
The classifier (#1 parts 1 and 2, pklnx/dokumentum-legacy#146 and pklnx/dokumentum-legacy#150) is in
this build, so the cases of run 2 join run 1 (P5 of pklnx/dokumentum-legacy#31); they are described under "Run 2" below and belong to #1's
Done-when, not to DW2.

**Classification stays off until M1.** #1's classifier fills the title, date, correspondent, type and tags of a
document nobody has edited yet. In the other cases it would write fields the case does not expect (L1–L3 measure the
text layer against an edit, not a classification). So in R0 both devices turn **Classify on this device** off, and
only M1/M2 turn it on, on A alone. Only M1/M2 use **Letter page**. Step Z turns it on again on both, at the end and
at every stop (see "Accounts and environments" for why). Two other writers run during processing with the switch
off ("Known behaviour", writers that run with classification off): the **matching rules** (pklnx/dokumentum-legacy#10) and **detection**
(pklnx/dokumentum-legacy#11). Detection finds nothing on the lab's pages without **Letter page**; the rules are made inactive in R0.

**R0 first, before anything else on a fresh launch:** open the Sync lab on both devices and, before creating
anything, write down for each:
- **V4 open** (once only, the first launch of run 1's build): the numbers of documents in the library and in the Trash
  equal those written down in "Before run 1", step 3, and the sidebar footer does not say "Sync off". Record both in
  the results row "V4 open" (a failed open falls back to a local store, "Sync off", with no data lost).
- **Matching rules** (pklnx/dokumentum-legacy#10): whether Development holds any tag, correspondent or type with a rule (the rule sheet, or
  `matchModeRaw` lines in Export state's dump other than `""`). Any rule whose words include a word of the lab pages
  (`SyncLab`, `Seite`, `Suchwort`, `auf`, `Zufall`, `syncw…`, numbers, or the letters and digits of the random line),
  and any rule with a regular expression, gets the match mode **None** for the run (in the app's rule sheet, on one
  device; it syncs); write each such record with its original mode and pattern into the R0 row. They are restored
  after the run's final Z (not the Z at every stop).
- "Re-queue flag" (set or not set). The launch's pass runs before the lab opens, so this normally reads "set".
- The "Last run" line, in particular `requeued N`: what this launch's pass re-queued. A later run replaces the line,
  so read it first. Records that sync imported before the lab opened may already have started such a later run, so
  the line can show `requeued 0` although the launch's pass re-queued documents; the expectation below (documents
  end `done` with text) decides, not this line alone.
- Then turn **Classify on this device** off on both (answer the question with **Write**). The line "Classification"
  reads `off`.
- Let both apps run with the store loaded. Expected: every document a step-3 build imported before this run (the
  Mac's documents of 2026-11-11, if any) ends `done` with text on both devices. If neither device re-queued them
  (`requeued 0` on both, and the documents stay without text), record that as the N-e case occurring for real.

**0, preflight**
1. Both apps start; the footer leaves "Checking iCloud…" within a minute.
2. The Sync lab's event log shows setup, import and export events. If it stays empty, the notification is not posted
   under SwiftData: record it ("last synced" cannot work then; a follow-up).
3. The Mac syncs at all (a text document created on the Mac appears on the iPhone). If not, and the Console shows a
   network denial, the sandboxed Mac needs `com.apple.security.network.client`: record it, run step Z and stop; that
   is a follow-up change with its own review.
4. **Dates in the dump.** Once that document is `done` on both, **Export state** on both (Dates: *round to nearest
   ms*) and compare the hashes (**Copy hash**).
   - Equal: keep *round to nearest ms* for the whole run.
   - Not equal: **Copy dump** on both and compare that document's date lines (`createdAt`, `modifiedAt`,
     `documentDate`, `processingClaimedAt`). If they differ by exactly 1 ms and nothing else differs, CloudKit
     truncates: switch **Dates** to *truncate to ms* on both and export again. If the hashes are now equal, use
     *truncate to ms* for the whole run and note it in the results. If they still differ, or other lines differ,
     record it, paste both dumps into the results comment and continue: the cases are then compared by the entity
     lines that do not carry dates (the session compares the pasted dumps).
5. Optional: **Initialize CloudKit schema** on one device and a look at the CloudKit Console (Development).

**S1–S3, documents and metadata (DW1)**
- **S1:** A creates a *text document* with 3 pages, tags "Rot, Blau", correspondent "Stadtwerke" and type
  "Rechnung". On B: record when it appears, whether "Still downloading" showed, and in which order the file,
  thumbnail and text arrived (the row's "Read text, file and thumbnail" shows which exist). Expected: equal dumps
  once both are `done`.
- **S2:** B changes the title and removes one tag. A shows the change. Equal dumps.
- **S3:** B uses **Delete directly** on the S1 document. A no longer lists it, and its file, thumbnail and text are
  gone (A's repair line: no new orphans). Equal dumps.

**U1, status:** after S1 both footers show "iCloud sync on · last synced …"; the "iCloud Sync" detail's download and
upload times move with each step.

**Q, search after a remote import (pklnx/dokumentum-legacy#7 M2, pklnx/dokumentum-legacy#123 N-b).** Use the library's search field (the Sync lab's probe gives the
same answer and the index state).
- **Q1:** A creates a text document; copy its word W1. Once B's Sync lab shows it `done` with text, B (not relaunched)
  finds W1 within a minute.
- **Q2:** A (not relaunched) finds W1: the local history path on a mirrored store.
- **Q3:** A creates a *scan-like document* (2 pages); its word is found on A and on B without a relaunch once both show
  it `done` with `vision`.
- **Q4:** B adds a new word W2 to that document's title; A finds W2 without a relaunch.
- A miss: record the "Search index" line (state and last history error) of the device that missed.

**C1–C6, conflicts (DW2)** (each on a fresh text document both devices show `done`; C7 comes after R):
- **C1, different fields offline:** both offline. A changes the title; B changes the date and the inbox flag. Both
  online. Expected: A's title and B's date and inbox flag on both.
- **C2, same field offline:** both offline. A sets the title "A", then B sets "B" (later by the clock). A online
  first, then B. Then the same with B online first. Record which title wins each time: by edit time or by export
  order.
- **C3, to-many:** both offline; A adds tag "X3", B adds tag "Y3" to the same document. Both online. Expected: both tags
  (record if one is lost).
- **C4, delete against edit:** both offline; A deletes the document directly, B changes its title. Both online.
  Record the result on both (gone, or back with B's title).
- **C5, same-name metadata:** both offline; both create the correspondent "Kanzlei C5" (Metadata section) and
  assign it to different documents. The name must be new: no earlier case may have created it, because creating a
  name that exists returns the existing record, and then there is nothing to merge. Both online, then **Run repair
  now** on both. Expected: one live "SyncLab-Kanzlei C5" with both documents on both devices, the other a tombstone
  (repair line: tombstones +1 on both); equal dumps.
- **C6, concurrent tag moves:** create tags "X6" and "Y6" on A, wait until B has them. Both offline; A moves X6 under
  Y6, B moves Y6 under X6. Both online, **Run repair now** on both. Expected: no cycle, the same tag at the top on both;
  equal dumps.

**T-A–T-C, the trash across devices (pklnx/dokumentum-legacy#3)**
- **T-A:** A moves a document to the trash; B shows it in the trash. B restores it; A shows it back.
- **T-B:** A empties the trash with the Sync lab's **Empty lab trash** (Documents section; it deletes only lab
  documents, so nothing else in the trash is lost); B no longer has the document or its file.
- **T-C:** B offline restores a trashed document; meanwhile A empties the trash, again with **Empty lab trash**; B
  online. Record the result on both.
- The app's own Empty Trash (Trash list) would also delete every other document in the trash; it is not used in the
  protocol.

**K1–K3, claims across devices (pklnx/dokumentum-legacy#4 M4).** The Mac (A) runs with `-ProcessingTakeoverSeconds 120`; check it first.
- **K1:** B turns on **Hold processing on this device** and creates a *scan-like document* with 5 pages. Once A's
  Sync lab lists it with B's claim, close B from the app switcher (the hold ends with it). After 2 minutes A shows
  A's claim, processes it (it ends `done` with `vision` and a layered file) and B, when reopened, shows the same.
  Expected: repair line `two texts 0` on both; equal dumps. Turn the hold on **before** the import: a "Processing
  documents" task asked for before the hold, or a hold turned on while such a task runs, makes no progress until the
  system ends it (harmless; it shows as a stalled progress line on the iPhone).
- **K2:** as K1 with 20 pages, but B is reopened (without the hold) while A is still processing. Expected: one text
  record, equal dumps, one device's result on both. Record B's "Last run" line (did B start a stage before A's claim
  arrived, and was its result dropped: "dropped 1").
- **K3, double processing:** B (no hold) creates a scan-like document online, goes offline at once and is closed. A
  takes over after 2 minutes and finishes. B is reopened, still offline, and processes it with its own claim. Then B
  online. Expected: `done` on both, one text record, equal dumps; record whose text and file remain and whether the
  two texts differed (text hash on each device before B went online).

**L1–L3, text layer against a metadata edit** (scan-like documents without the letter page; classification off on
both, and with R0's rules inactive and no letter page the rules (pklnx/dokumentum-legacy#10) and detection (pklnx/dokumentum-legacy#11) find nothing, so A's
processing writes only the text, the layered file, `pageCount`, `fileSize`, `textSource` and the state, never the
title, date or metadata; if A's row gains a correspondent, type, tag or date anyway, record it with the Metadata
section's list: a record with a rule points to the rules, a correspondent new on A to detection)
- **L1:** A turns on the hold and creates a scan-like document. Once B shows it (`pending`, A's claim), B goes
  offline. A turns the hold off and processes (A shows `done`, `vision`, layered). B, offline, changes title, date and
  a tag. B online. Expected on both: B's title, date and tag; A's file, text, pages, file size, `vision`, `done`.
- **L2, the other export order:** A creates with the hold on. Once B shows it, A goes offline. B changes the title
  (online). A turns the hold off and processes offline. A online. Same expectation; if B's title is lost, CloudKit
  exported A's whole `Document` record, not its changed fields: record it.
- **L3:** as L1, but B moves the document to the trash while offline. Expected: in the trash on both, with A's file
  and text kept.

**T-D, the trash purge across devices (pklnx/dokumentum-legacy#16; after L3, about 25 minutes).** Checks what the purge's tests cannot: that
the import event arrives with its own store's identifier and start time, that a restore on the other device wins
over a purge, and that a purge propagates with its file. A is the Mac (it purges), B the iPhone.
- **Setup:**
  1. The Trash on both devices holds only lab documents. Restore every other trashed document with the app's own
     restore (Trash list, before the argument is set), and write each one's title into T-D's results row: the short
     rule below would purge them. Lab documents still in the trash (L3's and any others) are purged with T-D; that is
     expected. A non-lab document trashed more than 30 days ago is no longer listed in the app's Trash, and no restore
     brings it back (the cutoff refuses it): look for it in the Sync lab's Documents list (a `[trash]` row without
     "lab"). T-D purges such a document before its day 37; write its title into the row too.
  2. **Only A** gets `-TrashRetentionMinutes 2`: in Xcode's scheme (**Edit Scheme… › Run › Arguments**, next to K's
     argument) and a relaunch through Xcode's Run, or from Terminal
     `open -n <path to Dokumentum.app> --args -TrashRetentionMinutes 2 -ApplePersistenceIgnoreState YES`; a launch
     from the Dock does not carry it. A's Sync lab reads "Trash rule: 2 min". **B keeps the 30 days** (its line reads
     "30 days"), so B's offline restore in (a) is never refused. The scheme is shared: while the argument is in it, B
     is started from its home screen, never through Xcode's Run. A restore refused on B ("Restored: 0") means B runs
     with the argument: check how B was launched, relaunch it from its home screen and repeat (a).
  3. With n = 2 on A: a document expires 2 minutes after its move, its purge time is 4 minutes after the later of
     the move and A's first sighting, and A purges only after an import of its own store that started at least 6
     minutes after the move (data-model.md, the purge's "Debug only" item).
- **(a) A restore on B wins over a purge on A.**
  1. A moves a lab document to the trash (note the time).
  2. B, offline, restores it before A's expiry time (2 minutes after the move; B's own 30 days would not refuse a
     later restore, which only shortens the margin). Bring B online before A's purge time (4 minutes after the
     move), and wait until B's export has ended in B's event log.
  3. Relaunch A offline after the purge time plus the margin (at least 6 minutes after the move). "Purged 0" in A's
     "Trash purge" line is expected here and proves nothing: A is offline, sees no import of its own store, and the
     gate stays shut. Record the line's `trashed` and `waiting` counts: they show whether A had already imported B's
     restore before it went offline (the document not counted) or not.
  4. Bring A online and let it import. Expected: the document of (a) stays restored on both devices; equal dumps.
     This step is the evidence of (a). A's "Trash purge" line may count purged documents here: those are lab
     documents still in the Trash from earlier cases (L3's at least), purged by this first import; they do not count
     against (a).
- **(b) A purge with no restore.**
  1. A moves another lab document to the trash. No change on B.
  2. Relaunch A (online) at least 6 minutes after the move, so that A sees an import of its own store that started
     after the purge time (if no import event shows on A, change a title of another document on B to cause one).
  3. Expected: the document is purged on both devices, together with its file (the row is gone on both; A's repair
     line shows no new orphans); equal dumps.
  4. If nothing is purged, copy A's "Trash purge" line into the results row: the mode (`importGate`), the store
     identifier (not "none"), the last own-store import (later than the move plus 6 minutes), the last run's counts
     (`due`, `waiting`) and the next wake tell a shut gate, a time not reached and a wrong identifier apart; the event
     log shows whether A's import events carry *this store*. This is the device check of the purge's store
     identifier (data-model.md, "The import gate").
- **Right after T-D:** remove the argument from A's scheme (or launch without it) and relaunch A; its "Trash rule"
  reads "30 days" again. Then move the documents restored in step 1 of the setup back to the Trash with the app (they
  start a new 30 days) and note that in the row.

**R1–R2, re-queue across devices (pklnx/dokumentum-legacy#6)**
- **R1:** A creates 3 *legacy documents*. Once B shows them, press **Reset re-queue flag** on both and relaunch both
  within a few seconds. Expected: all three `done` with text on both; equal dumps; `two texts 0`. Record which device
  processed each (the claim) and whether any was processed twice.
- **R2:** B offline. A creates 3 legacy documents. B resets its flag and is relaunched (still offline; its pass runs
  on a store without them). B online. A resets its flag and is relaunched. Expected: A re-queues and processes all
  three; B never claims them; text on both.

**C7, size (last of DW2)**
- On a `done` lab document, **Write large text** with 2 MB; separately, create a *large file*. Record whether both
  arrive on the other device (text length and file hash in "Read text, file and thumbnail"), how long they took, and
  any failed event codes. The result decides whether the 500,000-byte text cap can be lifted (a follow-up issue, not
  this part).
- **Recovery before M1:** wait until neither event log shows an event `running` (at most 15 minutes). Then change a
  title on A and check that B shows it, and the other way round. If an export keeps failing (the same failed event
  repeating), use **Delete directly** on the two C7 documents on the device that wrote them, wait for the event log
  to settle and check both directions again. Record what was needed. If sync still does not recover, record it, run
  step Z and stop the run here: M1/M2 and U2/U3 then run in another sitting.

**U2, U3, the status under failure (last)**
- **U2:** A offline; change a title on A. Record what A's footer shows (the mirroring may just wait without an error).
- **U3** (P4 of pklnx/dokumentum-legacy#31: in the **iOS simulator on the maintainer's Mac, signed in to the Dev account**, never the maintainer's
  own; the iOS simulator runtime must be installed there first; the app running the whole time):
  1. Sign out of the Apple Account in the simulator's Settings: the footer shows "No iCloud account: documents stay on
     this device".
  2. Sign in again to the same Dev account: the footer shows "iCloud sync on".
  3. Sign out, then sign in to a **second** test account: the footer shows "iCloud account changed". This needs a
     second Apple Account that is not the maintainer's own; without one, step 3 is recorded as not run.
  4. Record what happened to the local documents after each step (kept, removed, re-downloaded).

**Z, classification on, both devices (closing step; also at every stop)**
- On the Mac and on the iPhone: open the Sync lab, turn **Classify on this device** on (answer the question with
  **Write**) and check that the line "Classification" reads `on`. Instead of the lab's toggle, the app's own switch
  works too: Settings › Suggestions, "Suggest metadata with Apple Intelligence" on (on the Mac ⌘, , on the iPhone the
  gear in the sidebar); the lab's line then reads `on` as well. Record it in the results row Z, for both devices.
- Run it at the end of run 1 and before every stop: at the end of a sitting, after step 0 stops (entitlement), after
  C7's recovery fails, when M1/M2 are stopped or skipped, and before closing the apps for any other reason (for
  example the end of the day). **After a crash** of either app, relaunch both apps and run Z before anything else;
  the run continues afterwards as a later sitting does. A later sitting turns it off again on both before its first
  case.
- The line "Classification" reads the stored setting again every second, so it also shows a change made in the
  app's settings.
- **After the run's final Z only** (not the Z at every stop): give each rule that R0 set to **None** its original
  mode again, from the R0 row, and note it there. A sitting that ends with rules still inactive does no harm.

## Run 2 (M1, M2; about 30 minutes, run within run 1 on this build)

Classification against an edit on the other device (#1 M3, its review N1, Done-when item 3). It needs a build in
which the processing queue classifies, which is #1 part 2 (pklnx/dokumentum-legacy#150); with #1 part 1 alone no document is ever
classified. Both are on `main` and in the part-2 PR head, so M1 and M2 run within run 1, after R and before U2/U3 (P5
of pklnx/dokumentum-legacy#31); if they are skipped there, run step Z anyway, and M1/M2 run before the first TestFlight build. No takeover,
so no launch argument.
That A classified shows in A's Sync lab: "Last run" reads `classified 1` right after that run, and the document's row
gains the suggested correspondent or type. If the row stays without suggestions (the on-device model unavailable on
A), record that, stop the case (also M2 if M1 stopped), turn the switch on again on B as below, and continue with
U2/U3; step Z still closes the run.

**Before M1:** on A only, turn **Classify on this device** on (the line reads `on`); B stays off, so B never
classifies. After M2, turn it on again on B too, so both devices are back at the default.

- **M1:** A turns on the hold and creates a *text document* with **Letter page** on (its first page reads like a
  letter: "Stadtwerke Musterstadt", a date, an amount). Once B shows it, B goes offline and changes the title. A turns
  the hold off; A extracts the text, classifies it (empty fields filled) and exports. B online. Expected: B's title on
  both; A's other suggestions (correspondent, type, date, tags) kept.
- **M2, the reverse export order** (the loss case of N1): A creates with the hold on (again with **Letter page**).
  Once B shows it, A goes offline. B changes the title (exported). A turns the hold off and classifies offline, not
  having seen the edit, and fills the title. A online. Expected: B's title on both. If A's suggested title wins on
  both, "never overwrites an edit" does not hold across devices: the coordinator's follow-up for #1 applies (a synced
  per-field marker in a new schema version); record it here and on #1.
- **pklnx/dokumentum-legacy#10's bulk run (N5 a):** "Apply Matching Rules to All Documents…" fills empty fields across the whole archive in
  the same way, so an edit on the other device that has not arrived yet can be overwritten by it too (matching.md,
  "Matching rules", Two devices). M2's result answers for it: if A's title wins there, record it on pklnx/dokumentum-legacy#10 as well.

## Results

Filled from the runs (run 1, short form, on the pklnx/dokumentum-legacy#155 head, 2026-11-18: maintainer's report on pklnx/dokumentum-legacy#31; rows left empty were optional and not run; only the R0 and 0 hashes were read from both devices' dumps, for S1, S2, C2 and C4 the maintainer stated both were equal, and for T-A, T-D, C7 and Z one value was given for both). One row per case; the dump columns hold the first 12 characters of each device's `dump sha256`.

| Case | Build | Date | Expected | A (Mac) | B (iPhone) | Dump A | Dump B | Notes |
|---|---|---|---|---|---|---|---|---|
| R0 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | flag and last run read, classification off, rules inactive | re-queue flag set, last run `requeued 0`, classification off | same | `5b4b6c7469d2` | `5b4b6c7469d2` | no matching rules in Development; the three documents of 2026-11-11 `done` with text |
| V4 open | pklnx/dokumentum-legacy#155 head | 2026-11-18 | counts as before, footer not "Sync off" | 28 documents, Trash empty, "iCloud sync on · last synced now" | same | `5b4b6c7469d2` | `5b4b6c7469d2` | all eight entity hashes equal |
| 0 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | footer leaves "Checking iCloud…", events, equal dumps | import and export events `ok`; lab text document `done` on both | one lab document created here too | `3c97e8318d54` | `3c97e8318d54` | passed, *round to nearest ms* |
| S1 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | document with metadata arrives, equal dumps | created (3 pages, 2 tags, correspondent, type) | arrived with file, thumbnail, text | `a2f9985fee65` | `a2f9985fee65` | passed; timing not recorded |
| S2 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | B's title and tag change show on A | shows both | changed title, removed a tag | `6bf0a9766d0c` | `6bf0a9766d0c` | passed |
| S3 | | | | | | | | |
| U1 | | | | | | | | |
| Q1–Q4 | | | | | | | | |
| C1 | | | | | | | | |
| C2 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | record which title wins | round 1 "B", round 2 "A2" | same | equal, not recorded | equal, not recorded | **the device that exports last wins, not the later edit** |
| C3 | | | | | | | | |
| C4 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | record the result | document gone | document gone | `6d00fa84a8b5` | `6d00fa84a8b5` | the delete wins over the edit |
| C5 | | | | | | | | |
| C6 | | | | | | | | |
| T-A | pklnx/dokumentum-legacy#155 head | 2026-11-18 | trash and restore arrive | trashed; restored by B arrives | restored | `4f274290f894` | `4f274290f894` | passed |
| T-B | | | | | | | | |
| T-C | | | | | | | | |
| K1 | | | | | | | | |
| K2 | | | | | | | | |
| K3 | | | | | | | | |
| L1 | | | | | | | | |
| L2 | | | | | | | | |
| L3 | | | | | | | | |
| T-D | pklnx/dokumentum-legacy#155 head | 2026-11-18 | (b) purged on both with its file, no new orphans | row gone; Repair all 0 | row gone, also from the Trash | `a5fcdd5822a9` | `a5fcdd5822a9` | (b) passed; details on pklnx/dokumentum-legacy#16; purge line read after a later run |
| R1 | | | | | | | | |
| R2 | | | | | | | | |
| C7 | pklnx/dokumentum-legacy#155 head | 2026-11-18 | record whether the 2 MB text and the large file arrive, how long, failed codes | written 10:53 | both arrived after about 2 minutes, no failed events | `434e44304202` | `434e44304202` | hash read once, after Z; text length and file hash on B not read (equal dump hashes cover both by length and SHA-256); whether A stored the full 2 MB or a capped text not recorded |
| M1 | | | | | | | | |
| M2 | | | | | | | | |
| U2 | | | | | | | | |
| U3 | | | | | | | | |
| Z (classification on, both) | pklnx/dokumentum-legacy#155 head | 2026-11-18 | classification on, both | on | on | `434e44304202` | `434e44304202` | no rules to restore |

Where each result goes besides this table: K onto pklnx/dokumentum-legacy#4 (M4), R onto pklnx/dokumentum-legacy#6, Q onto pklnx/dokumentum-legacy#7, M onto #1, T-A–T-C onto pklnx/dokumentum-legacy#3, T-D
onto pklnx/dokumentum-legacy#16, "V4 open" into release.md's M1 results; DW1 and DW2 onto pklnx/dokumentum-legacy#2 through pklnx/dokumentum-legacy#31's part-2 PR.
