# Releases

How a Dokumentum build gets to TestFlight: the gates, versions and tags, the maintainer's steps M0–M8, the soak
test, the CloudKit Production deploy, the clean slate on both devices, the device checklist, and what may go on
GitHub. Source: the plan of #2 (Revision 1) and the maintainer decisions of 2026-11-13 on #2:
P2 (manual upload from the maintainer's Mac), P8 (internal testing only), P10 (two or three generated test documents in
Production), P11 (a 7-day soak with exit criteria).

**Who does what.** Deploying the CloudKit schema to Production, signing, archiving, tagging, TestFlight uploads and
App Store Connect are the maintainer's (CLAUDE.md). Agents build unsigned, run the gates, compare the schema export
and post results. They never sign, archive, tag, upload or open the CloudKit Console or App Store Connect, and never
pass `-allowProvisioningUpdates`. Tagging and every upload need the maintainer's explicit OK (M5; [`process.md`](process.md)
section 2, Never 5).

## Real data on GitHub

The repository is public, so the rule stays:

> Once Production holds real documents, nothing from them goes on GitHub (the repository may be public): no screenshots,
> titles, file names, dumps, logs or crash logs with document content. Checklist results are posted as pass or fail,
> naming only the test documents. Crash reports are summarized (exception type, crashed thread), never pasted.

