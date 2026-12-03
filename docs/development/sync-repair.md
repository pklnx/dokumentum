# Sync status and repair

The sync status, the repair, concurrent saves and copied records. Until the split of `index.md` (pklnx/dokumentum-legacy#292) this was part of "Data model and sync".
The other topics: [index.md](./index.md).

**The second fallback's take-over** (pklnx/dokumentum-legacy#54 item 11; parts 1–3, wired into the app by part 2) uses the backup
import's gate and row-state guard. Each committed group reports only the instanceIDs it inserted; a member skipped
because sync supplied its instanceID or id receives no take-over evidence. Inspection compares content, never
relative edit dates, so a repair touch of the primary cannot hide an edited fallback document. One actor serializes
record changes without suspension between read and atomic write. A failed record write stops before the next group,
leaving at most one saved group unrecorded. Extra-copy residuals also include missing/damaged evidence, unlinked-blob
assignment, and metadata renames; [data-model.md](./data-model.md#inspecting-and-taking-over-the-second-fallback)
describes them. The release (part 3) deletes rows of the fallback file only, never of the archive, and none of the
repair's passes binds to the fallback's container; its steps read the archive's target row again in a fresh context,
so a repair, the trash purge or the dedupe removing that row between the gate and the step keeps the fallback's copy
(it is offered again). It waits for two observed successful exports of the archive's own store in two launches.

**The sync status** (pklnx/dokumentum-legacy#31, part 1). The sidebar footer shows one line for every store, on the iPhone and the Mac,
and activating it opens "iCloud Sync" (a popover on the Mac, a sheet on the iPhone: the line, the account, the
last download and upload, and a problem's CloudKit code such as "CKError 25"). A store that does not sync shows
its own "Sync off: <reason>" (`StoreSyncOffReason`, identifier `sidebar.syncOff`). A CloudKit store's line
(`sidebar.syncStatus`) comes from `CloudSyncMonitor` (DokumentumCore), which feeds Kit's `SyncStatusReducer` with the
mirroring's events (`CloudSyncEvents`, also the repair's source) and with the account
(`AccountStatusProviding`; the `CKContainer` adapter is created only for a CloudKit store). Kit's `SyncStatusLine`
picks the line by priority: storage full > account changed > sync off (no account, restricted, temporarily
unavailable, could not determine) > "Checking iCloud…" (until the first account answer or ended event) > offline >
reset > other problem > on, with the later of the last import and export. The account is asked at start, after
`CKAccountChanged` and `NSUbiquityIdentityDidChange`, when the scene becomes active and after a failure with code 9 or
36; an answer to an older request is dropped. "iCloud account changed" means a non-nil `userRecordID` that differs
from the last non-nil one of this process, so a switch (A → no account → B) shows at the sign-in, and a switch while
the app does not run is not shown. The monitor keeps the last 50 events in memory and changes no data.

**The repair.** `RepairPlanner` (DokumentumKit) decides, `DokumentumCore/Repair/` carries it out on the store:
re-point references to tombstones, merge same-name metadata into tombstones, break tag cycles, relink early
blobs, revive tombstones; it never deletes (plan of pklnx/dokumentum-legacy#2, "Repair passes"), **except the dedupe**, pass 6, which deletes
copies of one document and nothing else ("The dedupe (apply)" below; metadata is still never deleted, its copies
included: "Metadata copies" below). A merge re-points the documents of every copy of its loser (pklnx/dokumentum-legacy#331).
`RepairScheduler` runs it at launch,
after debounced store changes (`StoreChangeObserver`) and at the end of a CloudKit import of its own store,
only for stores on disk, off the main thread. A run reads a light snapshot once to plan (no linked blob is
loaded; `RepairSQLTests` checks the SQL under `swift test`), and saves once per pass that changed something and
never otherwise. Each pass re-reads only the records it writes and re-checks every operation on that read (I6).

**Pass 4 on a store that syncs** (pklnx/dokumentum-legacy#408; Kit `RelinkSettle`, `RepairPlanner.relinkBlobs(in:relinkable:)`). A blob
names its owner only by `documentID`, which is the document's `id`, and copies share the `id`; no field of a blob names
the row it was made for, so the link is the only record of ownership. Pass 4 therefore cannot tell "this blob's
document has not arrived yet" from "this blob's link was lost", nor which copy a blob belongs to. Linking at once on a
guess can pair two stores' blobs differently, and pass 6's cascade then deletes a kept document's blob on both devices
(second review of pklnx/dokumentum-legacy#407, B1; "Residuals" below). So **on a store whose dedupe mode is `.importGate`** (a CloudKit store,
also while the dedupe's CloudKit switch is off: the wait reads `DedupeGate.relinkMode`, never `effectiveMode`; this
applies before 3e), **and on the synced file opened without the mirroring** (pklnx/dokumentum-legacy#416, below), pass 4 links an unlinked
blob only once it **could have linked it**, on this device, for the settle length, and a successful import started
after that:
- a blob holds a sighting only while a free document of its `documentID` and kind exists (a document that holds no
  blob of that kind; `RepairPlanner.freeDocuments(of:in:)`, the helper `relinkBlobs` serves from, so the two cannot
  disagree). A blob with no free document (a stray second thumbnail, a blob a re-pairing or an old build's relink left
  over) holds none, and an earlier one is dropped;
- the sighting's fingerprint is its kind, its `documentID`, the sorted `instanceID`s of its free documents and the
  sorted per-device keys (`DedupeKey`) of **every** document row of its `id`, copies of one `instanceID` included, from
  the planning read (no new SQL), length-prefixed and hashed with SHA-256 as the dedupe's. Another set of free
  documents, or any row of the `id` that arrives or goes (and so a copy that becomes the pick by arriving), starts the
  wait again. An edit does not, even one that makes another existing copy the pick (`CopyOrder.pick` reads
  `modifiedAt`): that row was in the store for the whole wait, and pass 4 reads links, not fields;
- it is released by the dedupe's gate (`DedupeSettle.mayGo`): the last successful import started at least the settle
  length (seven days, the Debug `-DedupeSettleMinutes` override included) after the sighting. An `id` and kind waits
  while any of its unlinked blobs waits, so the oldest candidate still wins (I5);
- **the synced file opened without the mirroring** (pklnx/dokumentum-legacy#416): a CloudKit choice whose store opened `.local`
  (`ArchiveStore.makeContainer`: the CloudKit open threw, and the same file opened locally) is `.never` for the dedupe
  and the purge, but pass 4 decides there by the `.importGate` rule with **no import start**
  (`DedupeGate.holdsRelink`, `relinkMode`, `relinkImportStart`). It links nothing, its blobs count as waiting
  (`relinkWaiting`), and its sightings are kept and refreshed, as the dedupe and the purge keep theirs on that launch.
  Whether or not such a launch writes sightings, time on it counts toward the wait as time with the app closed does: a
  sighting's `firstSeen` is wall-clock, so an older one ages through that launch. Writing them decides only whether a
  blob first seen there starts its wait then or at the next CloudKit launch. No row arrives on that launch, and the
  release still needs a later successful import, so what remains is (i′), as for time with the app closed;
- **the hold follows the file, not `decide`** (B1 of the second review of pklnx/dokumentum-legacy#417): it is set for a CloudKit choice on the
  synced file (opened `.local` or `CloudKit`) whenever the dedupe's mode is not `.importGate`. Besides the launch above,
  that is a launch with a `-UITest*` argument that leaves the CloudKit choice on the synced file: `decide` gives it no
  mode, so it keeps no sightings, but with the store opened as CloudKit the mirroring runs and a link would be exported
  at once. Every `-UITest*` argument is such a one in Release; in Debug all but `-UITestSeed` and `-UITestEmptyStore`
  (in memory) and `-UITestLocalStore` (choice `.local`, a temporary folder). Pass 4 links nothing there and, with no
  sightings store, never releases anything on such a launch;
- `.noGate` (a local store) and `.never` (tests, in-memory stores, a `-UITest*` launch on a store of its own, the
  local fallback's own file `Dokumentum-local.store`, which no CloudKit open uses) link at once, as before pklnx/dokumentum-legacy#408. The
  local fallback keeps linking at once (the maintainer's decision of 2026-11-23 on pklnx/dokumentum-legacy#416): a link there never reaches
  CloudKit.

**When the wait ends, and when it does not.** It ends only in a run of a session that has had a successful import of
this store that started **at least** the settle length after the sighting: at least seven days, with no upper bound. It
does not end while imports do not succeed (signed out, an account problem: `lastImportStart` lives for one launch), on
a store without an identifier, in a run without a sightings store, or on a hold launch (the synced file whose mode is
not `.importGate`, pklnx/dokumentum-legacy#416: no import start counts there); and it starts again whenever the free documents
change or a row of the `id` arrives or goes, the dedupe's own delete of a loser included.

Why it is safe: an early blob's own document arrives with its link through the mirroring; within the settle's bound it
arrives before the wait ends, and a copy that arrives meanwhile, of another `instanceID` or of the same one, starts the
wait again, so pass 4 never links to a document that was not free for the whole settle. **What remains** are the
settle's open causes, which apply to the wait as to the dedupe:
- (i) a document that is not on the server within the settle length; pass 4 then links after the wait, as before, and a
  link that moves restarts the dedupe's settle ("The fingerprint's text" below);
- (i′) an import that does not fetch what the server held. Here it has a sharper shape, because an interrupted download
  is what makes a candidate: a first download that is cut off leaves a blob without its document, with a sighting; if
  the device comes back more than the settle length later and that session's first successful import event does not
  bring the rest, pass 4 links then. Whether one import event completes a download is not verified ((i′) below);
- (iii) the device clock: a clock that jumps forward by the settle length releases at the next import;
- **closed by pklnx/dokumentum-legacy#416: a CloudKit choice whose store opened locally.** Before pklnx/dokumentum-legacy#416 that launch was `.never` for pass 4 too
  and linked at once on the synced file. A local write there is one persistent-history transaction of the store (probe
  P2 of the plan of pklnx/dokumentum-legacy#416), the record the mirroring exports from, so the link was expected to reach CloudKit when the
  file opens with the mirroring again (B1's precondition); not exported, it was seed 144's second shape. The export is
  not verified (no test opens a CloudKit configuration, and no device can produce the launch without a hook). Pass 4 now
  links nothing there (above), nor on a `-UITest*` launch on the synced file. An older build on this device (pklnx/dokumentum-legacy#414 or
  earlier) still links at once on such a launch. Not verified either: that the fingerprint's row keys (`DedupeKey`, an
  encoded `PersistentIdentifier`) are the same when the file opens with and without the mirroring. If they differed,
  each change between a hold launch and a CloudKit launch would restart the wait (the safe side, but longer); the
  dedupe's sightings, kept on that launch too, have the same open point;
- **the other writes on that launch.** Passes 1 to 3, processing (a row's own blobs, in the same save), user edits and
  user imports (new `id`s) decide nothing about ownership between copies. Pass 5 (no import of this store), pass 6, the
  purge and the backup import already wait or are held there. Whether those writes are exported later is the general
  question of offline writes, not a risk to 3e (Q5 of pklnx/dokumentum-legacy#416; no issue for 1.0);
- **`.noGate` on the synced file.** No repository configuration opens the synced file without the CloudKit
  entitlement: the unsigned Debug builds (`Config/Unsigned.xcconfig`) are signed ad hoc and have neither the App
  Sandbox nor iCloud keys (measured with `codesign` in the plan review of pklnx/dokumentum-legacy#416), so their `Dokumentum.store` is another
  file. If such a launch did happen (a signed Mac build whose entitlement read fails; reasoning only), it would be wider
  than pass 4: the dedupe would delete copies with no settle (`.noGate`), and the purge would run with no import gate
  (Q4 of pklnx/dokumentum-legacy#416: this sentence only);
- an older build on another device of the account ("Residuals" below).

**The cost:** a document whose link the sync really lost lacks that blob for at least seven days and until such an
import ("still downloading", and processing waits for it), where before pklnx/dokumentum-legacy#408 the next run healed it; the orphan counts
show the waiting blob meanwhile. **It rests on one assumption**, not measured: the real mirroring links an early blob
when its document arrives. If not, every document whose blob arrived first waits a week on a newly set-up device.
#41's "Dedupe" item checks it on day 1, and the reading counts only if taken **in step 2**: after the second device's
first download, once that import ended without a problem and the repair line's time is later than its end, **before
ten minutes have passed** since the download and before any later import. The check runs with
`-DedupeSettleMinutes 10`, which sets pass 4's wait too, so from step 3 on pass 4 itself links every blob that waited,
and orphans 0/0/0 then prove nothing. The reading: orphans 0/0/0, no document "still downloading", and over the whole
check no repair run applied a relink (the log line `Repair run: applied [… relink N]`, with `relink waiting N`). A
folder of a few documents arriving in one import says little about a large first download; the check also notes
whether that download showed as one import event or several. The repair's log line and its report count the blobs that
wait (`relinkWaiting`).

**After the wait, and on local stores, pass 4's rule for copies stays as before** (review N6 of the plan of pklnx/dokumentum-legacy#408): it
links to the first free row in keeper order among the picks, also when a hidden copy of that `instanceID` already links
a blob of that kind (S1's I5 seeds under `.noGate`, "Passes 1 to 5 on copies" below), and never to a hidden copy that
lacks one. One store cannot lose a kept row's blob that way (two rows never link one blob there), and on a CloudKit
store the wait means it happens only beyond the bound.

**Concurrent saves (I6).** A `ModelContext` that saves over a row another save changed since it read it writes
back the whole row, every field, not only the ones it changed (measured on pklnx/dokumentum-legacy#56: Core Data re-selects the row on
the optimistic-locking conflict, and the `UPDATE` sets every field the stale object holds). So the repair never
writes over a row state it has not read: right before a pass saves, it reads the rows it changed (inverse-only
rows included) and the records its operations name in another context and compares every field with what it
read. If one differs, the pass writes nothing and the next run, which that save triggers, plans again. Nothing
is ever written to undo. Residual window: a save to one of those rows that commits between that check and the
pass's commit is overwritten in that row. Measured on 2026-11-07 in pklnx/dokumentum-legacy#56's review (`swift test` debug build, from the check's start
to the pass's `didSave`, 3,000 documents in two correspondents' halves): about 0.06 s for a merge moving 300
documents, and 0.24 to 0.40 s for one moving 1,500, with one to five tags per document, depending on the data
and the machine's load (review A measured 0.40 s). It grows with the rows the pass writes, never with the archive.
A document's file, thumbnail and text links are part of its row (by identifier, without loading the blob), so a
link another save makes in the window is seen. The external-storage data of a relinked blob is not compared.
Also not re-checked: records inserted in the window. A revived tombstone whose chain end arrives just then, or a
document that newly points at a merge's loser, is left for the next run, which merges or re-points it; nothing
is lost, but the keeper can differ from the one another device chose until both converge. Pass 4's wait (pklnx/dokumentum-legacy#408) is
decided on the planning read and not checked again before pass 4 saves: the save's check re-reads the blob and the
target document (I6), not the other rows of the `id`, so a copy that arrives between the planning read and the save is
not seen in that run (the window is one run; the dedupe's G-cas covers the same window for its deletes).

Repair tests seed a `RepairSnapshot` into a store on disk (`RepairStoreFixtures.swift`) and check
`RepairInvariants` and that the store ends where the planner's simulation ends (`CheckedRepair`). `CheckedRepair` checks
the dedupe apart (`DedupeInvariants`, below).

The check before the save (`RowState`, `RowState.read`) lives in `DokumentumCore/Store/RowStates.swift`, one copy for
both background writers: the repair and the processing queue. `RowStateTests` pins its fields against the schema.
**Copies sharing an `instanceID`** (a copied record; the importer makes two when two devices import one folder) are met
by **one pick** (#32, part 1b-W, pklnx/dokumentum-legacy#339): `DocumentCopies` (`DokumentumCore/Store/DocumentCopies.swift`) takes the row of an
`instanceID` that Kit's `CopyOrder.pick` names. The maintainer's decision (2026-11-21): **when copies differ, the last
modified copy is shown.** The order is the later `modifiedAt` (in whole milliseconds), then a row with a token before one
without, then the smaller token, then the place in the fetch. `modifiedAt` is touched by user edits, the trash move and
the restore, and repair changes; processing, classification, detection and matching never call `touch()`, so a copy that
was processed does not win over an unprocessed one: with equal `modifiedAt` the token decides (the maintainer confirmed
this on 2026-11-21). The repair's plan (`RepairStore.read`), its apply and check (`RepairStore.touched`, where a merge's
loser names its documents through its relationship and they are read again by `instanceID`; `RowState.read`, through
`RowRecords.fetchDocuments`), the editor, the trash, the processing queue's scan, fetches and check, the exporter, the
reminders and the duplicate check all use it, so a plan, its write and the check before the save meet the same row. The
other copy is neither written nor checked by the repair or the queue: its references stay as they are, also one to a
record that a merge made a tombstone (`SharedInstanceIDTests`). **The order across different documents stays
`createdAt`**, then the place in the fetch, **of the pick**: a document keeps the position of its pick, and processing
never runs in `instanceID` order. The order is applied in memory after the fetch, so the SQL the tests pin stays as it
is. `RowRecords.oldestFirst` is gone (pklnx/dokumentum-legacy#344, its last caller was `ThumbnailLoader`).

**The scans decide by the pick among all copies** (review B1 of pklnx/dokumentum-legacy#339). `ProcessingQueue.scan`, `ProcessingRequeue.scan`,
`ProcessingQueue.forgetCounters` and `OpenDocuments.count` keep their predicate fetch (a filter); if it returns rows, a
second fetch reads **every `Document` row** of those `instanceID`s (no blob, no prefetch, in groups of 500), and a
document is a candidate, counted or kept only if its **pick** passes. The candidate carries the pick's state, claim, trash
flag and links, so the decision, `Held` and the write meet the same row. Without the second fetch a hidden open copy (the
other copy `pending` with this device's fresh claim, which is what the importer writes) would run the whole text stage on
every run for 6 hours and then still load the PDF each run, dropping only the result write, and `forgetCounters` would drop
that document's counters on every run, so no backoff would build up. `MatchingRun.scan` stays as it is: its batch
re-checks the pick, and a miss costs no stage. **Residuals:** a hidden copy that is not `done` stays `pending` for good,
because only the pick is processed, and the list no longer shows it (pklnx/dokumentum-legacy#344); and a run on a pick whose PDF has not arrived waits
(`.noData`), as it does for a document without a file. **Measured** (2026-11-21, pklnx/dokumentum-legacy#339's PR; `swift test` debug build on
the build machine, a store on disk, 5,000 pending documents of which 500 have a copy, no blobs): the predicate fetch alone takes
about 0.11 s, the whole scan with the second fetch about 0.27 s, and `OpenDocuments.count` about 0.26 s.

**Whole milliseconds and the clock rule** (N4 and N5 of pklnx/dokumentum-legacy#339; Kit `CopyDates`). `Document.touch(_:)` writes whole
milliseconds, and `Document.init` rounds **once** and gives `createdAt`, `modifiedAt` and `documentDate` the same
whole-millisecond value, so the exact `modifiedAt == createdAt` of "never edited" (`ClassificationFields`, `MetadataFill`)
holds on every device however CloudKit rounds (equal values travel equally). `wholeMilliseconds` returns the value at or
just above the millisecond, **in exact arithmetic** (`fma` has the sign of the value times 1000 minus the millisecond, so a
value that lies below the millisecond by under 60 ns and whose rounded product shows it steps up too; the review of pklnx/dokumentum-legacy#346,
N1): truncating the reference-date value, which `Date` stores, would lose one millisecond for about a quarter of all dates
(measured on the delta plan review). The archive's date (`ArchiveDate.date(from:)`) is built
by the same function, so an original and its importer copy carry the same bits. **The clock rule:** a write on a document
with copies sets `modifiedAt` to the later of `now` and the latest copy's `modifiedAt` plus 1 ms, so a device whose clock is
behind keeps its write the pick. It covers the editor, the trash move, the restore and the repair `touch`
(`RowRecords` carries the latest date of the copies it read; `MergeApplier` stamps through it). With a sane clock the
date is exactly the whole millisecond of `now`; a document without copies gets that always. **Closed only when the writing
device holds every copy at that moment:** a device that has not received the other copy yet writes the plain `now`, and the
pick can flip when the copy arrives. `RepairPlan.apply`, the planner's simulation, keeps the raw `now`, so only the skew
case cannot use `CheckedRepair`. Trash and restore call `touch` **only on the pick**, chosen among all copies before any
filter (touching every copy would give them one `modifiedAt` and leave the token to decide); see
[data-model.md](./data-model.md), "The automatic purge".

**Residuals of the pick** (pklnx/dokumentum-legacy#339, section 8):
- **Rows from before pklnx/dokumentum-legacy#339 (legacy dates).** An original written by an older build keeps a full-precision `modifiedAt`, its
  importer copy the archive's whole-millisecond value. On the creating device both compare equal, so the token decides. On
  the other device the original comes through CloudKit; if CloudKit rounds to nearest (the one device measurement had equal
  hashes under round to nearest, [sync.md](./sync.md), "Sync lab"), it is read one millisecond later for about half of all
  dates, and the two devices then show different copies in 24.9 % of such pairs (simulated on the plan review) until the
  next edit. It needs an original and an importer copy side by side, which is rare. No date decides which row is the
  keeper; the display differs, and the dedupe's shown-copy rule (below) can read the two devices' pick differently and so
  defer on one and not on the other. Rows written by pklnx/dokumentum-legacy#339's build have no residual.
- **A tie without tokens (pklnx/dokumentum-legacy#344, reviews of pklnx/dokumentum-legacy#354).** For legacy copies without tokens that tie on `modifiedAt` in whole
  milliseconds, `CopyOrder.pick` ends on "the earlier place in the list it is given". The writers and the loaders give it
  the fetch order of the store (`DocumentCopies.pick`, `ordered`, `picks`); the list collapse gives it the list order
  (`documentDate` descending, then `createdAt`, then `instanceID`; live rows before trashed ones), because it works on the
  list's values and has no fetch order. When processing has filled the title and the date of one copy, one device can
  therefore show one copy and write the other. **Not closed in code:** copies without tokens are equal in `id`, `instanceID`
  and `createdAt`, so no value of the row tells them apart on every device; a last resort that depends on neither order
  would have to be a content field (title, date, state) that changes with every edit, or the store's own row identity,
  which is the fetch order again and is not on the list's values. Either changes the pick of every writer for this tie and
  adds a field to `CopyOrder.Copy` for rows that only an older build or a migration can still hold. It heals with the first
  edit of either copy that the writing device sees with its copies (the clock rule gives it a later `modifiedAt`), and it needs rows without a token that tie to
  the millisecond. No delete reads it; the write goes to a copy the user did not see. Pinned by no test, because a test
  could only pin the divergence. The search index has the same tie and names it in [search.md](./search.md).
- **The repair `touch` counts as "last modified".** Made on one device before the other copy arrived, it can hide a user
  edit on that copy.
- **Hidden copies are never repaired or processed.** A tombstone reference on a hidden copy stays, and part 2 (pklnx/dokumentum-legacy#336) then
  defers the pair; such groups can stay held for good ("The dedupe (apply)", "Groups held for good").
- **Mixed trash.** A document trashed on one device before the other copy arrived has a trashed pick that hides the live
  copy. When the purge deletes the trashed pick, or Empty Trash does at once, the live copy is the pick and the document
  comes back in the library. Nothing is lost; the alternative would delete a live copy ([data-model.md](./data-model.md)).
- **A serial number** is held only by the pick; "Assign Next Number" still counts a hidden copy's number
  ([library-ui.md](./library-ui.md)).
- **The readers, part 1b-R (pklnx/dokumentum-legacy#344).** Every reader follows the pick, so the list and the writers meet one copy on every
  device. **The list collapse:** `DocumentCopies.collapse` keeps one row per `instanceID`, the pick, among **all** rows,
  `.all` and `.trash` together, before the mapping (`StoreLibrarySource.read`, `SpotlightStoreReader.documents`, so the
  search metadata and the intents see the same list; the Sync lab does not read the list: its `labDocument` and `details`
  pick from their own fetch with `DocumentCopies.pick`). A document keeps the list position of its pick
  (`documentDate`, then `createdAt`, then `instanceID`, all of the pick's row). Rows that share only an `id` stay listed
  until part 3. `SerialNumberCollisions` is fed the collapsed list and keeps the **first row of an `instanceID` it is
  given**, chosen before the number filter.
  **The blob fallback** (N14, N6, N8): on each device the pick is the other device's copy for about half of the documents,
  and that copy's blobs arrive later, so when the pick's slot is empty the first other copy, in pick order, with a full one
  gives it, as the exporter does. *File:* the pick has no file or a file without data; the other copy needs a file with
  non-empty data. *Text* (`DocumentTextLoader`): the pick's text is missing or empty; the other copy needs a non-empty text
  **and** `done`; the document-level conditions (`deletedAt`, `done`, `createdAt`, the dismissed day) stay the pick's.
  *Thumbnail:* none or no data; the other copy needs data. *Spotlight contents:* each slot on its own. A copy's blob is read
  only for an empty slot of the pick; with no full slot anywhere the result is the pick's. Processing has no fallback. The
  thumbnail cache is keyed by `instanceID` and can hold the image of a copy that is no longer the pick: sound for copies with
  equal `contentHash`, and **copies with different hashes can show the other copy's image until the cache drops it**.
  **The search index** holds the text of the pick among the copies that link a text ([search.md](./search.md)). **Residual
  of the legacy dates, measured here** (`CopyListTests`): a device that holds the exact date and a device that reads it
  rounded to the nearest millisecond differ only for a pair whose importer copy has the smaller token, and then for about
  half of the dates; over pairs with either token order that is 24.9 % (24.995 % measured, the test pins 23 to 27 %). A
  truncating transfer differs the other way round, for under 0.2 % of the pairs whose original has the smaller token (the
  one-microsecond rule of the pick absorbs most losses of a millisecond). Rows written by pklnx/dokumentum-legacy#339's build have none: the edited copy is shown on both devices from 1 ms on, under
  every reading (`CopyListTests`).

**The dedupe (plan)** (#32, part 2, pklnx/dokumentum-legacy#336; Kit `Dedupe/`). Copies of one document (rows that share an `id`) are reduced to
one row by a pure planner, `DedupePlanner`. Pass 6 of the repair calls it (part 3b, pklnx/dokumentum-legacy#362; "The dedupe (apply)" below);
the sightings, the app's gate and the scheduler's import start are part 3c (pklnx/dokumentum-legacy#363; "The dedupe's gate in the app" below).
The rule is narrow on purpose: **a row is
deleted only if a row that precedes it exists in this device's view and that row already holds everything the deleted row
holds.** Nothing is written to the keeper, no blob moves, no `modifiedAt` changes, and the loser's own blobs go with it by
cascade. Everything else is deferred and counted. **Dates never change which row is the keeper, and they may decide
whether a pair is deferred.** `modifiedAt` (the shown-copy rule, condition 4b), `deletedAt`, `documentDate` and the deadline dates
are compared; a value that is off by a fraction of a millisecond can turn a delete into a deferral (or, through 4c, a deferral into a delete, when another row of the `instanceID` is then the one shown) and never names another keeper.
- **The order** is `CopyOrder.precedes`: `instanceID` first, then the token (`tiebreaker`), and a token orders two rows of
  one `instanceID` only when both have one. It is a partial order, never passed to `sort` or `min`. Where an order is
  needed (naming a keeper, the order of the operations) the planner sorts by a date-free total key: `instanceID`, then a
  row with a token before one without, then the token, then the opaque `Key`. So the plan is the same for every permutation
  of the input.
- **The keeper (B9).** For a row L the keeper is a **minimal** row of the view that precedes L: a row that nothing in the
  view precedes. It is never deleted by any plan, so a chain m ≺ K ≺ L deletes K and L, **both with keeper m**. Where
  several minimal rows precede L (two rows with a `nil` token, or equal tokens, of a smaller `instanceID`), L must pass
  every condition against every one of them, and the group is deferred as tied if it does not. A group in which nothing
  precedes anything (two `nil` tokens, or equal tokens) has no row to name keeper: it is deferred as tied. A group with two
  minimal rows is counted as tied **in the run that sees it, also when that run deletes another row of it**: no run can
  reduce it to one row, and waiting for the next run to count it would show a clean report for a group that stays split.
- **The conditions**, all of which L must meet against the keeper (the first that fails names the reason):
  1. `contentHash` equal and non-empty on both, and `originalFileName` and `sourceRaw` equal (`inconsistentGroups`). The
     importer sets the file name and the source once and `ArchiveImporter` copies them, so copies of one import always
     agree; a pair that differs came from two imports, and deleting L would lose its name or source (the maintainer's
     decision of 2026-11-22 on #38, question 2).
  2. Both rows complete, K links every blob kind L links, and **L's processing result is on K** (`incomplete`). Complete
     means the file is linked and `fileSize > 0`, and the text row is linked when `textSourceRaw` is not empty; the
     thumbnail has no field that says it exists, so the rule is only that K links one if L does. The processing result
     (B10): L has no text source, or K is `done` with the same `textSourceRaw`, `pageCount` and `fileSize`. Processing writes
     those fields and, with a text layer, the PDF, while `contentHash` is of the original bytes, so without this a processed
     L against a K that is still pending or failed would take the only OCR text with it.
  3. L's tags are a subset of K's, by `instanceID` (`lossyCandidate`).
  4. The user's fields, the ones `DocumentEditor` writes, are equal, or L is at the model default (`deferredConflict`):
     `title` and `documentDate` must be equal; for the others `""`, `nil`, `false`, `0`, or `isInbox == true` is the default
     (the deadline's day, label, set and done dates and dismissed day, the notes, the favorite flag, the serial number, the
     correspondent and the document type).

     **4b. The copy that is shown is protected** (the maintainer's decision on B1 of the first review of pklnx/dokumentum-legacy#355). The copy
     edited last is the one a reader shows (`CopyOrder.pick`, #32 B8), so L can be the copy the user edited, and a value the
     user removed on it (a tag, the notes, a correspondent, a deadline, the serial number, the favorite flag) is "at the
     default" or "a subset" in L and would come back from K if L went. So: if a reader may show L over K, and L differs
     from K in any user field or in its tags (K holding more counts), the pair is deferred (`deferredConflict`, the same
     counter: deleting L could change what a reader shows, and the planner takes no side; that is mostly different user data). If K is the copy shown, L at the default,
     or with a subset of K's tags, may go as before. "May show L" is `CopyOrder.pick` over L and K with L listed first, so an
     exact tie (the same millisecond, no token on both rows or equal tokens, possible only between rows of different
     `instanceID`) counts as shown: which of two tied rows a reader shows depends on its fetch order, and the plan must not.
     **The date decides only this deferral**: the keeper is still named by the date-free order, and no date changes which
     row is the keeper (a test checks that under every assignment of dates each operation names the keeper that the date-free order
     names).
     Residual: a copy from before pklnx/dokumentum-legacy#339 whose date one device reads a millisecond later than the other can make the devices
     disagree, one deferring and one deleting (the residual of the pick above). Part 3 does not close it: neither the
     settle nor the re-check changes how a device reads a date. The same applies to 4c below, with a worse consequence
     (see there).

     **4c. What a reader may show does not change** (`whatAReaderMayShowIsUnchanged`, judged on the whole plan, after the
     other conditions). A reader shows one row per `instanceID` (`CopyOrder.pick` among that `instanceID`'s rows; where rows
     tie, any of them may be shown) and lists every `instanceID`, so the pair check alone is not enough. It applies the one
     principle of the maintainer's decision on B1, **the shown copy is protected**, to everything a reader shows of a row
     (`DedupeSnapshot.showsWhatItShows`; an additional review of pklnx/dokumentum-legacy#355 found the last three missing):
     - the user fields and the tags;
     - **the trash state**: a reader shows the pick of an `instanceID` whether it is live or trashed
       ([data-model.md](./data-model.md), "Mixed trash"), so the document is in the library or in the Trash by it;
     - **the trash date**: another row shows what a trashed L shows only if it was trashed no earlier, so no entry leaves
       the Trash sooner. **And if L is trashed, every trashed row of the keepers' `instanceID` that the plan leaves was
       trashed no earlier than L, shown or not** (the trash clause of the keepers' `instanceID`, pklnx/dokumentum-legacy#388). A single plan
       does not need it: a reader shows only the rows shown after it, which the clauses below compare. The union of two
       plans does: two devices whose views differ by a download or a processing state, or an old and a new build, can
       together delete every row shown for the keepers' `instanceID`, and a reader then shows another row of it. User
       data, tags, bytes and the trash state chain through both plans' clauses; the trash date does not, because "not
       earlier" does not chain (case (b) of the argument in "A rule for every planner change after 3e" below).
       Without it, two devices running one build could let a merged entry leave the Trash an hour sooner
       (`DedupePlannerChangeTests` pins five ways, two of them with a sibling of L that stays in the plan that deletes
       L; oracle B reaches it). It costs few deletes: none of 9,474 rows in
       the 60,000 views of the change test, 3 of 6,170 in oracle A's groups, 1 of 36,737 in oracle B's, 0 to 2 of about
       41,000 in oracle D's (its pins moved by that much), and more only where every row is trashed at one of two
       dates (2,405 of 43,379 in 20,000 groups of `trashGapGroup`). It also covers rows that no union can show (a
       keeper, which every plan leaves, reads strictly before them); a clause limited to the others closes the gap as
       well and defers less in all-trashed groups (plan review of pklnx/dokumentum-legacy#388, N6), and was not taken, for a rule that reads
       the same in the planner and in D4;
     - **the bytes**: the same `contentHash`.

     If L may be the row shown for its `instanceID`, L may go only if three kinds of rows show what L shows: **every row
     of its `instanceID` that the plan leaves**, **every keeper before L**, and **every row that may be shown for the
     keepers' `instanceID` after the plan**, whether or not a row of L's own `instanceID` stays; and, if L is trashed,
     no row of the keepers' `instanceID` that the plan leaves was trashed earlier (the trash date above). Otherwise the
     delete is deferred (`deferredConflict`).
     - *The siblings that stay:* deleting L would otherwise show another row of its `instanceID` (a tag the user removed on
       L is back). Only the siblings the plan leaves count: a sibling that the same plan deletes is not shown afterwards,
       and holding L back for it broke I7 (first review of pklnx/dokumentum-legacy#355: K is instance 1, holds tag T and was edited last; L is
       instance 2, holds T and is shown; X is instance 2 and plain. One run deleted X, the next one L).
     - *The keepers:* where several rows of the `instanceID` are equal, the shown row passes because its sibling is equal
       and the others because they are not shown, and the whole entry would go.
     - *The rows shown for the keepers' `instanceID`:* K need not be the row a reader shows for its own `instanceID`.
       Example (probe (f) of the second review of pklnx/dokumentum-legacy#355; a test pins it): K and K2 are instance 1, K2 holds tag T and
       was edited later, so the document shows K2; L, the only row of instance 2, is plain and equal to K. Compared with K
       alone, L went, and the document then showed T again. This holds **whether or not a sibling of L stays**: a sibling
       may stay on one device only because its file is still downloading or it is still being processed there, while the
       other device deletes it, and the two plans together then remove the entry (second review of pklnx/dokumentum-legacy#355; two tests
       pin the download and the processing case).

     4c only adds deferrals, never changes the keeper, and the pair check (4b) stays.

     **4c is judged against the whole plan.** Two deletes can each leave a row of an `instanceID` and together leave none:
     with two equal plain rows S and L of instance 2 in the example, each delete alone leaves the other row, and both
     together remove the entry (f2). So the planner judges every loser by the other conditions first, then 4c on the rows
     that the remaining deletes leave. Every delete that fails is deferred and the rest is judged again until no delete
     fails. The re-check is needed: a deferred row stays, and may differ from a shown sibling that passed while it was
     counted as gone (a test pins it: two tied rows of one `instanceID`, one equal to K and one not; both stay). In (f2), S,
     the row shown, is held back and L goes.
     **All failures of a round are deferred at once.** That is a choice, not a safety need: a round then reads only the
     set of deletes, never an order among them. Deferring only the first failure (in the date-free total order) passes the
     same oracles and deleted one row more in 40,000 random groups. **Which rows are deleted depends on neither the input
     order nor the `Key`**; among tied keepers, the `Key` names the keeper in the operation. **I7 holds: one run leaves
     nothing to do**; the plan applied, a second plan is empty.

     Without the trash state, the trash date and the bytes, a plan on one full view could move a visible document into the
     Trash (a trashed sibling of K, edited later, is shown for the keepers' `instanceID`), bring a trashed one back (a live
     sibling of the shown trashed row stays), show other bytes (a sibling with another hash stays), or shorten a retention
     (a sibling trashed earlier stays). Tests pin each case.

     **Three oracles** in the property test, 40,000 random groups each, check the rule: (A) on one view, no plan changes
     what a reader may show for an `instanceID` (the user data, the trash state, a trash date not earlier, the bytes), and
     where an entry goes, the keepers' `instanceID` shows what it showed. **A and B compare for equality, not for a
     subset** (part 3a, open point 1): where an entry keeps rows, the set of what a reader may show after the plan must be
     the set it may have shown before. A subset check let a plan that lost one state of the set through (without the
     re-check of 4c's rounds, the strict oracles find 11 groups in A and 3 in B on pklnx/dokumentum-legacy#367, and the subset check
     found none);
     (B) two devices whose views differ by a row still downloading its file or in a processing state: the union of both
     plans' deletes, applied to the true rows, changes nothing a reader may show; (C) I7. Their generators reach probe (f),
     the first review's I7 case, the second review's download and processing splits, and an `instanceID` with a live and a
     trashed row, with two trash dates and with two hashes, and assert that they do. **Oracle B has a third source of
     groups** (pklnx/dokumentum-legacy#388), `trashGapGroup`: every row trashed at one of two dates, the keepers' `instanceID` with three rows
     that are plain, in a processing state or of another source, and one of them lagging on one device. Over 20,000 such
     groups the union changes nothing, and the test asserts that the rule without the trash clause of the keepers'
     `instanceID` (`DedupeFrozenRule388`) would make the entry leave the Trash sooner in at least 20 of them (41
     at seed 3881). 20,000 more groups (seed 3883) give the deleted row of instance 2 a sibling that is plain, in a
     processing state or of another source, and let a plain one lag as well, so that the sibling can stay in the plan
     that deletes it (B1 of the first review of pklnx/dokumentum-legacy#401); the test asserts that this happens, with the entry leaving the
     Trash sooner under the rule without the clause, in at least 8 of them (28 at seed 3883, 15 to 33 at twelve other
     seeds, so a changed draw moves it only within its bounds). Counter-proof: with the clause only where no row of
     L's `instanceID` stays, the union changes what a reader shows in 28 of those groups, and nothing else of oracle B
     fails.
     Before, oracle B's claim held only in its generators: they never reached the gap.

     **A note for part 3** (not a fix): a sibling without its blobs (still downloading) that stays while the shown,
     complete row goes shows what that row showed, but the entry then has no file until the download ends.

     **A known, safe, permanent deferral** (second review of pklnx/dokumentum-legacy#355, N2). Several rows of one `instanceID` without tokens
     and with one `modifiedAt` (in whole milliseconds) tie, so each of them may be the row shown. Where K differs from them,
     none of them goes. For legacy rows, which never get a token, nothing in this part lifts it: the rows keep tying until
     one of them is edited. It is safe: the group stays duplicated and is counted as a conflict.

     **Residuals of 4c (two devices), all for #38.** A device's plan is safe on its own view. Two devices can still each
     delete a different row of one `instanceID`, and the union of both deletes can then remove the whole entry or show
     other data, when their views differ in a way the planner cannot see. Three causes, each pinned by a test:
     - *A legacy date (before pklnx/dokumentum-legacy#339) read one millisecond apart.* K is instance 1 and shown, with tag T; A (plain) and B
       (with T) are instance 2. A device that reads B a millisecond after A shows B, which holds what K holds, and deletes
       A and B; one that reads B at A's millisecond shows A, holds it back and deletes B. K keeps T, but the entry of
       instance 2, which the second device showed without T, is gone. Nothing bounds this cause: the settle does not
       help, because both devices hold the same rows. Rows written by pklnx/dokumentum-legacy#339's build do not have it. **Accepted, with a
       reset** (the maintainer's decision of 2026-11-22, question 1 of plan rev 4 on #38, option (c)); see "The legacy
       date residual" below.
     - *An edit not yet received* that made a row the shown one: the planner then sees the same input as with a date read
       one millisecond off, so the same pin test covers it. The settle of part 3 bounds it.
     - *A row not yet received* (the maintainer's decision on fix round 5 of pklnx/dokumentum-legacy#355). K is instance 1 and plain; L (shown) and
       X (with tag T) are instance 2. A device with X keeps L (X stays and differs); a device without X sees L as the only
       row of instance 2, equal to K, and deletes it, and once X arrives a reader shows X, with T. No rule that reads only
       the view can see X; the only rule that passes this case never deletes a row a reader may show, so it never merges two
       entries of one document and deleted about a quarter fewer rows. The settle of part 3 bounds it.

     **The old claim** (the plan under any dates is a subset of one date-free plan) **also kept the union of two devices
     inside one plan, and 4c gives that up.** Part 3 (#38) bounds the second and the third cause with the settle and
     accepts the first (below).
  5. The same trash state (`deferredTrash`): both live, or both trashed with K's `deletedAt` not earlier than L's, so a
     dedupe never shortens a retention. A document trashed on one device and live on the other is deferred. **Residual
     (N21):** with the keeper trashed and a hidden live copy, the document reappears when the purge deletes the keeper.
  6. L is not being processed (`deferredProcessing`); a state this build does not know counts as being processed.
  7. L has no reference to a tombstone or to a missing target (`lossyCandidate`); pass 1 of the repair fixes it first.
- **A deferral is per loser.** A group can lose one row while another row of it is deferred: each loser is judged by itself
  against the minimal rows that precede it, and a minimal row is never deleted. That is safe, because a deleted row's data
  is on a minimal row that stays, whatever happens to the rows that stay behind. D5 is worded the same way: it is the
  **deleted row's** state against the minimal rows before it, not the state of the group.
- **The counts** (`DedupeCounts`) are numbers of groups, counted once under each reason that deferred one of their rows:
  `tiedGroups`, `deferredConflict`, `deferredTrash`, `deferredProcessing`, `inconsistentGroups`, `incomplete`,
  `lossyCandidate`, and `settling`, which the planner never sets (the settle gate of part 3 does; it counts **groups**, as
  the others do, not rows: a group's deletes go together or not at all). Wiring them into
  `RepairCounts`, the report and the Sync lab is part 3.
- **The invariants** (`DedupeInvariants`, pure, independent of the planner's conditions; they share with it the rows,
  `CopyOrder`'s two orders, through `DedupeSnapshot.precedes` for the delete side, and `DedupePlanner.totalOrder`, only to
  sort the rows they report on) check a before state, a plan and an after state:
  D1 every deleted row had a keeper that precedes it and is present after; D2 a minimal row is never deleted; D3 nothing
  outside the named groups changes, and no keeper; D4 no deleted row held a tag, a blob kind, a non-default field,
  another file name or source, or a processing result that its keeper lacked, **and no deleted row was shown over its keeper (`CopyOrder.pick`, a tie counts
  as shown) while differing from it in a user field or a tag, and none was the row shown for its `instanceID` while a row
  of it that is left, a keeper it was judged against, or a row a reader may show after for that keeper's `instanceID`
  did not show what it showed (the user data, the trash state, a trash date not earlier, the bytes; 4c), or, for a
  trashed deleted row that was shown, a row of that keeper's `instanceID` that is left, shown or not, was trashed
  earlier (pklnx/dokumentum-legacy#388); and, before and after the whole plan, for every
  `instanceID` that lost a row, what a reader may show after is something it may have shown before, and where the entry
  is gone, every row a reader may show for its keepers' `instanceID` holds what every row it showed held**; D5 no row was deleted while it was, against a minimal row
  before it, in a deferral state. The invariants restate every condition in their own words, "complete" (the file is
  linked and `fileSize >= 1`, and the text when `textSourceRaw` is not empty) and "being processed" (any state but
  `pending`, `classify`, `done`, `failed`) included, and a test runs the planner on each deferral state and checks its plan
  with them, so a weakened planner condition is reported by the invariants. `RepairInvariants` I1
  ("never deletes, except the dedupe plan") compares `instanceID` sets and cannot see a copy's delete, so `CheckedRepair`
  checks the dedupe apart (part 3b): `DedupeInvariants` on every row, and I1 on the store without the rows it deleted. **The argument order of the reader-view check carries the date direction** (part 3a, open
  point 3): inside it, `differingFields(old, shown)` reads "`shown` is trashed no earlier than `old`", so a plan whose keeper
  is trashed an hour later than the loser passes, and one whose keeper is trashed an hour earlier is reported; two tests pin
  both, and swapping the arguments rejects the valid plan. `RepairPlan` and
  `RepairOperation` stay delete-free; the dedupe's one operation is
  `DedupeOperation.delete(loser:keeper:)`, with a keeper that is not optional.
- **The classification.** `DedupeFieldRules.documentRow` gives every field of `RowState.DocumentRow` one rule (order key,
  must be equal, equal or default, subset, trash, processing, processing result, read order (`modifiedAt`), or ignored with its reason), and
  `DedupeClassificationTests` (Core, so not on Linux) fails when a field has none, so a field added to a row later cannot be
  dropped silently. `createdAt` is carried by the snapshot and never read; `modifiedAt` has its own rule, `readOrder` (read
  only to defer: conditions 4b and 4c).
- **Deferrals can be permanent.** A title edit on one copy makes the pair conflict for good, and nothing resolves it in
  this issue: the group stays duplicated and is counted. There is no carry, so a removed tag or a cleared field cannot
  come back through the dedupe **when the copy it was removed on is the shown one** (4b, 4c): that pair is deferred, and
  stays so until the copies agree again. When K is the shown copy and every other row of L's `instanceID` agrees with L, L goes
  and its default values are not carried over. That loses nothing the user last set: where L may be the row a reader shows,
  K, every row of its `instanceID` that stays, and every row a reader then shows for the keepers' `instanceID` hold what L
  holds (4b, 4c); where L is not, a reader already shows another row of its `instanceID`
  and the delete changes nothing it shows. The settle, the gates and the residuals of an edit that is exported late follow in part 3.

**The settle and the fingerprint** (#32, part 3a, #38; Kit `DedupeSettle`, `DedupeFingerprint`). Two pure pieces of
part 3's gate, tested on Linux. Pass 6 calls both (part 3b); the sightings are stored from 3c on ("The dedupe's gate in
the app" below).
- **The rule** (`DedupeSettle.plan(groups:sightings:mode:now:lastImportStart:settle:)`, like `TrashPurgeRules`) decides
  per **group** (rows that share an `id`) which of the groups the planner deletes from may go. A group's deletes go
  together or not at all. The mode is the purge's: `.noGate` (a local store) releases at once, `.importGate` only when
  the last successful import of this store started **at least the settle length after** this device's first sighting of
  the group with its current fingerprint (seven days; a Debug override sets minutes), `.never` never. It returns the
  groups that may go, the number of groups still settling (`DedupeCounts.settling`; `.never` counts what it keeps, as
  the purge does) and the sightings to keep.
- **The sighting** is (group `id`, fingerprint, first seen), per device and never synced. A new fingerprint replaces it
  with now, so any change of a row, a row that arrives, or a change of the group's plan starts the settle again. A
  sighting dated in the future counts as now in that run's decision, but for an unchanged fingerprint the later of the
  stored and the clamped sighting is stored, so it keeps its date (pklnx/dokumentum-legacy#363, N3 of the second review of pklnx/dokumentum-legacy#384): a run while
  the clock is set back only delays, and a sighting taken while the clock was ahead delays the group by that amount. An
  import start later than now does not count at all (not clamped: that
  would open the gate with no import that started after the sighting). Groups that are no longer planned are dropped in
  the same write.
- **The fingerprint's text** (`DedupeFingerprint.canonicalText(rows:operations:links:)`; Core hashes it with SHA-256,
  never `hashValue`, which is seeded per process). It starts with a format version and holds every row of the group,
  **every field of `DedupeSnapshot` except `Key`**, the operations, and **the identity of each blob a row links**
  (pklnx/dokumentum-legacy#408, version 2): the blob's encoded `PersistentIdentifier`, read from the row state the planning read captured (no
  blob is loaded, no SQL is added), per row in the order file, thumbnail, text, length-prefixed, `-` for none.
  `linkedBlobs` holds kinds only, so before version 2 a link that moved to another blob of the same kind (a relink after
  the wait, the mirroring's re-pairing, an old build's relink) restarted no settle, while the cascade of a delete takes
  whatever blob the loser links on each store. The identities are the blobs', not the rows', so a renamed `Key` still
  changes nothing. Version 2 restarted every settle once at the first launch with pklnx/dokumentum-legacy#408. Strings are length-prefixed;
  dates are bit-exact (the bit pattern of `timeIntervalSinceReferenceDate`); sets are sorted; the rows are sorted by
  their own text (UTF-8 bytes). The operations are the loser's row text with the sorted texts of every minimal row
  before it (the tied keepers), sorted, so no `Key` enters: `Key` is per device and names a keeper only among tied keepers, and writing the
  named keeper's text would let a renamed `Key` change the text. It must be stable on one device across launches only. A
  change of the format is a new `formatVersion`, which restarts every settle once. `DedupeFingerprintTests` goes through
  `DedupeFieldRules`, so a field the snapshot gains cannot be left out unnoticed, and a test renames every `Key`.
- **What the settle bounds.** A group goes only if no change of it reached this device between its current sighting and
  the releasing import, and that import started at least the settle length after the sighting. So the view holds every
  change that was made before the current sighting, was on the server within seven days of being made, and was fetched
  by the releasing import; both devices then plan on that view, and one view gives one plan, **as long as both run the
  same planner**; two planners that meet the rule for planner changes give two plans whose union is safe ((iv) below).
  That bounds "a row not yet received", "an edit not yet received" and "a link not yet received" (a tag record that has
  not arrived reads `nil`, so a copy looks like a subset). **Open causes**, named and not closed:
  - (i) a change that is not on the server within seven days of being made: a device offline or signed out, or exports
    that fail for days while the device is online, for example with iCloud storage full;
  - (i′) a change that is on the server but that the releasing import did not fetch. This assumes that a successful
    import fetches what the server held when it started; one successful import event does not prove a download is
    complete (not verified);
  - (ii) a change made after the current sighting that reaches the server only after the delete (race (d), the main
    residual; no settle length bounds it);
  - (iii) the device clock: the sighting and the import start both read it, and a clock that jumps forward, or a
    sighting taken while it was behind and corrected forward since, ends the settle early. A clock that is set back
    does not: a run while it is behind keeps every stored sighting of an unchanged group (only a new sighting, of a new
    or changed group, is taken on the clock that is behind), and a clock that was ahead only delays;
  - (iv) two builds with different planners. **Closed for rules that meet (1) to (3) of "A rule for every planner
    change after 3e" below, the trash clause of the keepers' `instanceID` included, and plan on one view** (pklnx/dokumentum-legacy#388): their
    union changes nothing a reader may show. It stays open for a change that alters what 4c or the order reads, and
    for a build of the #38 rule or the pklnx/dokumentum-legacy#388 rule, which lacks the trash clause; no such build deletes on a CloudKit
    store (the clause lands before 3e). This changes the basis of the maintainer's decision below, which accepted
    (iv) as covered by the subset rule; the maintainer's decision of 2026-11-22 on pklnx/dokumentum-legacy#388, question 3, takes it.

  The restart on any change of the group narrows (i) and (ii) (each change that arrives moves the sighting later, so
  more of the changes still in flight were made before it); it does not bound them. **The settle is accepted as
  bounded with these open causes** (the maintainer's decision of 2026-11-22, question 4 of plan rev 4 on #38).
- **The bound, on two stores** (`DedupeTwoDeviceTests`, part 3d, pklnx/dokumentum-legacy#364; "The two-device simulation" below). The exact
  condition is that a change made before the current sighting is **on the server before the releasing import
  starts**; "on the server within seven days of being made" is a sufficient form of it. One case per bounded cause
  deletes nothing until the view is complete: a row not yet received (S2, the other device's exports held until six
  days and 21 hours after the sighting), an edit not yet received (S3), a link not yet received (S4), a burst whose
  first change restarts the settle (S5), and a group with a sibling still downloading (S6). S8 makes random edits on
  the editing device's pick, exported up to five days late, and loses nothing; with exports up to ten days late it
  finds losses (9 of its 20 seeds). One case just beyond the bound (S7, the exports held until seven days and two hours
  after the sighting) deletes, and is pinned as the residual of cause (i). The edge between S2 and S7 is the settle's
  length. The settle counts from the start of a successful import, not from the clock: a device whose imports fail
  for days while it runs releases nothing (`aRunWithoutANewImportReleasesNothing`).
- **The device check** (plan rev 4, 4.5) runs on soak day 1, together with #41's "Sync lab, 1b-R" item (the
  maintainer's decision of 2026-11-22, question 3): it covers what no simulation can, the real mirroring, a delete
  that arrives from the other device, and that the copies and their blobs are then gone with no orphan. One device
  deletes, the other runs with the switch off, so every copy it loses arrives through CloudKit. Its steps are #41's
  item "Dedupe"; `release.md`, "Soak protocol (M2)", holds the day-1 item.
- **A rule for every planner change after 3e** (the maintainer's decision of 2026-11-22 on pklnx/dokumentum-legacy#388, question 3). A change
  of the planner, or of how Core fills the snapshot (which changes the view), is safe if **the union of the old and the
  new rule's plans on one view changes nothing a reader may show and deletes no keeper**. Three things give it:
  (1) the delete order stays (`CopyOrder.precedes`), so both rules name the same minimal rows; (2) every pair condition
  of the old rule stays: a change may add pair deferrals, never drop one; (3) 4c stays or gets stricter, each rule
  judges it on its own plan, and **both rules hold the trash clause of the keepers' `instanceID`** (4c, "the trash
  date"). (1) and (3) give the union; (2) keeps each plan's own D4 against its keepers.
  - *The argument.* Take plans P1 and P2 on one view and their union U. No plan deletes a minimal row, so U deletes no
    keeper. For an `instanceID` that keeps rows, U leaves a subset of what each plan leaves, and the sibling clause of
    the plan that deleted a shown row covers whatever a reader shows afterwards. Where an entry goes, let t be a shown
    row of it, deleted by P_t, and J the keepers' `instanceID`. (a) If a row shown for J stays in U, P_t also leaves it
    and compared it with t. (b) Otherwise each row a that a reader showed for J was deleted, by P_a; for the row w
    shown after U, P_a's sibling clause gives "w shows a", P_a's keeper clause "k shows a", and P_t's keeper clause
    "k shows t". User data,
    tags, bytes and the trash state are equalities and chain, so w holds what t held. The trash date ("not earlier")
    does not chain: w is a row of J that P_t leaves, so P_t's trash clause of the keepers' `instanceID` gives it. The
    argument holds for the union of any number of plans (three devices), and for views that differ only in what only
    the pair conditions read (the blobs, a processing state and result, the file name, the source): a download or a
    processing state. **It covers rows, not blobs** (pklnx/dokumentum-legacy#408; review N5 of its plan): it proves which rows a reader sees,
    while the cascade of a delete takes whatever blob the loser links on each store, so two views that pair the same
    kinds with other blobs lose a kept row's blob with no row rule broken (B1 of the second review of pklnx/dokumentum-legacy#407). The blobs
    also need both stores to pair each kept row with the same blob, which pass 4's wait (no early link, "Pass 4 on a
    store that syncs" above) and the link identities in the fingerprint (a moved link restarts the settle) give within
    the settle's bound; cause (i) stays open. It does not hold for a missing row or a changed token, which change the
    minimal rows and 4c's inputs, nor for the fills of a real processing run (`documentDate`, the correspondent, the
    type, the title), which 4c reads: those are "a row not yet received" and "an edit not yet received", which the
    settle bounds.
  - **The new plan need not be a subset of the old one** (pklnx/dokumentum-legacy#388): a deferral before 4c can change which row is shown, or
    which rows a round of 4c counts as gone, and so release a delete the old rule held. The rule asked for a subset
    until pklnx/dokumentum-legacy#388; that was false for this planner.
  - *The residual.* Against a rule without the trash clause (the #38 rule, the pklnx/dokumentum-legacy#388 rule), the trash date of a vanished entry is
    kept only where the rule with the clause deleted the shown row. No build of those rules deletes on a CloudKit store
    in Production: the clause lands before 3e (#42; the maintainer's decision of 2026-11-22 on pklnx/dokumentum-legacy#388, question 1).
    The union test limits its trash-date check that way as a precaution: its views do not reach the residual
    (without the limit it finds no change either, at its seeds), and devices do: with the live rule on one device
    and the #38 rule on the others, the second review of pklnx/dokumentum-legacy#401 found it in 18, 29 and 49 of 150,000 groups of its
    own generator for two, three and four devices, always where the old rule deleted the shown row.
  - A change that alters what 4c or the order reads (the dates, the tokens, the shown fields, or how Core fills them)
    is not covered by this argument and needs its own.
  - *The tests* (`DedupePlannerChangeTests`) run against a frozen copy of each previous rule in the test target,
    `DedupeFrozenRule337` and `DedupeFrozenRule388`, compare whole plans, because 4c judges the whole plan,
    and check what the argument proves for every view, so a new draw order cannot make them fail: the union of the
    live plan and each frozen rule's plan deletes no minimal row and changes nothing a reader may show (the trash date
    of a vanished entry only where the live plan deleted the shown row, as above); every pair deferral of a frozen
    rule is one of the live rule; and the plans are equal where the change cannot apply: where no trashed row of a
    minimal row's `instanceID` was trashed earlier than a trashed row that is not minimal, the trash clause cannot
    fail, and the live plan equals the pklnx/dokumentum-legacy#388 rule's (7,243 views with two trash dates are compared so, besides
    every view with one); where every row also holds one name and one source, it equals the #38 rule's. The views
    are 60,000 of `randomView` and three kinds of 20,000 of `trashGapGroup`: as oracle B draws them, with a sibling in
    instance 2, and with a `deadlineDoneAt` on some rows of the keepers' `instanceID`, which give 1,463 views where the
    live plan is not a subset of the #38 rule's (none at these seeds for the pklnx/dokumentum-legacy#388 rule). Counter-proofs of the
    union check: with 4c's comparison with the rows shown for the keepers' `instanceID` skipped while a sibling of L
    stays, each plan alone still changes nothing, and the union with the #38 rule changes what a reader shows
    (100 views; the equality check fails in 217); with the trash clause only where no row of L's
    `instanceID` stays (B1 of the first review of pklnx/dokumentum-legacy#401), it changes what a reader shows in 33 sibling gap views.
  - The comparison sees only what its generators vary: `DedupePlannerChangeTests.randomView` puts a non-default value
    on every user field the planner compares (`DedupeFieldRules`, rule `equalOrDefault`, and `title` and
    `documentDate`; the reach check is driven by the rules, so a field added to them fails it until the generator
    varies it, pklnx/dokumentum-legacy#378), and `DedupePropertyTests.trashGapGroup` reaches the trash dates the trash clause reads. A change
    that compares a field the generators do not vary must vary it first. The serial-number clause of condition 4 is
    the counter-proof: removed from the live planner, the subset test of the time caught no view before pklnx/dokumentum-legacy#378 and 176
    views since, 58 of them of one import (N1 of the review of pklnx/dokumentum-legacy#389); the equality check of `DedupePlannerChangeTests`
    catches it in 232 views, and the pair check in 422 pairs.
  - **The frozen copies freeze the planner's own conditions only**: they read the live `CopyOrder.precedes` (through
    `DedupeSnapshot.orderCopy` and `CopyOrder.Copy`), `CopyOrder.pick` (which reads `modifiedAt` through
    `SavedViewOrder.milliseconds`; the 4b check and the 4c `mayBeShown`), and `ProcessingState` (`.processing`,
    `.unknown`, `.done`), so a change to any of them moves both sides of the comparison at once and no test can see it.
    Such a change is a planner change like any other and needs its own frozen copy of what it replaces, taken before
    the change, and that copy must **inline the old code** of whatever changes: a copy that again calls the live
    `CopyOrder` freezes nothing. Each planner change adds a frozen copy of the rule it replaces and keeps the older
    ones.
  - The rule protects only an old rule that is safe itself: while old builds run, it cannot repair a wrong one.
    Reviewers read the rule here: every later PR to the dedupe links to it in its body and shows how it meets it.
- **The legacy date residual** is accepted, with a reset (the maintainer's decision of 2026-11-22, question 1 of plan
  rev 4 on #38: option (c), plus a reset of the CloudKit Development data before the soak). A row written before pklnx/dokumentum-legacy#339
  (2026-11-21) keeps a full-precision `modifiedAt`, and the device that did not write it may read it one millisecond
  later through CloudKit. Both devices hold the same rows and read one date differently, so the settle does not help,
  and the union of their plans can change what a reader shows. **Production cannot hold such a row**: every build that
  reaches it writes whole milliseconds, M7 starts from a clean slate, and an archive stores whole milliseconds, which
  every device reads alike. Only CloudKit Development data can, and the reset before the soak (`release.md`, "M2. Soak
  test") removes it without code. No margin is added to the planner (options (a) and (a2) were not taken). **What the
  residual does where it remains**, pinned as known by oracle D (`DedupeLegacyDateTests`):
  - *Part 2's generators*, two devices, a legacy row read one millisecond later on the device that did not write it,
    40,000 groups each: the union changes what a reader may show in 244, 1,142 and 1,938 groups at a legacy share of
    10, 50 and 100 %, and in none at 0 %. The pins were re-measured once, when the test generator began to mix its
    seed (pklnx/dokumentum-legacy#378, `SeededGenerator.init(seed:)`), so each seed names a start far apart on the generator's cycle instead
    of the same stream shifted by the seed's draws. The plan's 223, 1,018 and 1,785 were measured with the old subset
    check **and the old, unmixed generator**; the strict check of part 3a finds more of the same kind. Such a change
    shows another automatic fill, or merges an entry into its keeper's entry, which holds the deleted row's values (D4).
  - *The clock-rule edit* (`CopyDates.writeDate`), 64 named cases: an edit written one millisecond after a legacy copy
    on the device that wrote it, with its clock behind that write, which the other device reads one millisecond later
    and so ties with the edit. Where the legacy copy holds the smaller token, the other device shows it over the edit.
    With a third row as the keeper in instance 1 (8 cases), the union deletes the legacy copy and **the edit comes to
    the front**: not a loss. With the two copies alone and a removal (a tag, the notes; 4 cases), the legacy copy is
    the keeper, the other device deletes the edited copy, and **the removal comes back: a loss**. The other 52 cases
    change nothing.

  A planner change that moves these numbers fails oracle D and must say why.
- **`originalFileName` and `sourceRaw` are compared** (the maintainer's decision of 2026-11-22, question 2 of plan
  rev 4 on #38): `DedupeFieldRules` gives both "must be equal", condition 1 defers a difference as `inconsistent`, the
  invariants report a delete that loses one (D4, and D5 as "inconsistent"), and both are in the fingerprint's text.
  Nothing stores a fingerprint yet, so `formatVersion` stays 1. Core's store read (3b, pklnx/dokumentum-legacy#362) must fill both from the
  row. It is a planner change after the fact, so it meets the rule above: `DedupePlannerChangeTests` checks over 60,000
  random views (and 60,000 of `trashGapGroup`) that the union of the live plan and the plan of the #38 rule,
  kept frozen in the test target (`DedupeFrozenRule337`), changes nothing a reader may show and deletes no keeper;
  that every pair deferral of the old rule is one of the live rule; and that the plans are equal where every row holds
  one name and one source and the trash clause of the keepers' `instanceID` cannot fail. **The new plan is not always
  a subset of the old one** (pklnx/dokumentum-legacy#388): in its pinned shape (`DedupePlannerChangeTests.a388DeferralBeforeFourCReleasesADeleteAndTheUnionIsSafe`),
  a row of another source deferred at condition 1 stays the row shown for the keepers' `instanceID` and releases a
  delete that the old rule's 4c held; the union, the new plan, changes nothing a reader may show.

**The dedupe (apply)** (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.1 to 1.5; `DokumentumCore/Repair/DedupePass.swift`,
`DedupeStore.swift`). **Pass 6** of `RepairRun.perform`, the one pass that deletes.
- **When it runs (G-state):** only if passes 1 to 5 applied nothing, none failed and none met another save, because it
  plans on the run's planning read. A run whose earlier pass writes leaves the dedupe to the next run, which that save
  triggers.
- **The store read** is the repair's (`RepairStore.read`, SQL unchanged; `DedupeSQLTests`): **every** document row, not only
  the first of an `instanceID`, with its `DedupeSnapshot`, its `RowState` and its key. `DedupeKey` wraps the row's
  `persistentModelID` and orders by its JSON form; it is per device and only names one keeper among tied keepers. Every
  field of the snapshot is filled from the row as stored, `originalFileName` and `sourceRaw` too (never mapped through an
  enum, so pairs from different imports defer as `inconsistent` end to end; `DedupeDeferralStoreTests`); `tags`,
  `correspondent` and `documentType` are `instanceID`s; `linkedBlobs` comes from `!= nil`. `hasDanglingReference` is a
  reference to a tombstone (`mergedIntoID != nil`); a missing target reads `nil` and is the settle's case.
- **The gate** (`DedupeGate`): the mode of `TrashPurgeMode.decide`. `.noGate` deletes at once, `.never` never, and
  `.importGate` only with `cloudKitAllowed` (otherwise it counts as `.never`) and the settle (with a settle of zero it
  releases at once, and then deletes only with `cloudKitAllowed`; a test pins both). The planned groups that do not go
  are counted as `settling`. How the app builds the gate is part 3c ("The dedupe's gate in the app" below).
- **Whole groups.** The planner's operations are grouped by `id`, each group gets its fingerprint (SHA-256 of
  `DedupeFingerprint.canonicalText`), and the settle releases whole groups. Every later step holds or applies a group's
  deletes together: rule 4c judges them together.
- **G-state** is "passes 1 to 5 applied nothing", not "planned nothing", as the plan says: a pass whose operations all
  skipped wrote nothing, and the dedupe re-reads every row of its groups; "planned nothing" would let one operation that
  keeps skipping stop the dedupe for good. A pass that failed or met another save stops it (tests pin all three).
- **What every check compares:** each row's `RowState.capture` **and** its `DedupeSnapshot`, so every input of the
  planner is covered by construction. A row state cannot see `hasDanglingReference`: a tag or correspondent that becomes
  a tombstone leaves the document's row unchanged, and the planner defers that state as `lossy` (second review of pklnx/dokumentum-legacy#380,
  B1; a test tombstones the loser's tag and its correspondent before the re-check, and the group is held).
- **The applier**, per batch of at most 50 groups (G-batch) and one save, in one synchronous step with nothing awaited:
  1. **The re-check (G-cas)** in a fresh context, blobs as faults: every row of the group by `id`. The set of
     `persistentModelID`s and each row must equal the plan's read. A new row, a missing row or any
     changed field holds the group (`changed`): 4c reads the siblings and the rows shown for the keepers' `instanceID`, so
     all are compared, not only the loser and its keeper. The losers' **inverse records** (correspondent, type, tags) are
     captured here by `persistentModelID`. Probe N10 (a) on pklnx/dokumentum-legacy#362: a document delete names them neither in
     `changedModelsArray` nor anywhere before the save; they are updated only in `didSave`, and only on their
     `documents` side, which no row state holds (D3 holds with them; `DedupeProbeTests`).
  2. **The delete context**, a second fresh context: the group again by `id`, with `file`, `thumbnail` and `text` loaded,
     compared once more. Probe N10 and the purge's measurement: a context that holds a cascaded blob as an unloaded fault
     traps at its save when another save deleted it ("backing data could no longer be found"); with the blob rows loaded,
     two deletes of one row both save and the row goes once (`DedupeApplierTests`, with a 3,000-byte PDF stored in the
     row and a 2.1 MB one in external storage; without the load the test traps). The keeper's data is never read here.
  3. **The bytes (N19, N2)**, after the delete context's fetch, one group at a time in a context of its own and an
     `autoreleasepool`: the keeper's file, by the identifier the delete context holds, is fetched and its `pdfData` read at
     once; it is not empty and holds the keeper's `fileSize` bytes, and the keeper's text is not empty when a loser's is
     not; otherwise the group is held as `incomplete` and counted with the planner's `incomplete`. A linked file is not
     "has bytes". A keeper (or its file record) that another save deleted since the delete context read it holds the
     group as `changed`, not `incomplete` (from the second review of pklnx/dokumentum-legacy#380, for 3c): the group changed, its bytes did
     not go missing.
  4. **The last check**, right before the save, in a fresh context: the groups and the inverse records once more. Then the
     losers are deleted and the batch saves. The cascade takes each loser's file, thumbnail and text (probe N10 (b): no
     orphan, the keeper's blobs stay linked). **Nothing is written to a keeper** or to any surviving row.
- **The window that remains**, as the purge names its own: an import of a new row, or an edit of a loser, a keeper, a
  sibling or an inverse record, that commits between the last check's read and the save. An edit of a loser in it goes
  with the loser, with no error. A purge that deletes the keeper in it gives no trap and no error at the save, whether the
  PDF is stored in the row or in external storage (probe N10 (c)): the loser goes too, and the document leaves the Trash,
  as the purge of the keeper would have done anyway; the loser's own purge time was later by its own sighting. A failed
  save rolls the batch back and the next run plans again; a throw of the run's hook after a saved batch keeps that batch
  in the report and reports the pass as failed.
- **Not seen by any check:** a save that changes the keeper's file record alone (its data, not the row's link or
  `fileSize`) after the bytes step, and a save that changes a **text record alone** (its `extractedText`, not the row's
  link): the loser's text is read in the delete context and the keeper's in the bytes step, and the keeper's can change
  after it. The processing queue writes a linked file's data and a text only under a claim, which changes the row; a
  sync import that replaced a file's data or a text alone would be the case. No code writes such a save today.
- **The crash window of the bytes step** (first review of pklnx/dokumentum-legacy#380, B1). Probe N10 (c) holds for the save only. What a
  context can read of a deleted keeper's data depends on its size: a PDF stored in the row reads stale; one above
  SwiftData's external-storage threshold (measured with 2.1 MB) is gone with its file, and reading its `pdfData` raises an
  uncaught `NSInternalInconsistencyException` ("External data reference can't find underlying file"), which ends the
  process (`DedupeProbeTests.theDataOfADeletedExternalFileCannotBeRead`, run by hand). So the delete context never reads
  a keeper's data, and the bytes step fetches the file record and reads its data at once: a delete of the keeper that
  commits between that fetch and that read ends the app. Nothing is lost; the next launch plans again. Named, not
  closed: Swift cannot catch the exception, and no SwiftData read gives the data's size without the data. Every other
  reader of a PDF (`DocumentFileLoader`, the exporter, `ProcessingQueue.loadFile`) has the same window or a wider one:
  each fetches the document, faults its file, then reads the data. **Once the dedupe deletes live copies (3c on a local
  store, 3e on CloudKit), those readers meet their accepted window more often**: a loser can be deleted while a window
  shows it, an export reads it, or the processing queue loads it. Nothing is lost there either (the keeper holds what the
  loser held), and the next read takes the keeper. Not closed in 3c: making the bytes step, the local trash purge or those
  readers wait for a running dedupe save would close only the local case (another device's delete arrives through the
  mirroring, which waits for no one), and would couple the purge and every reader to the repair's actor.
- **Across devices (N4).** Another device can receive one group's deletes in two export batches. Until the rest arrives a
  reader there can show the partial view (L gone, a sibling shown without what L held). It is transient: the group changes
  there, so its settle restarts and no delete follows from that view.
- **Siblings still downloading or being processed** (open point 2): such a sibling stays (the planner defers it as
  `incomplete` or `processing`), and the group's other deletes go. The entry then shows that sibling's values, which 4c
  requires to be what the deleted row showed, and its file only once the download ends.
- **B10 keys on `textSourceRaw` only** (open point 5): a `done` loser without a text source, against a keeper that is not
  `done`, goes with its `pageCount`. That conforms to the plan: the value is regenerated when the keeper is processed.
- **N5, measured:** two writes of the text layer on one PDF with one recognition result have the same size and differ only
  in the trailer's `/ID` (two fixed-length hex values; `DedupeTextLayerSizeTests`: 30,003 bytes for a one-page scan,
  31,253 for three pages). So two devices that each process their copy on the same OS version write one `fileSize`, and
  B10 lets the pair go. Not measured: two OS versions, whose copies may then differ in `fileSize` and stay `incomplete`.
- **Followers.** The search index, Spotlight and the reminders read the store and keep one entry per `instanceID`
  (`DocumentCopies`): deleting a copy of the keeper's `instanceID` drops nothing, and when the loser's text was the one the
  search index held, the index moves to the keeper's text (the owner is decided again when its text row is deleted); a
  loser of another `instanceID` drops only that `instanceID` (`DedupeFollowerTests`).
- **Re-import after the dedupe** (pklnx/dokumentum-legacy#381, `DedupeReimportTests`): an archive that holds the keeper's and a deleted loser's
  `instanceID` inserts neither. The keeper's `instanceID` is present, and the loser is another copy of an `id` the store
  holds: the importer checks presence by `instanceID` and then by `id`, and lists the loser with the present documents
  (in the Trash here when every entry of the `id` is). So a re-import adds no row to a group the store holds, never
  changes its fingerprint and never restarts its settle, outside the named window: on a CloudKit store, a row of the
  `id` that commits between the import's second decision and its save lands beside the import's insert, and that
  group's settle starts with the import's row in it, or restarts if the dedupe had already seen the group.
  **Residual:** an archive copy whose values differ from the store's copies (a loser that carried an edit from race (d))
  is not restored either (maintainer decision of 2026-11-22); the archive keeps it, and the import's list names its folder. Once the purge has removed every row of an
  `id`, the archive restores it ([archive-format.md](./archive-format.md), "Importing a folder").
- **The report** (`RepairReport.dedupe`): the saved deletes, the groups held by reason (`changed`, `incomplete`), the saves,
  failed batches, `DedupeCounts` with `settling`, and the mode the settle decided with (`mode`, the gate's
  `effectiveMode`). `RepairCounts` stays as it is. The log line (`RepairRunner`) has the mode and the counts only, no
  title and no `instanceID`. The Sync lab line and the sightings in Export state: "The dedupe's gate in the app" below.
- **Measured in 3c** (second review of pklnx/dokumentum-legacy#380, N7 and N8; a probe by hand on the build machine, synthetic rows, not a test):
  - every repair run builds, plans and fingerprints the dedupe rows, also with `.never`. With 2,000 documents and no
    copies, pass 6 took about 10 ms after the planning read (about 140 ms, which the repair reads anyway); with 1,000
    pairs (2,000 rows, 1,000 groups planned and fingerprinted) about 73 ms;
  - the delete context holds the blob rows of up to 50 groups, so "one group's data at a time" holds for the bytes step
    only. With 50 pairs, the process footprint at the bytes step was the same as before the run (to the megabyte), with
    3,000-byte PDFs stored in the row and with 2.1 MB PDFs in external storage: the prefetch loads the blob rows, not
    the external data.

  Not measured: real PDFs and a real archive's size, on the iPhone. The device check and the soak (release.md) run them.
- **`CheckedRepair`** checks `DedupeInvariants.violations(before:plan:after:)` on every row, that the store ends where
  `DedupePlan.apply(to:)` ends, that the run's deletes are the planner's plan when the gate lets every group go (`.noGate`)
  and none otherwise, and I1 on the store without the rows the dedupe deleted. A second run applies nothing and saves
  nothing (I7).
- **Residuals** (named, not closed): **race (d)**, a change made after the current sighting that reaches the server
  only after the delete (the settle's cause (ii)): the user edits L on one device after the other device's sighting,
  the other deletes L when its settle ends, and the edit is gone because the delete wins (measured once, C4 of run 1
  in `sync.md`; `DedupeTwoDeviceTests.raceDAnEditAfterTheSightingIsLostToTheDelete`). **N18**, three copies m ≺ K ≺
  L: one device deletes L against K after an edit gave K what L holds, while the other, whose view lacks that edit,
  deletes K against m; the edit and L are both gone (`n18NeedsTwoOpenCausesAndLosesTheEditAndL`). N18 needs **two**
  open causes at once: the first device must not yet hold m (holding it, it judges L against m, which lacks what L
  holds), and the second must not yet hold the edit. Both cannot be (ii): the first device's sighting comes after the
  edit, the second's after m, so an edit made after the second sighting and an m made after the first would each come
  after the other. One of the two is (i), (i′) or (iii); the pinned case holds the second device's exports back until
  day 7.5, after the first device's releasing import (7.2), while it imports. With (ii) alone only race (d)'s loss
  happens and L stays (`n18WithOneOpenCauseKeepsL`). N21, with the keeper trashed and a hidden live copy, the
  document comes back when the purge deletes the keeper; and the legacy date (above). **Closed by pklnx/dokumentum-legacy#408: pass 4 and the
  cascade lost the kept document's PDF** (second review of pklnx/dokumentum-legacy#407, B1). Pass 4 linked an unlinked blob at once to any
  copy of its `id` that lacked one, and that write was exported; a snapshot held a row's blobs as kinds only, so a link
  that moved to another blob restarted no settle; and a delete's cascade takes whatever blob the loser links on the
  deleting store. When a new device received one copy without its file and the other copy's file without its
  document, its relink reached the other device, which paired the blobs the other way round, and the two cascades
  deleted both files. A second shape (seed 144 of the plan's probe) needed no relink to reach the other device: the new
  device linked a copy's text and thumbnail to its sibling, held its exports, and its own cascade took them when the
  other device's delete arrived. Pass 4's wait closes both (no early link, "Pass 4 on a store that syncs" above), and
  the link identities in the fingerprint restart the settle for a link that still moves. Pinned:
  `DedupeTwoDeviceTests.b1AnEarlyBlobWaitsAndTheKeptPDFStays` (both orders of A's re-pairing and B's release),
  `b1bAFreshDeviceLinksNothingEarlyAndCascadesNothingOfTheKeeper`, `b1cAStrayBlobIsNotLinkedToAnArrivingCopy`,
  `b1dANewCopyOfTheSameInstanceIsNotGuessedAt` and `b1FamilyKeepsEveryBlob` (29 seeds of the probe's family, both copy
  shapes). **What remains:** causes (i), (i′) and (iii) for the wait as for the settle (a document not on the server
  within the settle, an import that does not bring the rest of a resumed first download, a clock that jumps; pass 4 then
  links after the wait, and fix A's restart applies); and an older build on a device of the account, which still
  relinks at once and whose own cascade then takes what it linked when the other device's delete arrives (seed 144
  with that device on a build without pklnx/dokumentum-legacy#408), or, on a build without pklnx/dokumentum-legacy#416, still links at once on the synced file
  whose mode is not `.importGate` ("Pass 4 on a store that syncs" above). So 3e (#42) ships only once every device of
  the account runs a build with pklnx/dokumentum-legacy#416 (the maintainer's decisions of 2026-11-23 on pklnx/dokumentum-legacy#408 and pklnx/dokumentum-legacy#416), and the soak runs on
  builds with pklnx/dokumentum-legacy#416 on both devices. Rows relinked wrongly before pklnx/dokumentum-legacy#408 are not undone (no field tells a wrong link from
  a right one); a pairing both devices hold alike is harmless to the cascade, one they hold differently restarts the
  settle, and the CloudKit Development reset before the soak removes the ones made so far.
- **Groups held for good:**
  - a copy of a document that was not `done` is processed and classified only as the pick, so the hidden copy conflicts
    for good (the classification fills only the pick's title and date);
  - a hidden copy keeps its reference to a tag that pass 2 merged, because pass 1 re-points only the pick
    (`RepairStore.Reader` keeps the first row of an `instanceID`), so its group stays `lossy` for good.

**The two-device simulation** (#32, part 3d, pklnx/dokumentum-legacy#364; `DedupeTwoDeviceTests`, `DedupeTwoDeviceFixtures.swift`). Two
devices, each a store on disk with its own clock, its own sightings (a defaults suite and a store identifier of its
own), its own start of the last successful import and its own `hasCompletedImport`. Each runs the repair as the app
does, pass 6 with its gate and sightings, again while a run saves, at the times its case's schedule names. A
`SimulatedCloud` stands in for CloudKit between them.
- **Records.** Every document, file, thumbnail, text, tag, correspondent and type is a record with a record name,
  given the first time the harness sees the row. The names live outside the stores, one map per device from
  `persistentModelID` to record name, because copies share an `instanceID`. A record carries every attribute and
  relationship of its entity except the inverses (a test reads the list from the schema, so a field added to the
  model fails it until the simulation carries it); links are record names.
- **Export.** A device sends what changed on it since the last version of each record it sent or received: an
  insert, an edit, a delete. What it received is not sent back. A case can hold back a device's exports, all of them
  or chosen records: a device offline, exports that fail, one batch before another.
- **A delete wins**: an edit sent for a deleted record is dropped, and its device receives the delete. Two edits of
  one record: the later export replaces the whole record. An edit that arrives for a record the device has deleted
  but not yet sent is not applied; its delete is sent later and wins. Each case states how often each of these
  happens, and that no unsent local change was overwritten.
- **Import.** A device receives what the other sent, each record once and in its current state at the cloud (a
  record deleted since it was sent arrives as its delete), in the order and the subsets the case chooses (by seed in
  S1); a file, thumbnail or text can arrive apart from its document. A delete runs the local cascade; an unknown
  record name is a no-op. A completed import is a successful one: its start becomes the device's `lastImportStart`.
- **A link to a record not yet received reads `nil`**, and is filled in when that record arrives (N6). Without it a
  copy whose tag has not arrived would only look like a subset, and the case of a link not yet received (S4) would
  test nothing. A link to a record deleted at the cloud reads `nil` for good; the device keeps the link in the record
  as it received it, so it sends nothing back. A pending link is filled in when its old target arrives even if pass 4
  linked another blob meanwhile; the real mirroring would do the same from the blob's side.
- **What a reader shows** is judged on the full view, the truth at write time: every record any device made, in the
  last version it made, rows deleted before they were ever sent and edits that a delete overrode included. Each
  device delete is named against the full view's minimal row, and `DedupeInvariants` checks the union of both
  devices' deletes against the full view after every step (the pinned cases check their counts at the end): a lost
  edit, an entry merged into one that shows other
  data, the last copy deleted or a shorter retention is reported, whichever device deleted. Named with each device's
  own keeper instead, the union of S1's deletes reads as D1 and D2 in 27 of its 30 seeds, though nothing was lost: a
  device names the minimal row of the view it has.
- **Off the cooperative pool.** Every case runs on three threads of the suite's own (`OffThePool`, a Swift Testing
  scope trait with `TestSupport.OwnThreadExecutor`; `testing.md`, "Tests never block a thread of the cooperative
  pool"). A case does seconds of synchronous store work between its suspension points; on the pool, the suite's
  cases in parallel held every pool thread long enough that scheduler tests of other suites waited past their 30 s
  (the pre-merge gate's macOS run of pklnx/dokumentum-legacy#407). The cost: the suite takes about 26 s alone instead of about 15 s.
- **Determinism.** Tokens are seeded after each import, record names are given in a fixed order, and every date is
  the case's: a failing seed replays. The seed fixes every dedupe input, but not which early blob pass 4 picks: a
  thumbnail's `instanceID` is random and its `createdAt` the importer's clock, and pass 4's order reads both (the same
  S1 seeds wrote in every run so far). The pinned seeds (S1's writing seeds, S8's mirror) rest on the standard
  library's seeded `shuffle(using:)` and `random(in:using:)`, whose algorithms are not promised across toolchains: a
  new Xcode may move them, and the pins then fail loudly.
- **The cases:** S1, two devices that import one folder (pklnx/dokumentum-legacy#381 needs both imports before either receives the other's
  rows) and delete at once on every partial view, in 30 delivery orders, keep the same row, the minimal one, and
  change nothing else; this is safe without the settle only because importer copies of one folder are equal. S1b,
  the same with the settle, ends the same. S2 to S8: "The bound, on two stores" above. Race (d) and N18:
  "Residuals" above. S8 edits each instance on one device, so no record is edited on both: the cloud's "the device
  that exports last wins" is not what it tests.
- **Passes 1 to 5 on copies.** On a store that syncs pass 4 waits (pklnx/dokumentum-legacy#408, "Pass 4 on a store that syncs" above), and
  no case on `.importGate` writes in passes 1 to 5 (pinned at 0, B1 and its family included). S1 runs `.noGate`, where
  pass 4 links at once by the rule after the wait: a file or thumbnail that arrived before its document goes to a copy
  of the same `id` whose own blob of that kind has not arrived yet. It happens in seeds 14, 24, 27 and 28, pinned;
  `RepairInvariants` reports I5 on those writes in seeds 14, 24 and 28 (the relink goes to the first row of an
  `instanceID`, while a sibling copy of it already links such a blob), also pinned. The documents keep their PDFs: one
  store cannot lose a kept row's blob that way. S1b writes nothing in passes 1 to 5 (pinned at 0).
- **The end check of every case:** on each store the oracle on the final rows, both stores holding the same records,
  a repair run with no gate that deletes and saves nothing (`CheckedRepair`; on a store whose copies of one
  `instanceID` differ in tags or references the same run without it, because `RepairInvariants` reads one row per
  `instanceID` and would report a dropped reference that is not there), one file and one text per document and no
  orphan (a case whose schedule leaves a stray file or a copy without its file for good states the count: `b1c…` and
  `b1d…`), `RepairInvariants` on every write of passes 1 to 5 empty (with the run's own `relinkable`, so I5 proves
  that the planner obeyed the set, not that the set is right; the cases' blob pins check that) unless the case pins
  what it reports (S1's I5), and the counters the case states.

**What the simulation does not model** (N2), so it says nothing about:
- the real mirroring's batching, retries, throttling and order of delivery: the cases choose orders, the real ones
  are not known;
- CloudKit's conflict resolution beyond two measurements: "a delete wins over an edit" (C4) and "the device that
  exports last wins, not the later edit" (C2, the same field) were measured once, in run 1 of 2026-11-18 (`sync.md`);
  whether different fields of one record merge or the whole record is replaced is not measured, and the simulation
  replaces it whole;
- what the mirroring does with an edit that arrives for a record the device has deleted but not yet sent;
- a many-to-many link as records of its own, which the mirroring keeps apart from both of its ends: the simulation
  keeps a document's tags on its record and fills a pending one in when the tag arrives;
- an import that commits while a run reads or saves (the G-cas window, `DedupeApplierTests`), and the importer's
  window on a CloudKit store, where a row of the `id` commits between the import's decision and its save (pklnx/dokumentum-legacy#381):
  here imports, runs and archive imports never overlap;
- how CloudKit rounds a date: every row is written in whole milliseconds and read back as written (the legacy-date
  residual is oracle D's, `DedupeLegacyDateTests`);
- the fetch order of a real store, and whether the mirroring fetches unchanged records again after a model upgrade;
- whether one successful import fetches everything the server held at its start ((i′)): here an import delivers
  everything the case releases;
- the app's `lastImportStart`, which lives for one launch (`RepairScheduler`), while a simulated device keeps it
  across its whole case: the simulation releases no later than the app would;
- relaunches and new installs: the sightings are read back from the defaults at every run, but no case drops them as
  a new install does;
- real time: the clocks are dates the case sets, and both run alike; a constant difference between two clocks
  changes no settle (each device measures on its own), and a clock that jumps ((iii)) is named, not simulated;
- the app's scheduler (`RepairScheduler`, pinned by `RepairSchedulerTests`): each device runs the repair after
  the imports its schedule names, again while a run saves, which is the scheduler's rule but not its code;
- processing, classification and the followers (search index, Spotlight, reminders): every document is `done`;
- more than two devices, and two builds with different planners ((iv), `DedupePlannerChangeTests`);
- a one-to-one link stored on both records, as the mirroring stores it: the simulation keeps a blob's link on the
  document's record only, which decided whom B1's relink reached before pklnx/dokumentum-legacy#408; with the wait no case relinks on
  `.importGate`, so it no longer decides a loss in the cases, but it decides how a relink after the wait (cause (i))
  travels;
- whether a cascade that an imported delete runs is exported: the simulation exports it, which decided on how many
  devices B1's PDF was gone before pklnx/dokumentum-legacy#408; with the wait no case loses a blob, so it no longer decides a loss in the
  cases;
- whether the real mirroring links an early blob as soon as its document arrives: the simulation always does, and
  pass 4's wait rests on it (#41's day-1 reading checks it);
- the trash purge, which deletes rows on the same stores (N21's actor), and a user's delete (only H4 makes one, and
  it runs no dedupe);
- other edits than S8's: it edits tags, notes and the title, not the trash, a restore, the correspondent, the type
  or a deadline.

The real mirroring, its delete and the cascade on a real store are the device check's (above).

**The dedupe's gate in the app** (#32, part 3c, pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.1, 1.3 and 1.5; `DedupeSightings.swift`,
`DedupeLaunch` and `DedupeGate` in `DedupeStore.swift`, `RepairScheduler.swift`).
- **The launch** (`DedupeLaunch`): the mode is `TrashPurgeMode.decide`'s for the choice and the store that opened
  together, never "the store is on disk". Where it gives none (a test run, an in-memory store, every `-UITest*` launch,
  `-UITestLocalStore` on disk and a `-UITest*` launch on the synced file included) the dedupe is `.never` and keeps no
  sightings, so it writes nothing to the
  device's defaults. A local store (`.noGate`) deletes at once; a CloudKit store (`.importGate`) deletes only after the
  settle and only with the CloudKit switch on; a CloudKit choice opened locally is `.never` (`DedupeLaunchTests`).
- **The hold** (`DedupeLaunch.holdsRelink`, pklnx/dokumentum-legacy#416): set only for a CloudKit choice on the synced file (opened `.local`
  or `CloudKit`) whose mode is not `.importGate`: the CloudKit choice opened locally, and a `-UITest*` launch on the
  synced file. Not for the local fallback, a local choice (`-UITestLocalStore` included) or an in-memory store (test
  runs, `-UITestSeed`, `-UITestEmptyStore`). Handed to every run's gate by `gate(lastImportStart:)` and read only by
  pass 4 (`DedupeGate.relinkMode`, which changes only `.never`). The memberwise init takes it without a
  default. Pinned by `DedupeLaunchTests` (the launch and its gate), `RepairSchedulerTests` (the factory's run) and
  `BlobRepairTests`.
- **The CloudKit switch (N20)** is `DedupeGate.cloudKitAllowedInRelease`, the constant `false`: a Release launch
  (`DedupeLaunch.release`) takes it and seven days whatever arguments it is given, so **no Release build deletes on a
  CloudKit store** until part 3e flips that one line, after the maintainer approved the device check (decision of
  2026-11-21). A Debug build turns it on with `-DedupeOnCloudKit` and sets the settle in minutes with
  `-DedupeSettleMinutes <n>` (the app's `DedupeArguments`; less than one second, or no finite number, keeps seven
  days: a settle of zero releases every group at the first import, and a settle far below a second can add nothing to
  a `Date` near now, whose resolution is about 0.1 µs, so it would be that same zero unseen. From one second on, the
  releasing import has to start strictly later than the sighting, and a device check uses minutes anyway; N7 of the
  second review of pklnx/dokumentum-legacy#384).
- **The scheduler's import start** (`RepairScheduler.lastImportStart`) follows the trash purge's rule: the latest start
  of a successful import of this store, never moved back by an earlier one, and dropped before a run when it lies after
  the clock (recorded while the clock ran fast). A failed import or one of another store counts for nothing.
- **The order within a run.** Each run gets its `DedupeGate` as a value, built on the main actor before the run starts,
  so before it reads the store. An import that ends during the read reaches only the next run, which its end queues
  (`RepairSchedulerTests.anImportThatEndsDuringTheReadDoesNotReleaseInThatRun`). `RepairRunning` has the gate in its one
  requirement and no default anywhere: in 3b's first attempt a default sent the app's runs to `.never` unseen. Neither
  have the sightings: `RepairRunner.init(modelContainer:clock:sightings:)` and the public
  `RepairRun.perform(in:now:hasCompletedImport:dedupe:sightings:)` take both without a default, and every caller that
  keeps none says `nil` (N1 of the reviews of pklnx/dokumentum-legacy#384).
- **The sightings** (`DedupeSightings`): one per group, keyed by the group's `id`, with the SHA-256 of its canonical text
  and the first sighting, in the per-device defaults (key `dedupeSightings`), **never synced**, as the purge's trash
  sightings: the settle counts this device's clock. They are stored with the store identifier they were taken on (the
  file's `NSStoreUUID`) and read only by it, so a new store file (a reset, the local fallback's own file) starts the
  settle again and the next write replaces them; without an identifier none is read back. The local and the CloudKit
  choice open the same file (`ArchiveStore.storeURL`), so a switch between them keeps them. Whether an account change
  gives a new file is not verified (the mirroring may keep the file), so no text here relies on it. They survive a
  relaunch. Pass 6 reads them before the settle and writes them in one write right after it, before any delete, so a
  run that ends early (the bytes step's crash window, a failed batch) keeps them
  (`DedupeSettleStoreTests.theSightingsAreWrittenBeforeAnyDelete`). **A run in which pass 6 does not run writes none**:
  an empty plan would drop every sighting (`DedupeSettleStoreTests`). A fresh install starts with none, so it deletes
  later than the other device, never earlier. The app's path (`RepairScheduler.start(for:observer:dedupe:sightingsSuite:)`
  hands them to `RepairRunner`, a launch with no mode none) is pinned on a store on disk
  (`RepairSchedulerTests.theFactoryKeepsSightingsOnlyForALaunchWithAMode`).
- **Pass 4's sightings** (pklnx/dokumentum-legacy#408, `DedupeSightings.relinkAll` and `replaceRelink(with:)`): a second map of the same form
  under its own defaults key (`relinkSightings`), keyed by the blob's `instanceID`, with the same store-identifier rule,
  so **a store without an identifier never relinks on `.importGate`** (as the dedupe never deletes there), and neither
  does a run without a sightings store. It is written in every run on `.importGate` and on the hold launch (pklnx/dokumentum-legacy#416;
  pass 4 runs in every run, unlike pass 6), right after the decision, and only when it changed; a write of one map
  leaves the other as it is (`RelinkSightingsTests`). It is bounded by the blobs pass 4 would link now (one entry per
  unlinked blob with a free document), not by "blobs in flight": a stray blob with no free document holds none. Kept
  while the switch is off, as the dedupe's, and read back after a relaunch.
- **Kept while the switch is off** (the maintainer's decision of 2026-11-22 on pklnx/dokumentum-legacy#384). Every launch with a mode keeps
  sightings, also a Release CloudKit launch whose switch is off: they are true observations of this device, and the
  bound does not depend on the build that took them. So at 3e's first launch with the switch on, every group whose
  fingerprint stayed unchanged for at least the settle already has an old sighting, and it goes at the first successful
  import of that session that started the settle length after it; that import then carries the unverified assumption
  (i′) that one import fetches what the server held. Whether 3e restarts every settle once (a renamed defaults key, or
  a new `DedupeFingerprint.formatVersion`) is decided in 3e (#42).
- **Their size.** One entry per planned group, in one value that is rewritten whole when any entry changes: a binary
  property list of about 140 to 150 bytes per entry (the `id` and the 64 hex characters of the fingerprint as strings,
  and a date; measured with `PropertyListSerialization` for 100 and 1,000 synthetic entries: 14.0 KB and 146 KB). It is
  kept on every device with a mode, Release CloudKit devices included, from 3c on, and not bounded beyond the number of
  planned groups. Measured in 3d (a probe by hand on the build machine, Debug build with Core Data's SQL log on, as in
  the package's test runs, not a test; a synthetic archive of 5,000 one-page documents, the size `search.md` measures
  with, every one a copy group of two rows after two stores exchanged them): the sightings value of 5,000 groups is
  650 KB (665,159 bytes, about 133 bytes per entry); the run that takes the sightings (every group settling) took
  1.1 s, the run that deletes 16.5 s in 100 saves (50 groups each), and the footprint at the bytes step was 19 MB above
  the run's start. The run after it applies nothing and saves nothing. Not measured: the iPhone, and real PDFs (the
  device check and the soak run them).
- **On a store** (`DedupeSettleStoreTests`): the first run deletes nothing; an import that started the settle length
  after the sighting releases the group, one second earlier holds it; a local store deletes at once; an edit of the
  loser, the keeper or a sibling starts the settle again; a run while the clock is 30 days behind keeps the sighting, so
  an import a day after it releases nothing (`aRunWhileTheClockIsBehindOnlyDelays`). A run that dedupes saves once, and
  the one run its save
  triggers applies nothing and saves nothing (`RepairSchedulerTests`).
- **What the Sync lab shows** (sync.md, "This device"): the mode, the settle, the gate's import start and the last run.
  It tells **held by the mode** (`.never`, and `.importGate` with the switch off: `settling` then counts every planned
  group, and the count never runs down) apart from **settling** (`.importGate` with the switch on, which runs down once
  the settle and a later import have passed). A device check that reads "`settling` is above 0" needs the switch on
  (`-DedupeOnCloudKit`), or it shows only that the mode holds the groups. Export state lists the sightings in its last
  section, outside every hash.

**Metadata copies** (a tag, correspondent or type sharing its `instanceID` with another record; the importer makes them
when two devices import one folder before they sync, at most one extra row per record per extra device) are **kept and
met by one pick** (pklnx/dokumentum-legacy#331; the maintainer's decision of 2026-11-27): `MetadataCopies` (`DokumentumCore/Store/
MetadataCopies.swift`) takes `CopyOrder.pick` with one constant date for every copy, so the smallest token decides and a
row with a token comes before one without. **No code path deletes a metadata copy**; the other copies stay hidden rows,
referenced or not (`CheckedRepair` checks the row counts and the hidden rows around every repair run).
- **Every reader and writer meets the pick:** `RowRecords.fetchMetadata` puts it first (so the repair's read and check,
  `MetadataFill.records()` and the classification input meet it), matching and the rule snapshot apply its rule
  (`MatchingStore.picks`), the classification write captures it for a linked record whichever copy the document links
  (`MetadataFill.picks()`), the rule sheet edits it and saves every copy, the library (`StoreLibrarySource.metadata`:
  the sidebar, `TagTree`, the search's and Spotlight's metadata, the saved views' chips), the editor, the importer and
  the exporter read it. A document that links a hidden copy is read by `instanceID` everywhere, so it shows, matches
  and exports as one that links the pick.
- **Pick, then filter:** the pick is taken among **all** rows of an `instanceID`, tombstones included, and only then is
  its liveness, rule or name read. A tombstone pick next to a live hidden copy is a real and lasting case (the repair
  merges only the pick) and is a tombstone everywhere: not shown, not linked, no rule applied, not editable. **The one
  exception:** `DedupeStore.snapshot`'s `hasDanglingReference` reads the **linked** row's `mergedIntoID`, which can be a
  hidden copy; that site stays as it is, because reading the pick there would drop deferrals in one direction ("A rule
  for every planner change after 3e"), and since a merge moves the documents of a hidden copy in its own pass (below)
  such a deferral is short-lived.
- **Tied copies** (no unique pick: no token on either row, or equal tokens; CloudKit Development data only) have no pick
  that is the same in every context, so they stay **absent for every background write that links or checks metadata**,
  as pklnx/dokumentum-legacy#205 and pklnx/dokumentum-legacy#207 made every copy: the text write, the bulk run, detection and the classification write never link
  one, never read its rule, and the classification write does not capture or check a linked one (see
  [processing.md](./processing.md), "The result write", and [matching.md](./matching.md), "The shared fill"); the rule
  sheet shows `.copies`. The readers show the first tied copy in fetch order.
- **The repair writes the pick only**, as pass 1, `MergeApplier` and the revive rule do through `RowRecords`; a hidden
  copy is never written by the repair, as a hidden document copy is not. **A merge re-points the documents of every copy
  of its loser** in the same pass (`RepairStore.touched` collects the `documents` of every row of the loser's
  `instanceID`, pklnx/dokumentum-legacy#331, N1), through each document's own pick, so the store ends where `RepairPlan.apply` ends.
- **Why keep, not delete** (plan of pklnx/dokumentum-legacy#331, section 1): deleting a copy safely needs it unreferenced, so documents and child
  tags would be re-pointed first (document writes that restart their settles), and even then a device that was offline
  for more than the settle, or that linked the copy just before the delete arrived (causes (i) and (ii) of "What the
  settle bounds"), receives the delete and the nullify takes the tag from every document that has no twin elsewhere:
  **the B5 loss**, for good. Keeping costs a few hidden rows and readers that handle copies, and loses nothing in any
  timing. `MetadataCopyTwoDeviceTests` pins the issue's three-step scenario on two stores (B uploads its metadata and
  sleeps, A runs on every partial view, B links its copy and uploads): no link is lost and no row deleted, while a
  variant in which A deletes the unreferenced copy shows the loss. Deleting copies would be a later issue on top of the
  pick, not for 1.0.
- **Conflicts:** copies that differ in a compared field (`MetadataCopies.fieldRules`: `id`, `name`, a tag's `colorHex`,
  `matchModeRaw`, `matchPattern`, and a tag's `parent` after resolving it through the merge chains) are a conflict.
  **When copies differ, the pick is shown and applied until the record is saved again** (the maintainer's option (a) on
  pklnx/dokumentum-legacy#331): a save in the rule sheet writes every copy, which ends the conflict; renames do not exist in the app, and a
  future rename must write every copy too. Nothing is resolved by a delete, an overwrite or a re-point. Left out of the
  comparison, with the reason: `createdAt` (equal on importer copies, read by no pick), `mergedAt` (differs whenever two
  devices merge one record), `mergedIntoID` (the repair merges only the pick, the same on every device, so a merged pick
  next to a live hidden copy differs for good; no reader reads the hidden copy's liveness, with the exception above),
  `tiebreaker` (the order key), and the inverses. A tag's parent is compared after the chains because a merge re-points
  the pick's parent only, while the hidden copy keeps the loser as its parent. `MetadataCopiesTests` checks the table
  against the schema.
- **Counts:** `RepairReport.metadataCopies` (groups, tied, differing), on the repair's planning read with no new fetch,
  in the repair's log line and the Sync lab's repair line ([sync.md](./sync.md), "This device"). A merge alone leaves
  "differing" as it was. `RepairCounts` stays as it is.
- **Residual:** each document whose suggested correspondent or type only tied copies carry gets a new record, which the
  repair's same-name merge makes a tombstone of the copied keeper: one more tombstone per such document (plan review N3
  of pklnx/dokumentum-legacy#207). With a pick the classifier's name resolves to the pick.
- **Copies that differ in `id`:** importer copies share their `id`, and no path of the app makes copies that differ in
  it; such a group is counted as differing. A tombstone whose `mergedIntoID` names a hidden copy's `id` has no chain end
  in the planning read (which holds the pick's `id`), so the revive rule revives it. The repair tests give their copies
  the shared `id` (`RepairFailureTests`).
