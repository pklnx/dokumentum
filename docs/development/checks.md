# Logging, checks and CI

The logging rules, the Linux checks, the pre-merge gate, Xcode Cloud, the release gate and the secret scan.
The other topics: [index.md](./index.md).

## Logging

Every logger comes from `Log` (`DokumentumCore`): categories `store`, `sync`, `repair`, `import`, `processing`,
`search`, `reminders`, `spotlight` and `archive`, subsystem `space.pklnx.Dokumentum`. Counts, enum states and error
domain and code are `.public`; names, titles, paths, text and `localizedDescription` are `.private`. App code never
prints, and a crash message is a fixed text. `scripts/check-logging.py` enforces this in the app, the share extension
and the packages' library code.

## Checks

| Check | Where | What it does |
|---|---|---|
| `lint` | GitHub Actions (hosted runner `ubuntu-latest`), `checks.yml` | Python only. Runs the self-tests of the check scripts, validates `.github/labels.json` (`scripts/check-labels.py`) and the project's invariants (`scripts/check-project.py`, also: only the classifier imports `FoundationModels`; only `SystemSpotlightIndex` and its mapping test import `CoreSpotlight`, only `STORE_OPEN_FILES` (the store, its compatibility check, the Sync lab's schema initializer, the refused-store fixture and `TestStores.swift`) open or touch a store file directly (`ModelContainer(`, `ModelConfiguration(`, `addPersistentStore(`, the Core Data containers and descriptions, store metadata, migrate, replace and destroy; pklnx/dokumentum-legacy#54, item 8), and both app Info.plists list exactly `NSUserActivityTypes = [com.apple.corespotlightitem]` (pklnx/dokumentum-legacy#13, part 2); the app icon's layers and the brand files in `docs/brand/` are pinned SVG files from the pinned design-system release, and `icon.json`'s order, opacities, ground and overrides are pinned (no plain key next to a `-specializations` list); the accent's colour sets reach 4.5:1 in both roles, the brand accent's colours are pinned exactly (`ACCENT_PINS`: `AccentColor`, `AccentFill` and the extension's `AccentColor`, light and dark), the date picker's own colour set `DatePickerTint` reaches 4.5:1 on the backgrounds of `DATE_TINT`, its colour is used only in `Dokumentum/Platform/DatePickerTint.swift` and every `DatePicker` of `Dokumentum/` takes `.datePickerTint()` (#67, see "The date picker's tint"); every prominent or default button of `Dokumentum/` that reaches the Mac takes `.tint(Color(.accentFill))` (a default button: the forms `.keyboardShortcut(.defaultAction)`, `KeyboardShortcut.defaultAction` and `.return`, `KeyEquivalent.return`, `"\r"` or `"\n"` with `modifiers: []`, also inside `KeyboardShortcut(...)`; not seen: a `modifiers` value held in a variable and the `.init(...)` forms; the fill counts for the Mac outside every `#if`, in `#if os(macOS)` or in the `#else` of `#if os(iOS)`, for a prominent button only outside every `#if`, #66), no tint colour outside the list, and `.white` only where listed, and the extension has neither (pklnx/dokumentum-legacy#458); every `.swipeActions` block takes an explicit fill per button (`Color(.accentFill)` or `Color(.destructiveFill)`), a destructive one `Color(.destructiveFill)`, no red fill (`Color.red`, `.background(.red)` ...), `DestructiveFill` reaches 4.5:1, and the extension has none of these (pklnx/dokumentum-legacy#464); no tracked file is binary, see [look.md](./look.md)), keeps the privacy manifests matched to the required-reason APIs the shipped code uses (`scripts/check-privacy-manifest.py`), flags tests that wait for time (`scripts/check-test-waits.py`), checks the logging rules (`scripts/check-logging.py`), checks the references between the docs (`scripts/check-doc-references.py`, see "Doc references"), that a bare issue or PR number can be one of this repository (`scripts/check-issue-references.py`, see "Issue references"), that `LICENSE` is the pinned copy of the design system's licence and that `NOTICE`, `BRAND-ASSETS.md` and the License section of `README.md` carry what they must, with every app icon file and every image outside the test folders listed as a brand asset, that no tracked text file, tracked path or tracked symlink's link text holds a path of the build machine, a model name, a personal e-mail address or an App Store Connect account URL, also when escaped, percent-encoded or split by invisible characters (T1, with `--text <label>` for a text on stdin such as an issue's; empty input fails) and that no handover is tracked, `.claude/HANDOVER.md` or any other path naming one (T2), all in `scripts/check-public-tree.py` (pklnx/dokumentum-legacy#472); and that the schema snapshots are additive and meet the CloudKit rules (`scripts/check-schema-snapshots.py --base`, with the full history checked out). The self-tests include `scripts/check-cloudkit-schema.py`, which compares an exported CloudKit schema with a snapshot before a Production deploy ([release.md](./release.md), M3); it runs on an export only in M3, not in `lint`. |
| `localization` | GitHub Actions, `checks.yml` | `scripts/check-localization.py --catalog`: every entry of `Dokumentum/Localizable.xcstrings`, of the share extension's `DokumentumShare/Localizable.xcstrings`, of `Dokumentum/InfoPlist.xcstrings` (the camera permission text, pklnx/dokumentum-legacy#5) and of `Dokumentum/AppShortcuts.xcstrings` has a finished German translation (a plural `one` and `other`; a German `stringSet` has as many values as the English one, as a project rule), none is stale and none is `needs_review` in any language. `AppShortcuts.xcstrings` must also match the phrases in `Dokumentum/Features/Intents/DokumentumShortcuts.swift` (one entry per shortcut, keyed by its first phrase, the English `stringSet` holding the phrases). In build mode (`scripts/check-localization.py <derived data>`, the gate and Xcode Cloud) the script also runs `xcrun xcstringstool sync` on a copy of each built target's catalog and fails if the parsed JSON differs from the committed file, which is what Xcode's IDE would rewrite (pklnx/dokumentum#51); a build without the app's `ExtractedAppShortcutsMetadata.stringsdata`, or with an empty `AppShortcuts` table, is an error. The comparison is of parsed JSON only: key order, indentation and the final newline are not compared, so the device check has to show whether Xcode reformats the files. Strings that only one platform's code uses carry `extractionState: manual` with an English value equal to the key; `manual` turns off stale detection for them, so removing such a string from the code is not noticed. The build mode skips `InfoPlist.xcstrings`: it has no `.stringsdata`. |
| `kit-linux` | GitHub Actions, `checks.yml` | The only job with the Swift toolchain (`.github/actions/install-swift`, pinned with a SHA-256 per Ubuntu release, one download per run): `swift format lint --strict` with the committed `.swift-format`, then the `DokumentumKit` tests, which include `DokumentumTestSupportTests`. |
| `secret-scan` | GitHub Actions, `secrets.yml` | Installs the pinned gitleaks, runs the scan's self-test (`scripts/secret-scan-test.sh`), then scans the commits the PR adds (`scripts/secret-scan-range.sh` prints the range). |
| `app-tests` | Commit status, posted by `scripts/pr-gate.sh run` on the build machine (the coordinator) | Required. The PR check for build and app tests, run at the pre-merge step: the `Dokumentum` scheme, test plan `Default` on a fresh iPhone simulator and on macOS, the localisation check on the derived data, `UISmoke` compiled, and Core on a one-thread pool when in scope; a docs-only pull request gets it without a build. See "The pre-merge gate". |
| `Dokumentum \| Nightly \| …` | Xcode Cloud, workflow `Nightly` | Not required. The `Default` plan on `main`, every night, on Apple's machines (see "Xcode Cloud"). The GitHub Actions workflow `nightly-watch` (`nightly-watch.yml`, on the hosted `ubuntu` runner) turns a red or missing run into an issue labelled `nightly` (see "A red nightly run"). |
| `Dokumentum \| Release \| …` | Xcode Cloud, workflow `Release` | Not required. The `Default` plan on `release/<version>`, before a TestFlight build ([release.md](./release.md), "Gates before a TestFlight build"). |

**Actions minutes.** The repository is public, and standard GitHub-hosted runners cost no minutes on a public
repository. The four Linux checks take about 10 minutes per run (each job rounded up to a whole minute: `lint` 2,
`localization` 1, `kit-linux` 6, `secret-scan` 1), about 36 per merged PR (3.6 runs; pklnx/dokumentum-legacy#449). The minutes per job come
from one run each on the hosted runners (2026-11-25); the PR text of pklnx/dokumentum-legacy#450 has the durations.

Run the Python checks from the repository root:

```sh
python3 scripts/check-labels.py --self-test
python3 scripts/check-labels.py
python3 scripts/check-project.py --self-test
python3 scripts/check-project.py
python3 scripts/check-privacy-manifest.py --self-test
python3 scripts/check-privacy-manifest.py
python3 scripts/check-localization.py --self-test
python3 scripts/check-localization.py --catalog
python3 scripts/check-test-waits.py --self-test
python3 scripts/check-test-waits.py
python3 scripts/check-logging.py --self-test
python3 scripts/check-logging.py
python3 scripts/check-schema-snapshots.py --self-test
python3 scripts/check-schema-snapshots.py --base origin/main
python3 scripts/check-cloudkit-schema.py --self-test
python3 scripts/check-doc-references.py --self-test
python3 scripts/check-doc-references.py
python3 scripts/check-public-tree.py --self-test
python3 scripts/check-public-tree.py
python3 scripts/nightly-watch.py --self-test
python3 scripts/app-scope.py --self-test
bash scripts/pr-gate.sh --self-test
```

`--catalog` only reads the catalogs. `python3 scripts/check-localization.py <derived data path>` also
finds strings the code uses that never reached their target's catalog: `xcodebuild` does not add them, only
Xcode's IDE does. Run it after a build with `-derivedDataPath <derived data path>`. A macOS build has no
strings of the iOS-only extension, so they are checked only once its target was built.

**The date picker's tint (#67, part A of #45).** `scripts/check-project.py` holds three things for it, apart from the
brand accent's rules above.
- **`ACCENT_PINS`:** the exact colours of `AccentColor` (`#484aaa` light, `#9791f1` dark), `AccentFill` and the
  extension's `AccentColor` (`#484aaa`), so the lighter tint of the date picker cannot change the brand accent unseen:
  the contrast check alone passes any value of at least 4.5:1.
- **`DATE_TINT`:** the backgrounds `DatePickerTint` must reach 4.5:1 on, dark `0x3E3E42` (the open capsule), `0x424245`
  (the popover's chevron on the glass) and `0x595967`, light `0xEFEFF0`, `0xFFFFFF` and `0xE5E5F5`. `0x595967` is
  **one measured cell, not the grid**: the lightest pixel of today's disc on 4 December 2026 (row 1, Friday) at the tint
  `#d4d2f9`. The glass follows what lies under the popover, so other cells can be lighter or darker; no check or test
  sees them (`look.md`, "Date picker tint"). **Whoever changes the tint measures that cell again** (the date picker
  test attaches the disc and the ratio, `ui-tests.md`) and changes `0x595967` with it. The same holds for `0xE5E5F5`
  in light.
- **The colour and the modifier.** `Color(.datePickerTint)` appears only in `DatePickerTint.swift`, as the one
  `.tint(Color(.datePickerTint))` inside `#if os(iOS)`; in any other file of `Dokumentum/` or `DokumentumShare/` every
  form of the colour fails (`Color.datePickerTint`, `UIColor.datePickerTint`, `ColorResource.datePickerTint`, the names
  `"DatePickerTint"` and `"datePickerTint"` in a string, the modifier without its call) and only the call
  `.datePickerTint()` passes. Every `DatePicker` of `Dokumentum/` (`DatePicker(`, `DatePicker<...>(`,
  `DatePicker.init(`, the Debug sync lab's included; any other use of the name fails) has `.datePickerTint()` in the 6
  lines after its call and its trailing closure, and the extension has no `DatePicker`. A text pattern: not seen are a
  picker built in a helper whose view is returned without the modifier, a name put together from pieces, and a modifier
  that belongs to the next view.

**Doc references.** `python3 scripts/check-doc-references.py` (from anywhere in the repository; `--self-test` for its
own cases) reads `docs/**/*.md`, `CLAUDE.md`, `README.md` and `.claude/*.md` (all text), and the comments of Swift files
(`//` and `/* */`), Python files (`#` and docstrings), `.github/**/*.yml` and `scripts/*.sh`. It fails when a
`docs/development/<file>.md` path does not exist, a relative Markdown link or its `#anchor` does not resolve, or a
`<file>.md, "<Section>"` (or `"<Section>" in <file>.md`) reference finds no heading or bold phrase (`**...**`, any bold
text, not only a paragraph lead) in that file. The quotes may be straight or curly, and the quoted name may wrap across
lines. References with words between the file and the quote (`release.md, M1: "..."`) and sections named without a file
are not checked; the script's header lists the rules.

**Issue references.** `python3 scripts/check-issue-references.py` (from anywhere in the repository; `--self-test` for
its own cases) reads every tracked text file, all of it: code, comments, strings, docs and the `"comment"` values of the
string catalogs (#47). A bare `#<n>` means an issue or PR of this repository; one of the private previous repository,
`pklnx/dokumentum-legacy`, is written `pklnx/dokumentum-legacy#<n>`, and any other repository `<owner>/<repo>#<n>`. The
check fails a bare `#<n>`, `pklnx/dokumentum#<n>` or `github.com/pklnx/dokumentum/(issues|pull)/<n>` with `<n>` above
the ceiling and prints the fix; the qualified forms of other repositories pass whatever the number. A reference is `#`
and 1 to 4 digits without a leading zero, with no word character, `&`, `#`, `/`, `{` or `$` before the `#` (a `/` is
allowed after `#<digits>/`, as in `#14/#15`) and no word character or `-` after the number, so hex colours, anchors,
`${#2}`, `&#38;` and `page#12` are not references. The ceiling is `max(FLOOR, H) + SLACK`: `FLOOR` (47) is the highest
number this repository had when the check was written, `H` the highest `(#<n>)` that ends the subject of the last 300
first-parent commits of `HEAD` (squash merges are named after their PR, and issues and PRs share one number sequence),
`SLACK` (40) covers issues and PRs that exist but are not merged yet. No network: without readable history (a shallow
clone) `H` is `FLOOR`, and the summary line (`scanned F files, R references: B bare, Q qualified; ceiling C ...`) says so.
The run fails when it scans fewer than 500 files or finds fewer than 100 references, so a broken pattern cannot pass,
and a file with a NUL byte in its first 8 KB is skipped and named. If a real issue above the ceiling is cited, raise
`FLOOR`; an `ALLOWED` entry (path, exact line, reason) is for a line that must stay as it is and is none today. The
self-test builds its fixtures at run time, so the script's own text holds no number above the ceiling.
*The known weakness:* a bare number of the previous repository that is at or below the ceiling is also a valid number
here, so the check cannot catch it. At the start the ceiling is 87 and catches most of the previous repository's
numbers (it reached 480); but it grows with this repository, at about the pace the previous one grew (some 90 numbers
a week), and passes the previous repository's highest number (480) in roughly five weeks. From then on it catches only
typos and numbers above the ceiling. So in the first weeks a reviewer reads the references a PR adds; the likeliest
source of a stale bare number is a note outside the repository that an agent copies from.

**Release gate.** No GitHub Actions workflow builds or tests the app; the release gate is in
[release.md](./release.md), "Gates before a TestFlight build". The by-hand macOS release workflow and its composite
action were removed (pklnx/dokumentum-legacy#475): they named a hosted macOS runner label, and a workflow of a public repository should name
no label that a self-hosted machine could ever answer; the workflow had been red since 2026-11-12 (pklnx/dokumentum-legacy#173, pklnx/dokumentum-legacy#191), and its
job is covered by Xcode Cloud `Release`, `scripts/pr-gate.sh check <release sha>` and the local `UISmoke` and Release
builds of the release gate.

### The pre-merge gate

The PR check for build and app tests (pklnx/dokumentum-legacy#394, maintainer's decision D+ of 2026-11-22). There is no app build in the pull
request's own pipeline: before the merge, the coordinator runs `scripts/pr-gate.sh` from the repository on the build machine,
and only a green run posts the commit status `app-tests`, which the ruleset `main` requires. The Linux checks stay
required, and the ruleset requires branches to be up to date with `main` (strict). `scripts/pr-gate.sh` and
`scripts/app-scope.py` are gate files: a change needs the maintainer's explicit OK (`CLAUDE.md`, ticket flow step 7).

```sh
bash <gate worktree>/scripts/pr-gate.sh run <pr> --work <scratchpad>    # the gate: posts on green only
bash <gate worktree>/scripts/pr-gate.sh check <sha> --work <scratchpad> # the same run on any commit, posts nothing
bash <gate worktree>/scripts/pr-gate.sh verify <pr>                     # read only, for the pre-merge comment
bash scripts/pr-gate.sh --self-test                                     # fakes only, in `lint`
```

**The build lock from the machine.** `run` and `check` read the build lock's path from `DOKUMENTUM_BUILD_LOCK`
([process.md](./process.md), section 6, "Machine values"). Unset, empty, not absolute or with a missing parent folder,
they stop before any step: no `gh` call, no run folder, no build, nothing posted. `verify` and `--self-test` do not
need it.

**Where it runs.** Only the coordinator runs it, never a sub-coordinator, from its own worktree of `origin/main`, never
from a pull request's tree: a PR could otherwise change the script that judges it. After its fetch, the script refuses
to run from a checkout whose `HEAD` is not a commit of `main`, from the PR's head, or with changes in its own two
files.

**`run`, in order.** Any refusal or failure stops the run, and nothing is posted. A stop once the run's folder exists
and before the first build also writes the run's `summary.md`, headed "red, stopped before a verdict on the head", with
the reason. Such stops are: a fresh worktree that cannot be added, is not at the head, is not clean or has
`Config/Local.xcconfig` (step 5); the lock that stays held (step 6); no Xcode for the pin or a failed toolchain check
(step 7); a failed `simctl list` or a device list that cannot be read, a leftover gate device that cannot be deleted, or
a device that is not created or does not boot (step 8). A failed build, localisation check, test run or `UISmoke`
compile, or a failed, timed-out or empty one-thread Core run, is a plain "red". An interrupt (INT, TERM, HUP)
before the verdict writes no summary.
1. The PR (`gh pr view`): not a fork, base `main`, open.
2. The head: fetched without `FETCH_HEAD` into `refs/remotes/pr-gate/<pr>`; it must equal gh's `headRefOid`. That SHA,
   computed by the script, is the only one it posts for.
3. Strict: `origin/main` must be an ancestor of the head, else "update the branch from main first". The script never
   merges or pushes.
4. The scope (`scripts/app-scope.py`, from the gate's own checkout): if every changed file since the merge base is a
   docs file (`docs/**`, a `*.md` in the root or in `.claude/`, `.github/ISSUE_TEMPLATE/**`, `.github/labels.json`;
   renames with both names), the status "docs only: no app build" is posted without a build. Anything else, an empty
   diff or an error is a full run. Its `--core` rule also says whether Core or its test hooks changed: anything under
   `Packages/` or `.xcode-version` runs the one-thread step. Renames count both names; an empty diff or error runs it
   too. Only exit 0 with exactly `none` skips it; an empty or unknown answer and every non-zero exit run it.
5. A fresh worktree of the head (`git worktree add --detach` under `--work`), checked: at the head, `git status
   --porcelain --ignored` empty, no `Config/Local.xcconfig`. `--work` must exist and lie outside every working tree of
   the repository: the main one and each linked worktree that `git worktree list` shows whose folder exists, other
   sessions' and agents' included.
6. The build lock, the agents' lock (`process.md`, section 6): a `mkdir` loop every 10 s for up to 60 minutes. It is
   held from before the toolchain check (its `xcodebuild -version` and `-showsdks` are `xcodebuild` runs too) to after
   the one-thread Core run (or the device's deletion when it does not run), and it is removed only if this run's own
   `mkdir` created it. A lock that stays held fails the run with its age; it is never removed.
7. The toolchain: the Xcode of `.xcode-version` (`DEVELOPER_DIR`, selected before the lock),
   `ci_scripts/ci_post_clone.sh` as the version check, the soft open-file limit raised to 10,240,
   `XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig` and `TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE=1`.
8. A fresh device: leftover `dokumentum-gate-*` devices are deleted by UDID (each gate run holds the lock while its
   device lives, so any such device is a leftover), then `dokumentum-gate-<pr>-<sha7>` (iPhone 18 Pro, iOS 27.0) is
   created and booted with `simctl bootstatus -b`, without a window, and used by its UDID only. Never `shutdown all`,
   `erase`, `delete unavailable` or `open -a Simulator`; agents' devices are never touched.
9. On iOS, then on macOS, on fresh derived data: `build-for-testing -testPlan Default`, `check-localization.py` on the
   derived data, `test-without-building -testPlan Default` with a result bundle, and `build-for-testing -testPlan
   UISmoke` (compiled, not run). Full logs go to the run's `logs/`.
9a. Only after both platforms passed, after the device is deleted, under the lock: the Core tests on a one-thread
    pool (pklnx/dokumentum-legacy#399; command in [testing.md](./testing.md), "The strict-pool step (pklnx/dokumentum-legacy#174)"). The command alone gets
    `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, `DOKUMENTUM_PLIST_JANITOR=0` and `DOKUMENTUM_TEST_TIMEOUT_SCALE=1`;
    `--scratch-path <run>/spm-core` keeps build products outside the worktree, fresh for each run. Build and test
    share a 20-minute bound. The gate polls every second and stops the step's tree at the bound itself; "timed out"
    is decided once the tree is gone, with exit 124. Its own summary row shows time to the timeout (escalation follows),
    or elapsed time and test count, with known issues counted apart. The filtered `logs/core-one-thread.log` leaves
    out `CoreData: ` lines and ends with their count; the exit comes from `swift`, not the filter. Interleaved text
    can be dropped too: a lost summary line makes the run red. This is the only automated run of the SQL evidence
    tests (`.enabled(if: SQLLog.isReadable)`, skipped in Default).
    An out-of-scope PR reads "skipped by scope"; `check <sha>` always runs it. A docs-only head has no step or row.
    After a failed Default run the row reads "not run". The bound stays 20 minutes independently of pklnx/dokumentum-legacy#420;
    changing it needs its own gate PR.
10. The verdict, from `xcrun xcresulttool get test-results summary` and `tests`: result `Passed`, 0 failed, and each of
    the four `Default` targets (`DokumentumKitTests`, `DokumentumTestSupportTests`, `DokumentumCoreTests`,
    `DokumentumTests`) with at least one passed test on each platform; the builds and localisation checks passed.
    Expected failures (`withKnownIssue`, `XCTExpectFailure`) are counted apart, in the summary's platform rows and per
    target, and do not count as passed tests. The Core step must be `ok` or skipped by scope: a failed exit,
    failed last summary, timeout or no passed test is red. Exit 0 alone is insufficient.
11. The re-check: gh's `headRefOid` is read again; if the head moved, nothing is posted.
12. On green only: the summary comment (`gh pr comment`), then `gh api repos/pklnx/dokumentum/statuses/<sha>` with
    `state=success`, `context=app-tests`, a description such as "Default passed: iOS 4,354, macOS 3,273; UISmoke built;
    Core one-thread passed; gate 1a2b3c4" (at most 140 characters) and the comment's URL as `target_url`.
    An out-of-scope step says "Core one-thread: not in scope". There is no `failure` status.
13. Cleanup (also on INT, TERM and HUP): this run's step tree (`xcodebuild` or `swift`) is frozen, then sent TERM
    and CONT, then KILL after five seconds if needed. Signals are deferred through the tree kill; cleanup also stops
    the gate's poll sleep. A process that forks from its TERM handler can leave a child behind. A SIGKILL of the
    gate during the brief freeze can leave a stopped tree; its "freezing the step's tree" log is the clue.
    Process-table exhaustion is another residual: the poll and tree guard need to fork, so under fork failure the
    bound does not hold. The subsequent child wait (including cleanup's reap) can hold the build lock indefinitely.
    The device is deleted, the lock released if it is the run's, the worktree removed and the derived data and
    `spm-core` deleted, each only under `--work`. The script's own
    temporary folder (`pr-gate.XXXXXX` under `TMPDIR`) is deleted too. A red run keeps its logs and result bundles. The
    run's `summary.md` and `summary.json` stay in either case.
    The summary names result bundles and logs relative to the run folder and holds no path of the build machine; post
    `summary.md` as written (the terminal lines of the gate name local paths and are not for posting).

**When the coordinator runs it**: at the pre-merge step, once every required review has approved this head (or a head it
reaches only through clean merges of `main`, see below; the first review, the second at `risk: critical`, the loop
review and their deltas), no fix round is planned, the four Linux checks are green and the branch contains `main`'s tip.
An earlier run is wasted: a fix round makes a new head.

The reviewed-head test: the latest approving review of each required reviewer names the PR head H, or a SHA R that H
reaches only through clean merges of `main`:
- `git merge-base --is-ancestor R H`;
- every commit of `git rev-list --first-parent R..H` is a merge of `origin/main` (two parents, the second on
  `origin/main`);
- the tree of each such merge equals `git merge-tree --write-tree <first parent> <second parent>`, so the merge carries
  no other change;
- the overlap test below finds nothing.

A review that fails this test does not count; the PR waits for a delta review. The pre-merge comment shows R and H when
they differ. The test reads approving reviews only: a later "changes requested" by the same reviewer is not part of it
and still blocks the merge until that reviewer, or the fresh reviewer who took over its delta review (`process.md`
section 5), approves (`process.md` section 2, item 1).

- **Out of date:** the overlap test decides. It compares the files `origin/main` changed (`git diff --no-renames
  --name-only $(git merge-base R origin/main) $(git merge-base H origin/main)`; for the update still to be made,
  `origin/main`'s tip instead of the second merge base) with the files the PR changes (`git diff --no-renames
  --name-only $(git merge-base R origin/main) R`). `--no-renames` lists both names of a rename. No common file and no
  conflict: the merge is clean in the sense of `process.md` section 2, item 1; the coordinator merges `origin/main` into
  the PR branch in its own worktree and pushes (no delta review), waits for the Linux checks, then runs the gate again.
  Conflicts, or a common file although git merges cleanly: the coordinator sends the case, with the head SHA, to the
  PR's waiting build sub-coordinator. Its implementer (a fresh agent, its own worktree) merges and resolves; the
  sub-coordinator pushes, gets the delta reviews of every review required for that head and hands back `approved head`
  with the new head. If it cannot be reached, a fresh one takes the case (`process.md` section 5).
- **Red:** the coordinator posts the failure summary on the PR as a normal comment (no status) and sends it, with the
  head SHA, to the PR's waiting build sub-coordinator, not to a fresh one; the fix round, the delta reviews and a new
  `approved head` follow, then the gate again. A red Linux check is handled the same way. A fresh sub-coordinator only
  in the two cases of `process.md` section 5. A summary headed "red, stopped before a verdict on the head" is no
  verdict on the PR: the coordinator removes or reports the cause (a held lock, the simulator, the Xcode) and runs the
  gate again; it goes on the PR as a red result only when the cause is the PR's own change (such as `.xcode-version`).
- **Docs-only and Dependabot pull requests:** the same command, after review. A Dependabot branch is not updated by
  hand (`process.md` section 2, item 8).
- **One merge at a time:** merge one, update the next from `main` (the coordinator when clean, otherwise the PR's
  sub-coordinator), run the gate, merge. The merge is `gh pr merge <n> --squash --match-head-commit <sha>` with the SHA
  of the status. A later push, the update from `main` included, has no `app-tests`, so the merge is blocked until the
  next run. With strict, the squash commit's tree is the tree the gate tested.
- **Before the merge:** `verify <pr>` shows the head's `app-tests` statuses, their creator (`robert-dot-pklnx-bot`)
  and the summary comment the latest one points to; its output goes into the pre-merge comment.

**Mac time** (pklnx/dokumentum-legacy#394, pklnx/dokumentum-legacy#399, a lower bound until the first ten in-scope runs are measured): the platform steps take
about 7–8 minutes. Before pklnx/dokumentum-legacy#420, two cold Core measurements on the build machine added 461 s (35 s build, 426 s tests) and
576 s (30 s build, 546 s tests, including about 30 s of sampling), both with 1,119 tests passing: the SQL log reads
held the pool's one thread. With pklnx/dokumentum-legacy#420 (pklnx/dokumentum-legacy#423), the one-thread run took 117–133 s in all (85–104 s of tests, 1,121
tests passing). An in-scope gate now takes about 9–10 minutes, about 2 minutes more; out-of-scope runs keep their
cost. With 26 of the last 40 merged PRs touching `Packages/`, the average code run grows about 1.4 minutes (+18 %).
Including strict and red runs as in pklnx/dokumentum-legacy#394, the old 1.5 and 2.9 hours a day become about 1.8 and 3.4 hours under the
lock; agents' runs come on top. The first real `check` is the measurement of record: these measurements split build
and `--skip-build`, whereas the gate uses one invocation. Re-measure after ten in-scope runs. The 20-minute bound
stays as it is; changing it is its own gate PR. A hang costs
20 minutes under the lock plus escalation, then a red row.

**Known limits** (accepted by the maintainer on 2026-11-22, pklnx/dokumentum-legacy#394; to be taken up if the nightly run shows a problem):
- **The status is provenance by process.** `app-tests` counts because only the coordinator posts it, from a green gate
  run, and `verify` checks its creator before every merge (`process.md` section 2, items 10 and 11).
- **A PR can switch tests off and stay green.** "At least one passed test per target" still passes when a PR adds
  `skippedTests` to `TestPlans/Default.xctestplan`, disables or skips tests (`.disabled`, `XCTSkip`), or changes
  `Config/Unsigned.xcconfig` (taken from the PR's tree) to compile tests out. There is no baseline of per-target
  counts; the summary's counts and the review of such changes are the check. See also [testing.md](./testing.md),
  "The pre-merge run".

**Rollback.** In the ruleset `main`: add `Dokumentum | PR | Default - iOS` and `Dokumentum | PR | Default - macOS` back,
remove `app-tests`, and restore the Write role's bypass for pull requests (the old file filter skips docs-only pull
requests again, as `process.md` section 2 described before pklnx/dokumentum-legacy#394). Strict stays on: it was decided on its own and does
not depend on the gate. In App Store Connect: rename `Nightly` back to `PR` (the check names carry the
workflow's name), with the start condition Pull Request Changes to `main`, auto-cancel and the old file filter
(`docs/**`, `*.md`, `.github/**`), and disable or delete the workflow `Release`: after the revert,
`ci_post_clone.sh` no longer treats `Release` as a test workflow, so its macOS test action would fail with the ad hoc
signed test host. The coordinator reverts the PRs of pklnx/dokumentum-legacy#404 and pklnx/dokumentum-legacy#394, newest first; `ci_post_clone.sh` still treats `PR`
as a test workflow.

### Xcode Cloud

Xcode Cloud runs the `Default` plan on Apple's machines, nightly on `main` and before each release (pklnx/dokumentum-legacy#394; until then
it was the PR check, decided 2026-11-20, pklnx/dokumentum-legacy#324).
History: it was the check until 2026-11-12, when the monthly quota (25 hours) ran out, then GitHub Actions macOS took
over while the repository was public, then Xcode Cloud again from 2026-11-20 to pklnx/dokumentum-legacy#394. TestFlight uploads stay manual
from the maintainer's Mac (#2, P2; [release.md](./release.md), M6), not an Xcode Cloud workflow. The repository holds the
shared scheme and `ci_scripts/`; the workflows themselves are set up in Xcode Cloud (App Store Connect).

- **Workflow `Nightly`**: start condition On a Schedule, branch `main`, daily at 03:00 CET, no file
  filter. Test action, scheme `Dokumentum`, test plan `Default`, once for one iPhone simulator and once for macOS.
  Xcode 27.2 (the one in `.xcode-version`), macOS Latest. The first run (on `main` after pklnx/dokumentum-legacy#432, 2026-11-24) was green. It shows
  whether `main` went wrong despite the pre-merge gate (a state of the build machine the gate depends on, a flake, a
  difference of Apple's machines).
- **Workflow `Release`**: start condition Branch Changes on `release/*`, the same two test actions, Xcode 27.2, macOS
  Latest (the probe build 375 was green). For a release the coordinator pushes the release commit to a new branch, `git push origin <sha>:refs/heads/release/<version>` (a new
  branch, never a force-push); the maintainer can also start it by hand.
- The old workflow `Main` is disabled. The maintainer gets an email from Xcode Cloud for a failed `Nightly` or
  `Release` run.
- **Not required** by the ruleset; the PR check is `app-tests` (see "The pre-merge gate").
- **Results**: `gh api repos/pklnx/dokumentum/commits/<sha>/check-runs` on the built commit lists `Dokumentum | Nightly
  | …` (or `| Release |`) with the failed tests in `output.text`, as on pklnx/dokumentum-legacy#349. The full logs, the test report and the
  `.xcresult` bundles are only in App Store Connect.
- **A red nightly run**: the GitHub Actions workflow `nightly-watch` (`.github/workflows/nightly-watch.yml`,
  `scripts/nightly-watch.py`, daily at 05:00 UTC plus `workflow_dispatch`, only on `main`) turns it into an issue
  labelled `nightly`: red (any conclusion other than success) and missing (no `Dokumentum | Nightly | …` check run
  completed in the last 20 hours — one missed night is already reported the next morning, because the nightly ends
  about 02:21 UTC and the watch runs at 05:00 UTC) open an issue — or comment on the open `nightly` issue instead —
  with the commit, the failed checks, the failed tests (the check run's `output.text` before its `## <n> Warnings`
  heading, trimmed) and the link to the run; a nightly still in progress makes the watch print "still in progress"
  and write nothing (the newest run per check name by `id` counts, read with `filter=all`: Xcode Cloud leaves its
  queued or "action running" placeholder behind and starts a new completed run beside it with the same
  `started_at`, so `id`, not `started_at`, tells them apart); green comments "green again on
  <sha>" and closes the issue. A hidden marker keeps a second run of the same day from commenting twice; the label
  is in `.github/labels.json`, and the script creates it when it is missing. The job runs on the GitHub-hosted
  `ubuntu` runner, like the Linux checks (pklnx/dokumentum-legacy#449).
  A red `Nightly watch` run itself (an API error) shows in the Actions tab; the coordinator looks at the
  `Nightly watch` runs at the start of a work block, the same way it reads the nightly itself. The
  coordinator then reads the issue at the start of the next work block and runs `pr-gate.sh check <main sha>`. If
  that is red too, code merges stop until a fix or a revert is merged. If it is green, the failure is specific to
  Xcode Cloud's machines (like pklnx/dokumentum-legacy#128 or pklnx/dokumentum-legacy#135): an issue, and merges go on.
- **Budget**: `Nightly` 30 × 21 minutes = 10.5 hours a month, `Release` 21 minutes per release commit (about 1.4 hours
  at four a month), together about 12 hours a month. The usage (App Store Connect, Xcode Cloud, Usage) is
  read at every session start and put on the board. Pushes to pull requests no longer cost Xcode Cloud time.
- The second run of the `DokumentumCore` tests on a cooperative pool of one thread runs in the pre-merge gate
  (step 9a), not in Xcode Cloud. See [testing.md](./testing.md), "Waiting in tests".
- `ci_scripts/ci_post_clone.sh` prints `xcodebuild -version`, `xcodebuild -showsdks` and `sw_vers`. It
  fails when the Xcode differs from `.xcode-version`, or when there is no SDK for the minimum OS in
  `Config/Project.xcconfig`.
- **Xcode Cloud's test actions sign ad hoc**: their command line has `CODE_SIGN_IDENTITY=-`, and macOS
  refuses to launch an ad hoc test host with `com.apple.developer.*` keys ("Runningboard has returned
  error 5", "Launchd job spawn failed"). So for the test workflows `Nightly` and `Release` (and `PR`, `Main` or
  `main`, kept for a rollback), `ci_post_clone.sh` copies `Config/Unsigned.xcconfig` to `Config/Local.xcconfig`, and prints that it
  did. Any other workflow, such as an archive workflow if one is ever added (#2, P2 b), keeps the real signing settings, and the script
  prints that it left them alone. Under Xcode Cloud without `CI_WORKFLOW` it fails.
- `ci_scripts/ci_post_xcodebuild.sh` runs the localisation check's build mode on
  `$CI_DERIVED_DATA_PATH` after `build`, `build-for-testing` and `archive`, unless `xcodebuild` failed.

Both can be tried locally by setting Xcode Cloud's variables by hand:

```sh
CI_PRIMARY_REPOSITORY_PATH="$PWD" ci_scripts/ci_post_clone.sh
CI_XCODEBUILD_ACTION=build-for-testing CI_XCODEBUILD_EXIT_CODE=0 CI_DERIVED_DATA_PATH=build \
  CI_PRIMARY_REPOSITORY_PATH="$PWD" ci_scripts/ci_post_xcodebuild.sh
```

### Secret scan

Credentials must never be committed: the repository is public; history and forks outlive any change.
Three layers check for them:

- **Pre-commit hook** (local, opt-in, see [setup.md](./setup.md), "Setup on the development Mac"): runs gitleaks on the staged
  changes and refuses the commit on a finding. Without gitleaks installed it
  prints a notice and lets the commit through; CI checks again.
- **CI job `secret-scan`** (required): scans the commits of every pull request
  and of every push to `main`. The gitleaks version and the SHA-256 of its
  release archive are pinned in `.github/workflows/secrets.yml`; to update,
  change both (`sha256sum` of the new `gitleaks_<version>_linux_x64.tar.gz`,
  compared with the release's `checksums.txt`), and `minVersion` in
  `.gitleaks.toml`. Findings are printed redacted.
- **GitHub secret scanning with push protection** for known provider formats.

`.gitleaks.toml` uses gitleaks' default rules only. For a false positive,
prefer changing the code over an allowlist. If an exception is needed, add one
narrow `[[allowlists]]` block (exact path AND exact fake value, with a comment
saying why it is safe). A PR that touches the scan's configuration, scripts,
workflow or hook needs the maintainer's explicit OK before the merge
(`CLAUDE.md`, ticket flow step 7).

Run the scan's self-test locally with the pinned binary (the test builds
throwaway repositories in a temporary directory; no network, no real data):

```sh
# Linux x64; on macOS use the darwin archive from the same release page.
curl -sSfL -o gitleaks.tar.gz \
  https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks.tar.gz" | sha256sum --check --strict
tar -xzf gitleaks.tar.gz gitleaks
GITLEAKS="$PWD/gitleaks" sh scripts/secret-scan-test.sh
```

**After a leak, revoke the credential first.** Once something was pushed to
the repository it must be treated as known, even if the history is rewritten.