- The soak and the two-device protocol use synthetic documents only (pklnx/dokumentum-legacy#2, P5) in CloudKit Development. Their logs,
  dump hashes and repair counts may go on the issue.
- From the first TestFlight install (M8) Production holds the maintainer's real documents. From then on only the
  P10 test documents may be named, and only pass or fail, versions, SHAs, `codesign` output, the privacy report and
  the schema export (it holds the schema only, no records) go on GitHub.
- A screenshot for a bug report is taken with the test documents only, or not at all. Logs are summarized.

## Order of the first release

```
maintainer M0 switch off Xcode Cloud PR/Main: done 2026-11-13; `PR` on again 2026-11-20 (pklnx/dokumentum-legacy#324)
           M1 run 1's short form (with C7) on pklnx/dokumentum-legacy#155 → pklnx/dokumentum-legacy#155 merges (C7 decided: no change of extractedText, pklnx/dokumentum-legacy#54, item 2);
              run 2 (M1, M2) before the first TestFlight build
           dry run: initialize → export → compare, no deploy (right after pklnx/dokumentum-legacy#155 merges, or on soak day 1)
           M2 soak: 7 days, Development, synthetic documents (starts once pklnx/dokumentum-legacy#155 and #38's parts 3a to 3d,
              pklnx/dokumentum-legacy#367, pklnx/dokumentum-legacy#380, pklnx/dokumentum-legacy#384 and pklnx/dokumentum-legacy#364, pklnx/dokumentum-legacy#408 and pklnx/dokumentum-legacy#416 are on main, and both devices run a build with pklnx/dokumentum-legacy#416; day 1 runs
              the dedupe's device check)
agent      #42 (#38, part 3e): the dedupe on CloudKit stores in Release, once the maintainer approved that check
              and every device of the account runs a build with pklnx/dokumentum-legacy#416 (the maintainer's decisions of 2026-11-23 on
              pklnx/dokumentum-legacy#408 and pklnx/dokumentum-legacy#416)
maintainer M3 initialize → export → compare → schema to Production (cannot be undone)
agent      part 4 (#22, the 1.0 release PR): production-versions.txt lists V1–V5, MARKETING_VERSION 1.0.0,
           build number 1
gate       Xcode Cloud `Release` on release/<version> + `pr-gate.sh check` at the release commit
           + local UISmoke and unsigned Release builds
maintainer M4 App Store Connect record · M5 OK · M6 archive, validate, tag, upload
           M7 clean slate · M8 install from TestFlight + device checklist
```

Later releases skip M0–M4 and M7: a version PR (new `MARKETING_VERSION`, build number +1; see "Versions and tags"),
the gate, M5, M6, M8's checklist. A model change after the first deploy is a new schema version with its own
Production deploy (M3's steps, without the soak unless the plan of that change asks for one).

## Gates before a TestFlight build

A build is archived only from the **release commit**: a commit on `main` at which all of the following passed.

1. Every PR of the release is merged, the release commit's PR checks were green (the Linux checks and `app-tests` from
   the pre-merge gate, [checks.md](./checks.md), "The pre-merge gate"), and the Linux checks are green at that commit.
2. **Xcode Cloud `Release`** on a new branch at the release commit: the coordinator runs `git push origin
   <sha>:refs/heads/release/<version>` (a new branch, never a force-push; the maintainer can also start the workflow
   by hand). Both `Default` test actions, iOS and macOS, are green on Apple's clean machines: `gh api
   repos/pklnx/dokumentum/commits/<sha>/check-runs` lists `Dokumentum | Release | …` ([checks.md](./checks.md),
   "Xcode Cloud").
3. **The gate at the release commit, on the build machine.** The coordinator runs `scripts/pr-gate.sh check <release sha>`
   (the full `Default` plan on iOS and on macOS, `UISmoke` compiled; [checks.md](./checks.md), "The pre-merge gate"),
   and it is green. An agent, in its own worktree at the release commit and under the build lock
   ([`process.md`](process.md) section 6), runs the `UISmoke` plan on macOS and on iOS and the two unsigned builds of
   the Release configuration, which TestFlight ships (the tests build Debug only, so these are the one place before
   the archive that compiles Release). All four are green:
   ```sh
   XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -testPlan UISmoke -destination 'platform=macOS' test
   XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -testPlan UISmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' test
   xcodebuild build -scheme Dokumentum -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
   XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild build -scheme Dokumentum -configuration Release -destination 'generic/platform=macOS'
   ```
   The device build has no ad hoc form: it is compiled and embedded, not signed; the Mac build takes the unsigned path
   `Config/Unsigned.xcconfig`. No GitHub Actions workflow builds the app ([checks.md](./checks.md), "Release gate").

**On the issue:** the release commit's SHA, the Xcode Cloud `Release` check runs on it, the summary of `pr-gate.sh check`
on it, and the results of the local UISmoke runs and Release builds with the SHA they ran on.

**The gate runs again at every new release commit**, including a commit that only bumps the version or the build
number (T2): a fix PR or a version PR makes a new commit, and nothing is archived from a commit the gate has not
passed.

## Versions and tags

Releases follow semantic versioning (decided by the maintainer, 2026-11-20).

- `MARKETING_VERSION` in `Config/Project.xcconfig` is `MAJOR.MINOR.PATCH`. The first TestFlight release is `1.0.0`;
  the `0.1.0` in the file stays until the 1.0 release PR. A release with new features raises MINOR (`1.1.0`); a
  release with only fixes raises PATCH (`1.0.1`). MAJOR is raised only on the maintainer's decision, for a change
  users must act on.
- `CURRENT_PROJECT_VERSION` is the build number. It is raised for every archived release commit, never reused or
  reset, so every archive and upload has a unique build number. The first build number is `1`, set by the 1.0
  release PR (part 4, #22).
- **A retry before the tag exists keeps the version.** If validation is refused (M6 tags only after it passed), a
  one-line PR raises the build number by 1; then the gate runs again at its merge commit, and M5 asks again.
- **The release commit** is the commit at which the gate passed: the merge commit of the 1.0 release PR (part 4,
  #22) for the first release, or a later fix, build-number or version commit. Its `MARKETING_VERSION` is the
  version that is archived and tagged.
- **Validate before tagging.** The tag `vMAJOR.MINOR.PATCH` (for example `v1.0.0`) goes on the release commit only
  after both archives passed Organizer's "Validate App" (M6 step 3). A tag is never moved or deleted. Once the tag
  exists, that version is used up: if anything is refused after it (an upload included), fix, version PR with
  PATCH+1 (and the next build number), gate, M5, M6.
- The tag names the commit the archives were built from: `git rev-parse vX.Y.Z^{commit}` equals the release
  commit, and the clean clone of M6 was checked out at that SHA.
- **Milestones follow the versions.** There is one GitHub milestone per MINOR version, titled `1.0`, `1.1`, and so on.
  A version is released when its milestone has no open issue left except its release issue (for 1.0 that is #2,
  which closes after M8; by content, with no fixed date); then the next milestone's content is set. A patch release gets its own
  milestone (`1.0.1`) only when it is planned.

## Maintainer steps M0–M8

Each step ends with what to post on the tracking issue (#2 for v1), under "Real data on GitHub".

### M0. Xcode Cloud (before 6 December): done 2026-11-13

The quota ran out on 2026-11-12. Uploads are manual (P2), and GitHub Actions ran the PR checks, so Xcode Cloud's
workflows would have spent the quota on checks that already ran elsewhere.

- [x] App Store Connect › Xcode Cloud › Manage Workflows: the workflows `PR` and `Main` are disabled (2026-11-13).
- [x] Posted on #2.
- `PR` was re-enabled on 2026-11-20 (pklnx/dokumentum-legacy#324) as the PR check for build and app tests, with a file filter. With pklnx/dokumentum-legacy#394 it
  became `Nightly` on `main`, a new workflow `Release` runs on `release/*`, and the PR check is the pre-merge gate
  ([checks.md](./checks.md), "Xcode Cloud"). The old `Main` workflow is disabled.

### M1. Two-device protocol, runs 1 and 2

- [ ] Run 1's short form on pklnx/dokumentum-legacy#155's head, C7 included, as `sync.md` (pklnx/dokumentum-legacy#155) describes (the merge gate; maintainer,
      2026-11-16). Prerequisites: pklnx/dokumentum-legacy#1 steps 3 and 9 for the iPhone, pklnx/dokumentum-legacy#4 M2/M3.
- [ ] Before the first TestFlight build: run 2 (M1, M2), on a soak day at the latest (a failure there leads to a new,
      additive schema version, so it does not hold up the freeze).
- [ ] Post the results on pklnx/dokumentum-legacy#31; pklnx/dokumentum-legacy#155 merges after them.
- [x] **C7 decided (run 1, 2026-11-18): no change; `DocumentText.extractedText` stays `String`** (pklnx/dokumentum-legacy#54, item 2; the
      maintainer's decision of 2026-12-01). The 2 MB text synced through its asset field, so V1 to V5 keep the STRING
      field `CD_extractedText` and no reset follows from C7 ([data-model.md](./data-model.md), "The text's type").
      The steps that a change to an external-storage `Data` field would have needed (the change in V1 and identically
      in V2 to V5 with every snapshot, merged right after M1; "Reset Development Environment"; the clean slate and
      the changed build on both devices; only then M2) do not apply. M2's own reset before day 1 stays.
- [ ] Then the dry run of M3's export and comparison ("Production deploy", "Dry run"), right after pklnx/dokumentum-legacy#155 merges or on
      soak day 1.
- [ ] **The first open of an older store by a newer build**: a V1 store by a V2 build (pklnx/dokumentum-legacy#10, part 1a), a V1 or V2
      store by a V3 build (pklnx/dokumentum-legacy#12, part 1), a V1, V2 or V3 store by a V4 build (pklnx/dokumentum-legacy#14, part 1), and a V4 store by a V5 build
      (pklnx/dokumentum-legacy#335), on each device whose
      Development store was written by a build from before that version: after the newer build's first launch, the
      library shows the same documents and metadata as before, and the sidebar footer does not say "Sync off". No
      automated test covers a CloudKit-mirrored store (`StoreMigrationTests` opens local V1 to V4 stores with the
      current version or the next one); a failed open would fall back to a local store ("Sync off"), with no data
      lost. It needs no run of its own: it is an item of the M1 results or of soak day 1's log, whichever first runs a
      V5 build. Both devices must run the V5 build before either one creates a record (sync.md, "Sync lab": the
      `tiebreaker` line).

### M2. Soak test

- [ ] **Before day 1: reset the CloudKit Development data** (#38, the maintainer's decision of 2026-11-22). Why: a
      row written by a build before pklnx/dokumentum-legacy#339 (2026-11-21) keeps a full-precision `modifiedAt`, and the device that did not
      write it may read it one millisecond later. Two devices then plan the dedupe on one set of rows read two ways,
      and together they can change what a reader shows, in rare cases bringing back a tag or notes the user removed
      ([sync-repair.md](./sync-repair.md), "The legacy date residual"). Production cannot hold such a row; the
      reset removes it from Development without code. In this order, once both devices run a build with pklnx/dokumentum-legacy#339:
  1. [ ] CloudKit Console › `iCloud.space.pklnx.Dokumentum` › Development › "Reset Development Environment";
  2. [ ] the clean slate on both devices ("Clean slate", for a development build), so that no local store uploads
         the old rows again;
  3. [ ] the development build is installed on both devices;
  4. [ ] only then day 1. A reset of M1 (C7) done in this order after both devices ran a build with pklnx/dokumentum-legacy#339 counts; this
         step then needs no second reset.
- [ ] **Soak day 1: the dedupe's device check** (#38; #41, item "Dedupe"), with the arguments its steps name; its
      results on #38. From the day after the maintainer's approval of them, both devices run with
      `-DedupeOnCloudKit` and without `-DedupeSettleMinutes` (the real settle). Until then they run without either
      argument. Both devices run a build with pklnx/dokumentum-legacy#416 (pass 4 waits on a CloudKit store, pklnx/dokumentum-legacy#408, and holds on the synced
      file whose mode is not `.importGate`, pklnx/dokumentum-legacy#416) from day 1 on, since day 1's check deletes on CloudKit; #42 waits
      until every device of the account runs a build with pklnx/dokumentum-legacy#416.
- [ ] The protocol in "Soak protocol" below, until its exit criteria are met.
- [ ] Post a short log comment each day (template below) and the result.

### M3. Schema to Production

- [ ] The steps in "Production deploy" below. Post the export, the comparison and the deploy date.

### M4. App Store Connect record

The record "Dokumentum" exists since 2026-10-28, primary language German (pklnx/dokumentum-legacy#1; P12, P13 decided).

- [ ] Both platforms, iOS and macOS, are on the record for the bundle ID `space.pklnx.Dokumentum`; add macOS if only
      iOS is there.
- [ ] Note the bundle ID and the SKU.
- [ ] Category: Productivity (P7).
- [ ] TestFlight › Internal Testing: a group with the maintainer's own Apple Account (P8). Internal testing needs no
      App Privacy label, no privacy policy and no beta review. External testing waits for step 17.
- [ ] Only if the record were missing: Apps › "+" › New App, iOS and macOS, name "Dokumentum", primary language
      German, bundle ID `space.pklnx.Dokumentum`, SKU of the maintainer's choice.
- [ ] Post: platforms, bundle ID, category, the internal group exists.

### M5. The OK

The coordinator asks for the explicit OK and names:
- the version `X.Y.Z` and the build number;
- the release commit (SHA);
- the gate results (see "Gates before a TestFlight build" above).

- [ ] The maintainer answers on the issue or in the session; the coordinator notes the OK on the issue.

### M6. Archive, validate, tag, upload

On the maintainer's Mac, signed in to Xcode with the maintainer's Apple Account, from a clean clone at the release commit:

1. [ ] The clone, in a new folder for this build (never a folder an earlier release or attempt used; `X.Y.Z` and
   `B` are the version and the build number, `CURRENT_PROJECT_VERSION`, at the release commit):
   ```sh
   git clone https://github.com/pklnx/dokumentum.git ~/dokumentum-release-X.Y.Z-B
   cd ~/dokumentum-release-X.Y.Z-B
   git checkout --detach <release commit SHA>
   git rev-parse HEAD   # must print the release commit
   git status --porcelain   # must print nothing
   ```
   No `Config/Local.xcconfig` exists in a fresh clone, so the build uses the committed signing settings.
2. [ ] Archive both platforms (names carry the version and the build number, so a retry never reuses an archive):
   ```sh
   xcodebuild -scheme Dokumentum -configuration Release -destination 'generic/platform=iOS' \
     -archivePath ~/Library/Developer/Xcode/Archives/Dokumentum-iOS-X.Y.Z-B.xcarchive archive
   xcodebuild -scheme Dokumentum -configuration Release -destination 'generic/platform=macOS' \
     -archivePath ~/Library/Developer/Xcode/Archives/Dokumentum-macOS-X.Y.Z-B.xcarchive archive
   ```
   If `xcodebuild` reports a missing provisioning profile, archive the same scheme in Xcode instead (Product ›
   Archive, once per destination "Any iOS Device" and "Any Mac"); `-allowProvisioningUpdates` is the maintainer's
   to decide, never an agent's.
3. [ ] Organizer (Window › Organizer) › each archive › "Validate App". Both must pass.
4. [ ] Only once both validated, tag the release commit and push the tag:
   ```sh
   git tag -a vX.Y.Z -m "Dokumentum X.Y.Z" <release commit SHA>
   git rev-parse 'vX.Y.Z^{commit}'   # must print the release commit
   git push origin vX.Y.Z
   ```
5. [ ] Organizer › each archive › "Distribute App" › "TestFlight Internal Only", for both archives.
6. [ ] Post on the issue:
   - the validation and upload results;
   - `codesign -dv ~/Library/Developer/Xcode/Archives/Dokumentum-macOS-X.Y.Z-B.xcarchive/Products/Applications/Dokumentum.app`,
     which shows `flags=0x10000(runtime)` (hardened runtime, P1);
   - Xcode's privacy report (Organizer › the archive › "Generate Privacy Report").

   Entitlements are checked on the installed app (device checklist item 11), not on the archive: with automatic
   signing an archive is normally signed for development and re-signed at distribution.

If something is refused: post the message (it holds no document data), then a fix PR if needed, a build-number PR
(validation refused, before the tag exists) or a version PR with PATCH+1 (anything refused after the tag, an upload
included), the gate, M5 and M6 again.

### M7. Clean slate before the first install

See "Clean slate" below. Post: done on both devices, and the `mdfind` output with the home folder written as `~`
(not `/Users/<name>`).

### M8. Install and device checklist

- [ ] Install from TestFlight on the test iPhone and the maintainer's Mac.
- [ ] Run the "Device checklist" below and post the results as pass or fail, item by item.

## Soak protocol (M2)

**Setup.**
- pklnx/dokumentum-legacy#155 is on `main`; C7 decided: no change of `extractedText` and no reset for it (M1; pklnx/dokumentum-legacy#54, item 2); the reset before
  day 1 (M2) is done.
- Xcode development builds of current `main` (Debug, so the Sync lab exists) run on the test iPhone and the
  maintainer's Mac, with the maintainer's own Apple Account, in CloudKit Development.
- Synthetic documents only (pklnx/dokumentum-legacy#2, P5): Sync lab documents (prefix `SyncLab-`), the sample documents, generated PDFs,
  and scans of printed test pages. Never a real document.

**Soak day 1 only: the dedupe's device check** (#38, plan rev 4, 4.5; the maintainer's decision of 2026-11-22,
question 3). It runs together with #41's "Sync lab, 1b-R" item, on a build of `main` with #38's part 3d (pklnx/dokumentum-legacy#364) on
both devices, with #41's steps (item "Dedupe"). Its results go on #38, and the #41 item is ticked once the
maintainer has approved them. From the day after that approval pass 6 may delete on the CloudKit store
(`-DedupeOnCloudKit`, the real settle). No daily step imports one folder on both devices, so the soak makes no new
copies after day 1 (unless #41's optional dedupe step is taken: its two groups then settle from day 2), and day 1's
groups are deleted or deferred then: on the other days the Dedupe line stays at *settling* 0, and the real settle
neither holds nor deletes anything. The delete on CloudKit is day 1's check. #42 (part 3e) turns the switch on in
Release after the approval, and only once every device of the account runs a build with pklnx/dokumentum-legacy#416: an older build still
links an early blob at once (before pklnx/dokumentum-legacy#408 on every launch, before pklnx/dokumentum-legacy#416 on the synced file whose mode is not
`.importGate`: a CloudKit choice opened locally, or a `-UITest*` launch on it), and its own cascade then takes
what it linked when the other device's delete arrives (the maintainer's decisions of 2026-11-23 on pklnx/dokumentum-legacy#408 and pklnx/dokumentum-legacy#416).
The soak runs on builds with pklnx/dokumentum-legacy#416 on both devices.

**Daily**, about 10 minutes, for 7 days; both devices are used on at least 5 of them:
- [ ] import 2–3 documents on alternating devices (scan, share, ⌘O, photo);
- [ ] edit metadata on the other device;
- [ ] one rename or merge of a tag, correspondent or type;
- [ ] one matching-rule edit (the mode or pattern of a tag, correspondent or type, pklnx/dokumentum-legacy#10) or one deadline set or marked
  done (pklnx/dokumentum-legacy#12), on the iPhone one day and on the Mac the next, so the day's-end hashes also cover the fields of schema
  V2 and V3 (Export state dumps them);
- [ ] one search, and one move to the trash and restore;
- [ ] every second day, an offline edit (Airplane mode on the iPhone or Wi-Fi off on the Mac, edit, reconnect);
- [ ] once in the week, let the Mac sleep with work pending;
- [ ] once in the week, leave the iPhone unopened for a day (the 6-hour claim takeover);
- [ ] from the first day on which a build with notes (pklnx/dokumentum-legacy#14, part 2) runs on both devices: one note edit (add, change or
  clear), on the iPhone on one day and on the Mac on another.
- [ ] from the first day a build with saved views (pklnx/dokumentum-legacy#15, part 4) runs on both devices: one view saved, renamed or moved,
      on the iPhone one day and on the Mac the next; once in the week, one view deleted.
- [ ] from the first day a build with favorites and archive serial numbers (pklnx/dokumentum-legacy#14, part 3) runs on both devices: one
      favorite toggle and one "Assign Next Number" or typed number, on the iPhone on one day and on the Mac on another.
- [ ] once on each device, with a build with the downgrade guard (pklnx/dokumentum-legacy#54) on the device's synced Development store (part
      of the 1.0 acceptance, #41): Console (subsystem `space.pklnx.Dokumentum`, category `store`; start the Console
      stream first, then open the app) shows `Store check:` and the library opens. At the first launch on a store that
      a build before V5 wrote, `compatible(isCurrent: false)` is expected: the store then moves to V5. The next launch,
      after a quit, shows `compatible(isCurrent: true)`. Development builds run on these devices only before M7 (pklnx/dokumentum-legacy#2's
      P3). Log it in `Done:` as `store check iPhone/Mac`; if the Run is not on a soak day, the record is a comment on
      #41, linked from the soak log.

**At each day's end**, with both devices quiet (no event `running` in the Sync lab's event log): Sync lab › Export
state on both, then record:
- whether the first lines' `dump sha256` are equal, or, if not, whether they are equal after 5 minutes;
- the repair counts on each device (orphans, two files, thumbnails or texts, `id` duplicates, tombstones);
- the Sync lab's Dedupe line on each device: the mode, *settling* or *held by the mode*, rows deleted, and the
  deferred groups by reason;
- the sidebar footer's line on each device;
- any crash (summarized: exception type, crashed thread);
- a refused-store screen on either device (pklnx/dokumentum-legacy#54), with its `Store check:` verdict: it counts as a defect of the build under
  test. A background launch refused as `unreadable` exits with status 0 and leaves no crash report, so the crash
  criterion is unchanged.

**Log comment** on the issue, once a day:

```
Soak day <n>/7, <date>. Build: <short SHA of main> on both devices.
Used: iPhone yes/no, Mac yes/no.
Done: <imports and how>, <edits>, <rename/merge>, search yes/no, trash+restore yes/no,
      offline edit yes/no, Mac asleep with work pending yes/no, iPhone unopened yes/no,
      note edit iPhone/Mac/no, view saved/renamed/moved yes/no (on iPhone/Mac), view deleted yes/no,
      favorite iPhone/Mac/no, ASN iPhone/Mac/no, store check iPhone/Mac/n.a.
Dump at day's end: Mac <first 12 of dump sha256>, iPhone <first 12>; equal: yes / after 5 min / no.
Repair (Mac / iPhone): orphans <a>/<b>, two files/thumbnails/texts <a>/<b>, id duplicates <a>/<b>, tombstones <a>/<b>.
Dedupe (Mac / iPhone): <mode>/<mode>, settling <a>/<b>, deleted <a>/<b>, deferred by reason <conflict a, …>/<…>.
Footer: Mac "<line>", iPhone "<line>".
Crashes: none / <exception type, crashed thread>.
Defects: none / #<issue>.
```

**Days that count for a new field** (pklnx/dokumentum-legacy#14 Revision 1, R1.2, and RN2). A field's sync evidence is the equal dump hashes
at the end of at least two soak days on which the log says it was changed, once on the iPhone and once on the Mac
(for notes: `note edit iPhone` on one day, `note edit Mac` on another; for favorites and archive serial numbers the
same with `favorite` and `ASN`, pklnx/dokumentum-legacy#14 part 3). These items change no exit criterion and restart nothing. If the soak ends
before the field's build runs on both devices, or before two such days, the same edit and Sync lab › Export state on
both devices run on the next two-device days with a development build, and the log's `Done:` and `Dump` lines go onto
the field's issue (pklnx/dokumentum-legacy#14 for notes, favorites and archive serial numbers).

**New builds during the soak** are fine for merges that touch neither the model nor sync (T1). From the start of the
soak until part 4 merges, the coordinator holds every PR labelled `schema`, touching any `schema-v<N>.txt` or
`DokumentumSchemaV<N>` (the latest is V5, pklnx/dokumentum-legacy#335), or adding a version. A schema change, or a Development reset
in M3, restarts the soak from day 1.

**Exit criteria** (P11), all of them, then M3:
- 7 days;
- equal dump hashes at every day's end;
- no lost edit, no duplicate, no document stuck in processing after both devices were open, no crash;
- orphan counts not growing.

A defect is fixed by a PR; after the fix is installed on both devices, the soak needs at least 3 more clean days
(and 7 days in all).

**Saved views (pklnx/dokumentum-legacy#15, Done-when item V5; pklnx/dokumentum-legacy#14's plan, Revision 1, R1.2).** The daily view item changes no exit criterion
and restarts nothing. pklnx/dokumentum-legacy#15's sync evidence counts only days whose log says `yes` for `view saved/renamed/moved`: equal
dump hashes at the end of at least two such days, the view changed on the iPhone on one of them and on the Mac on the
other (RN2). If the soak ends before that, the same item and Sync lab › Export state on both devices run on the next
two-device days with a development build, and the log's `Done:` and `Dump` lines go onto pklnx/dokumentum-legacy#15.

## Production deploy (M3)

"Deploy Schema Changes…" copies **the whole Development schema** (every record type, field and index) to
Production. It cannot be undone, and Production can never drop a field or change its type. So the Development schema
is compared field by field with the frozen snapshot first.

Do steps 1–5 in one sitting: export right before the deploy, and run no other build against Development between
step 1 and the deploy (step 5). If a script PR or a decision interrupts the sitting, export and compare again before
deploying.

**Dry run** (once, right after pklnx/dokumentum-legacy#155 merges, or on soak day 1). Steps 1–3 below with the development build of `main`
at that time, posted on the issue, then stop: no deploy, and no reset of its own. It checks the script against the
first real export early. A difference in the script's own table or language gets its script PR now, not at M3; a
stray field is classified as in "Classifying a failed comparison" (a reset decided then costs at most the soak's
first day). M3 itself still exports and compares again after the soak.

1. [ ] **The build.** On the maintainer's Mac, run from Xcode a Debug build (the Sync lab exists only in Debug) of `main`
   at a commit whose latest snapshot `Packages/DokumentumCore/Tests/DokumentumCoreTests/Schema/schema-v<N>.txt` (V5
   since pklnx/dokumentum-legacy#335; `DokumentumSchemaV<N>`, which the Sync lab initializes) is the one part 4 freezes: no schema
   PR has merged since the soak started (T1). It is development-signed, so it talks to CloudKit
   Development. Then Sync lab › "Initialize CloudKit schema". Post the commit SHA.
2. [ ] **The export.** Either way:
   - CloudKit Console › `iCloud.space.pklnx.Dokumentum` › Development › Schema › export; or
   - in Terminal. Once: create a management token in the CloudKit Console and run
     `xcrun cktool save-token --type management`, which asks for it at a hidden prompt and keeps it in the keychain
     (never as an argument, never on GitHub). Then:
     ```sh
     xcrun cktool export-schema --team-id 88GY2V9C2A --container-id iCloud.space.pklnx.Dokumentum \
       --environment development --output-file dokumentum-development.ckdb
     ```

   Post the file on the issue. GitHub does not accept a `.ckdb` attachment: paste it as text in a collapsed block
   (`<details>`, the export inside a code block), or rename it to `dokumentum-development.txt` and attach that. It
   holds the schema only, no records.
3. [ ] **The comparison.** An agent saves the posted export and runs, from the repository root at the commit of step
   1:
   ```sh
   python3 scripts/check-cloudkit-schema.py dokumentum-development.ckdb
   ```
   Without `--snapshot` it compares with the latest `schema-v<N>.txt`, the version the build of step 1 initialized.
   It posts the whole output: every record type field by field (`ok`, `implicit`, `system`, `EXTRA`, `WRONG TYPE`,
   `MISSING`), the indexes, the implicit `NUMBER` fields, the roles and the grants, and the last line, `CLEAN` or
   `NOT CLEAN`. Clean means:
   - the record types are exactly `Users`, `CD_<Entity>` for the eight entities (V4 added `CD_SavedView`), and `CDMR`;
   - every field is an attribute or to-one relationship of the latest version with its type, a system field
     (`___…`), `CD_entityName`, a `CDMR` field, or the `CD_<attribute>_ckAsset` field (ASSET) of a string or binary
     attribute. Apple, "Reading CloudKit Records for Core Data": every variable-length attribute (String, Binary Data)
     gets that field, so V1 has 14 of them (12 strings, 2 binaries), V2 20 (its six rule fields are strings), V3 23
     (`deadlineDay`, `deadlineLabel` and `deadlineDismissedDay` are strings, the two deadline dates are not), V4
     26 (`Document.notes`, `SavedView.name` and `SavedView.filter` are strings; `isFavorite`, `archiveSerialNumber` and
     `sortOrder` are not) and V5 the same 26 (`tiebreaker` is a `uuid`, which has none); a `uuid`, `date`, `int64` or
     `bool` attribute never has one;
   - an `int64` or `bool` field may be `NUMBER` (or `NUMBER PREFERRED AS INT64`): that is how CloudKit Development
     types a numeric field that a save created before the schema initializer ran (Apple, "Integrating a Text-Based
     Schema into Your Workflow"). It is listed as `implicit`, not as a problem. A `NUMBER` field anywhere else is a
     stray field or a wrong type;
   - nothing of the latest version is missing, and nothing in the file is unknown.
4. **If not clean, classify every problem first**, before any reset ("Classifying a failed comparison" below).
5. [ ] **If clean:** CloudKit Console › Development › "Deploy Schema Changes…" to Production. **This cannot be
   undone.** Post the date. Part 4 (#22) then lists every version up to the deployed one in
   `production-versions.txt` (`1`–`5` once V5 is in the build: the migration tests keep real V1 to V4 stores,
   so V1 to V4 stay frozen too).
6. **If a stray field or a wrong field type remains** (an extra record type or field, for example from an earlier
   draft or a branch run on a device, or a field of the snapshot with another type) and the maintainer decided on the reset: **do not
   deploy.** Instead:
   1. [ ] CloudKit Console › Development › "Reset Development Environment". It deletes all Development records and
      the schema, the soak's and the protocol's data included.
   2. [ ] The clean slate on both devices ("Clean slate", for a development build), so that no local store re-uploads
      records under the old schema.
   3. [ ] Install the current development build again on both devices, and repeat steps 1–3.
   4. [ ] Restart the soak from day 1 (M2), then M3 again.

**Classifying a failed comparison.** An agent sorts each problem of a `NOT CLEAN` result into one of two kinds and
posts the classification with its evidence. Nothing is reset before that.
- **The script's own table or language** (the mirroring or CloudKit produces something the script does not know):
  an unknown statement, type or qualifier from the CloudKit Schema Language; a field that the mirroring documents
  or produces on every record type of its kind (as the `_ckAsset` fields are); a `CDMR` or system field the script
  does not list. Evidence: Apple's documentation, or the same field after a fresh "Initialize CloudKit schema".
  Fix: a script PR (reviewed like any PR), then the comparison runs again on the same export. No reset.
- **A stray field or a wrong field type**: a record type or field that no attribute or relationship of the snapshot
  and no documented mirroring rule explains (left from an earlier model draft or a branch build run on a device), or a
  field of the snapshot with another type than the table gives. Fix: a reset (step 6). It deletes the soak's data and restarts the soak, so
  **the maintainer decides it**, on the agent's classification and recommendation.
- If a problem fits neither kind, the agent says so and asks the maintainer; there is no deploy and no reset until
  it is decided.

**The reset rule.** Every "Reset Development Environment" (step 6 here; C7 in M1 needed none, pklnx/dokumentum-legacy#54, item 2) is
followed by the clean slate on both devices and a fresh install of the development build, and restarts the soak from
day 1. A reset without the
clean slate lets the old local stores upload their records again and re-create the old fields.

## Clean slate

**Why.** A development build's store holds Development-mirrored synthetic documents. A TestFlight build has the same
bundle ID (`space.pklnx.Dokumentum`), so it would open that store and upload them into Production, the maintainer's
real archive. The per-device settings (classification switch, re-queue flag) live in the same container.

**When.** Before the first TestFlight install (M7), and after every Development reset (M1, M3), where a development
build is installed again afterwards. After M7, pklnx/dokumentum-legacy#2's P3 holds: no development build goes onto these two devices again.

**iPhone**
- [ ] Delete the Dokumentum app (touch and hold the icon › Remove App › Delete App). Its container, its app group
      container and its defaults go with it.

**Mac**
1. [ ] Quit Dokumentum (⌘Q).
2. [ ] List every copy of the app that Spotlight knows:
   ```sh
   mdfind "kMDItemCFBundleIdentifier == 'space.pklnx.Dokumentum'"
   ```
   - Development builds under `~/Library/Developer/Xcode/DerivedData/Dokumentum-…/`: move each `Dokumentum-…`
     folder to the Trash in Finder (Go › Go to Folder… `~/Library/Developer/Xcode/DerivedData`).
   - Any other copy that is not an Xcode archive: move it to the Trash.
   - **Xcode archives** under `~/Library/Developer/Xcode/Archives/` may stay; they are needed to symbolicate crash
     reports. Spotlight indexes them, so their `Products/Applications/Dokumentum.app` is an expected hit. An archived
     app is development-signed: **never launch it**, and never open it from Spotlight. To keep it out of the list,
     move the archives off the Mac instead.
3. [ ] Finder › Go › Go to Folder… `~/Library/Containers/space.pklnx.Dokumentum` › move the folder to the Trash, then
      empty the Trash. (Terminal cannot remove another app's container without extra privacy permissions.)
4. [ ] For M7: install from TestFlight, then run `mdfind` again. It lists `/Applications/Dokumentum.app` and,
      if they stayed, the archived apps under `~/Library/Developer/Xcode/Archives/`. Nothing else.

## Device checklist (M8)

Run on the TestFlight build. Test documents: two or three generated, non-sensitive PDFs or scans of printed test
pages (P10), named so that they are recognisable (for example `Testdokument 1`). Post each item as pass or fail.

**Both devices**
1. [ ] Dokumentum is installed from TestFlight, and TestFlight shows `X.Y.Z (B)`: the version and the build number
   of the upload.
2. [ ] On first launch the library is empty: nothing from Development appears (the clean slate worked).
3. [ ] The sync line in the sidebar footer shows sync on, with no error.
4. [ ] Settings › Suggestions: "Suggest metadata with Apple Intelligence" is on (on the Mac ⌘,; on the iPhone the
       gear in the sidebar).
5. [ ] The icon and both accent roles (tint and fill) look right in light and dark mode (P3, P4).

**iPhone**

6. [ ] Scan a test page: it lands in the inbox with text and a thumbnail, and gets suggestions if Apple Intelligence
       is available.
7. [ ] Share a test PDF from Files through the share extension: it is imported on the next activation of the app.
8. [ ] Import a photo of a test page from the library.
9. [ ] Lock the phone during processing: processing resumes.

**Mac**

10. [ ] Import a test PDF with ⌘O, and one with drag and drop.
11. [ ] In Terminal:
    - `codesign -dv /Applications/Dokumentum.app` shows `runtime` in its flags (P1);
    - `codesign -d --entitlements :- /Applications/Dokumentum.app` shows the App Sandbox, the CloudKit container
      `iCloud.space.pklnx.Dokumentum`, `com.apple.developer.aps-environment` set to `production`, and no
      `get-task-allow`.

**Across the devices (Production)**

12. [ ] A test document imported on the iPhone appears on the Mac with its file, thumbnail and text, and the other way
        round. A title or tag edit on one device appears on the other. Search on the other device finds the text.
        Moving to the trash on one device moves it on the other, and restoring works the same way.
        - [ ] After a move, the notice appears and Undo restores (pklnx/dokumentum-legacy#16, part 2).
        - [ ] The trashed document shows 30 days left on both devices (pklnx/dokumentum-legacy#16, part 2).
        - [ ] With VoiceOver on, the notice stays until closed (pklnx/dokumentum-legacy#16, part 2).
        - [ ] A search saved as a view on the iPhone ("Save View…") is under "Views" on the Mac and lists the same
              documents; renamed on the Mac, it shows the new name on the iPhone (pklnx/dokumentum-legacy#15, part 4).
        - [ ] On the iPhone a document gets a note with a link, the star (favorite) and "Assign Next Number"; on the
              Mac after sync the note shows and its link opens the browser, the document is under Favorites, and its
              number shows in the row and the info panel (pklnx/dokumentum-legacy#14, part 3). At most 5 minutes with the item above; also
              run once at the first two-device session after the merge (M1's results or soak day 1).
13. [ ] An edit made on the iPhone in Airplane mode arrives on the Mac after reconnecting.
14. [ ] The test documents are moved to the trash and the trash is emptied on one device; they are gone on both.
15. [ ] The guard's verdict (pklnx/dokumentum-legacy#54), read from the TestFlight build's own log: after the library has synced, quit the app
    and open it again on each device. The log (Console, subsystem `space.pklnx.Dokumentum`, category `store`; on the
    iPhone through the Mac's Console with the phone connected; start the Console stream first, then open the app)
    shows `Store check: compatible(isCurrent: true)` for that launch, and the library opens. No development build is
    run for this (pklnx/dokumentum-legacy#2's P3).
16. [ ] No crash:
    - Mac: no `Dokumentum` report in `~/Library/Logs/DiagnosticReports`;
    - iPhone: no `Dokumentum` entry under Settings › Privacy & Security › Analytics & Improvements › Analytics Data;
    - none in TestFlight's crash feedback.

## What goes on the issue

| Step | Post |
|---|---|
| Gate | release commit SHA, Xcode Cloud `Release` check runs, the `pr-gate.sh check` summary, local UISmoke and Release build results |
| M0 | done, date (done 2026-11-13) |
| M1 | protocol results (on pklnx/dokumentum-legacy#31); C7 decided: no change (pklnx/dokumentum-legacy#54, item 2) |
| Dry run | build SHA, the export, the comparison output and the classification of any problem |
| M2 | one log comment per day (template above), then the result against the exit criteria |
| M3 | build SHA, the export (as text or `.txt`), the comparison output, the deploy date or the reset |
| M4 | platforms, bundle ID, category, internal group |
| M5 | the OK, with version, release commit and gate results |
| M6 | validation and upload results, the tag, `codesign -dv` of the archived Mac app, the privacy report |
| M7 | done on both devices, `mdfind` output with `~` for the home folder |
| M8 | device checklist items 1–16, pass or fail |

Everything under "Real data on GitHub": from M8 on, only the test documents are named, and crashes are summarized.
