# Tests and waiting

How tests wait: for signals, never for time.
The other topics: [index.md](./index.md).

## Waiting in tests

**Tests never wait for time.** No `Task.sleep`, no `Task.yield()` loops, no fixed debounce and no
"wait N ms, then check": a test waits for a signal that says the thing happened, and a scaled timeout
is only the safety net that ends a test whose signal never comes. Why: under parallel tests on a busy
runner, every `Task.sleep` in the test host needs a thread of the cooperative pool to wake up. While
text recognition and PDF rendering fill the pool, every sleep stalls, on the predecessor's iOS CI
runner for a minute and more. A wait that then compares the clock with its deadline finds it passed,
while the work it waits for has not had its turn yet. A fixed sleep "long enough" for a debounce or a
request is the same bet.

`scripts/check-test-waits.py`, part of `lint`, enforces this in `DokumentumTests`, `DokumentumUITests`,
`Packages/*/Tests`, `DokumentumTestSupport` and `DokumentumCoreTestSupport`. A use that is justified stays when it says why, on its
line or in the comment lines directly above it: `// allow-wait: <reason>`. Waits of XCTest with a
condition (`waitForExistence`) are fine: UI tests use them. The script does not flag `clock.sleep(for:)`
on a `Clock`: its pattern leaves out `.sleep(`, because `debounce.sleep(…)` must stay allowed. That rule
holds without the script.

One timed wait is allowed: a negative check, which has no signal because it shows that something does
not happen. `negativeCheck()` in `WaitingTests` is the helper for it, and `BlockedActorTests` does the
same with a longer net. Both use `safetyNet`, and a slow machine can make them miss a broken helper, but
they can never fail a correct one. A timed stimulus is the other use: `FullPoolTests` lets a thread of its own
sleep 1.5 s before it lets go of the pool (or of the one held thread), to stall it longer than the one-second probe of `FullPool`. It is not a
wait for a result, runs off the pool, and carries its `allow-wait:` reason.

The tools are in the library `DokumentumTestSupport` (`Packages/DokumentumKit`), which every test
target can import:

| Tool | For | Instead of |
|---|---|---|
| `Checkpoint` | A handshake with any hook or stub: the hook stops at `pass()` (`passBlocking()` in a synchronous hook on a thread of its own, see below), the test awaits `reached()`, acts, and calls `release()`. Release in a `defer`, so a failing test does not leave the hook waiting | A stub delay or a sleep in a hook; `Task.yield()` and hoping the work got that far |
| `ManualDebounce` | Code that sleeps through an injected function: the test sees each event start the quiet period (`waitForStarts`) and ends it with `fire()` | A short debounce and sleeping "twice the debounce" |
| `TestSignal` | Any event: the hook calls `fire()`, the test awaits `wait(for:)`; `TestSignal.counting(stream)` counts the elements of a stream | Polling a counter |
| `TestSupport.waitForCancellation` | A body that must keep running until its test stops it | Sleeping for a long time |
| `TestSupport.waitUntil` | State that has no signal. It counts rounds, not the clock, so a stall costs one round, not the budget | A hand-written poll with a deadline |

```swift
let reached = Checkpoint()
defer { reached.release() }
var environment = ProcessingEnvironment.live
environment.someHook = { await reached.pass() }   // each step adds its own hooks
let run = Task { await work(environment) }
await reached.reached()   // the work stands at the hook now
run.cancel()
reached.release()
```

**A test must not hang when a helper or the code under test is broken.** Wait with a tool above, and
await `task.value` only once a signal said that the task ends. `Checkpoint.pass()` holds a task forever
when nobody releases it; `WaitingTests` shows the pattern.

**Tests never block the main actor** with synchronous work that can take long: they call the
`@concurrent` API instead.

**Tests never block a thread of the cooperative pool (pklnx/dokumentum-legacy#164).** Every task of a test process runs on one
pool, as wide as the CPU count: 3 threads on the CI runners. A thread that blocks until the test acts (a
semaphore, a lock held by a paused hook, `DispatchQueue.main.sync`) is gone for every task: the test's own,
every safety net and Swift Testing's time limits included. Three such threads froze the whole
`DokumentumCoreTests` process in parallel mode, with no output and no failure. Work that blocks runs on a
thread of its own: `TestSupport.onOwnThread { … }`, or a `TestSupport.OwnThreadExecutor` as an actor's
executor (`BusyActor` in `WaitingTests`) or as the executor preference of the task in which the code under
test runs its nonisolated work (`SearchIndexer.Hooks.executor`, used by `BlockingHistory`). Not a dispatch
queue: on the 3-CPU runners, tasks blocked on the pool kept even a `DispatchQueue.global()` timer from
running. `SQLLog`'s `OSLogStore` reads are such blocking work — a window's read costs the enumerator's
setup over the log, seconds each at a full run's volume (pklnx/dokumentum-legacy#412). Under the one-thread pool of the step
below, `Recording.statements()` is `async` and runs the read on a thread of its own, the caller suspended
at a continuation (pklnx/dokumentum-legacy#420): before pklnx/dokumentum-legacy#420 each read held that one thread, and 48 reads made the run a serial
tail (426 s and 546 s of test phase, pklnx/dokumentum-legacy#399's measurement). On a pool as wide as the CPUs the read stays
where it always ran, on the caller's own pool thread — the accepted exception to this rule, measured in
pklnx/dokumentum-legacy#420: those reads were never the run's bottleneck (pklnx/dokumentum-legacy#228, pklnx/dokumentum-legacy#419), and taking them all off the pool at once
overloaded logd when the suite's windows piled up. The canary's one read per process is always in place:
it runs early, while the log is small (see `SQLLog.swift`, `logCheck`).
`Checkpoint.passBlocking()` records an issue on a pool thread instead of blocking, and
gives up with an issue after its timeout, so a missing `release()` fails the test instead of hanging it.

`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` narrows the pool to one thread, which turns such a block into a
certain hang: `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test --filter <test>` shows it on any Mac.
`FullPool` waits for a pool as wide as the CPU count (up to 30 s, 90 s on CI), so under the strict pool each
one costs its 30 s: `swift test` of `DokumentumKit` with the variable takes about 3.5 min longer (7 `FullPool`s
in `FullPoolTests`, measured 213 s against about 10 s). Add `--skip FullPoolTests` there.

**The strict-pool step (pklnx/dokumentum-legacy#174).** The rule above can be checked, not only written down: run the `DokumentumCore` package
tests a second time, after the Default plan, with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`. In that mode the cooperative
pool has one thread, so a test that blocks a pool thread hangs at once on any machine, instead of freezing at random on a small
runner. `SQLLog`'s window reads do not hold that thread (pklnx/dokumentum-legacy#420): each runs on a thread of its own while
the test's task suspends, so the run keeps testing while logd answers — before pklnx/dokumentum-legacy#420, all 14 samples of
a run found the one thread inside a read, and no test passed before 366 s and 471 s (pklnx/dokumentum-legacy#399's
measurement). On the GitHub Actions runner the step had its own time bound of 10 minutes (it took about 4 with the build). The
two tests of `FoundationModelsRealModelTests` that call the model are skipped there (its model-free mapping test still
runs): they fail fast in this debug mode by design (the framework's `.noRoom`). The real-Vision tests
(`VisionRecognitionTests`, `DetectionLetterTests/aScannedLetter…`) are skipped there too (pklnx/dokumentum-legacy#220): on the runner, Vision's
model compilation held the one thread for 272–372 s before the test skipped itself (`e5rtError`), which brought the step
to its 10-minute bound. They run in the Default plan. Until 2026-11-20 this ran as a step of the GitHub Actions job
`app-macos`; Xcode Cloud (pklnx/dokumentum-legacy#324) does not run it. Since pklnx/dokumentum-legacy#399 it is a step of the pre-merge gate for heads that change
`Packages/` or `.xcode-version`, with a bound of 20 minutes ([checks.md](./checks.md), "The pre-merge gate").
The gate also sets `DOKUMENTUM_PLIST_JANITOR=0` and `DOKUMENTUM_TEST_TIMEOUT_SCALE=1`, and uses a fresh scratch path
outside the worktree. Locally, run it after a change to test hooks or waits, as before.
To run it: `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test
--package-path Packages/DokumentumCore --skip
'FoundationModelsRealModelTests/(theModelClassifiesASyntheticBill|aTextOfTheCapIsCutToTheBudget)' --skip
'VisionRecognitionTests' --skip 'DetectionLetterTests/aScannedLetter'`.
Counter-proof: a throwaway test that detaches a task and
then blocks its own pool thread on a semaphore the task signals passes in the Default plan and hangs the step (see
the pull request that added it).

A log read that logd refuses (the empty `Foundation._GenericObjCError.nilError`, #43) is retried: every `SQLLog` read does
it, the strict window read, the in-place read and the canary. The refusals come in bursts with dozens of reads in flight
(the gate ran 44 and failed 10 windows with three immediate attempts each), so the repeat waits first: 5 attempts in all,
after pauses of 0.5, 1, 2 and 4 s, each stretched by up to half, at most 11.25 s of waiting for one read. The wait is a
sleep on the thread that reads: the read's own thread for a strict window read (the one pool thread stays free), the
caller's own thread for the in-place read and the canary, which block it for the read anyway. Each refusal is reported on
standard error (`SQLLog: logd refused a log read … attempt N of 5, M reads in flight`); to see a gate run's refusals,
`grep 'SQLLog: logd refused'` in the step's full log. After 5 refusals the recording fails as `logRefused`, it never
skips. A read that returns without its marker (`markerNotFound`) and any other error are not retried, and a retry can
still end in `markerNotFound` when a late attempt loses the window's head.
A recording that ends in `markerNotFound` writes one line on standard error too (pklnx/dokumentum#46), never on success
or on another error: `SQLLog: marker not found, window_age_ms=<ms> reads_in_flight=<n> attempt=<n> test=<Suite.function(labels)>`.
Find them with `grep 'SQLLog: marker not found'` in the step's full log. `window_age_ms` runs from the window's start (its
marker) to the start of the last read attempt, the one whose entries lacked the marker; `reads_in_flight` is the reads
under way at that start, that attempt included; `attempt` says which attempt that was, so a value above 1 means a refused
read was retried and the last attempt lost the head; `test` is the failing test (`unknown` without one; the cases of a
parameterised test share a name). The figures are the data for deciding when a window's read must start.

The `.offThePool` suites (`DedupeTwoDeviceTests`) run on three threads of their own, so the one-thread pool does not
serialize them; they passed both measurements for pklnx/dokumentum-legacy#399. The SQL evidence tests (`.enabled(if: SQLLog.isReadable)`)
run only under `swift test`, not in the Default plan: this step is their only automated pre-merge run.
A new one-thread exception needs either a gate PR changing `CORE_SKIPS` and this command together, merged first
(the gate runs from `main`, so a PR's own skips do not affect its run), or an `.enabled(if:)` trait in the test
on `LIBDISPATCH_COOPERATIVE_POOL_STRICT` being unset. The gate's self-test compares the skips with this one command.

**The safety net waits with the waiter's actor.** A `TestSignal` wait (and `Checkpoint.reached`,
`ManualDebounce.waitForStarts`) passes its caller's isolation (`#isolation`) to
`TestSupport.safetyNet`, and every round takes a turn on that actor after its sleep. The work a
main-actor test waits for usually needs the main actor too, so while the main actor is busy the net
stands still with it instead of running out. A wait from a nonisolated test counts pool rounds only.
`BlockedActorTests` checks the net and each of the three waits.

**A wait that must not need the pool (pklnx/dokumentum-legacy#288).** A task resumed from a continuation, from `task.value` or from `Task.yield()` goes to a thread of the cooperative pool first and only then back to its actor, the main actor included; a full pool holds it there while a safety net runs out. For a timer task of the main actor whose end the test waits for, inject `{ @MainActor _ in try await debounce.sleepOnCallersActor() }` and wait with `TestSupport.waitForEnd(of:)`: both resume through the task executor `TestSupport.offPool`, a thread of its own (`LibraryTrashUndoTests`).
`FullPoolTests` shows it with every pool thread blocked (`TestSupport.FullPool`, the one allowed exception to the pklnx/dokumentum-legacy#164 rule above, with `TestSupport.waitOffPool` as its only wait).

**Hosted windows and their sheets on the Mac (pklnx/dokumentum-legacy#410).** Tests that host views in `NSWindow`s:
`ArchiveSheetClosingTests` and `WindowSheetTrackingTests` at the screen's right edge,
`SerialNumberRowTests` at the right edge too, `DocumentListViewTests` at the left edge (it needs its
window visible), and `MatchingPatternFieldTests` in a window that is never ordered front. `.serialized`
orders a suite's *own* tests only — the other suites' tests still run at the same time in the one test
host (`parallelizable: true`), so serialization keeps no display cycle to one suite's windows, and the
crash of pklnx/dokumentum-legacy#410 was not prevented by it (3 of 10 local runs with it). It is kept where a suite's own
tests would otherwise host their windows in front of each other: `ArchiveSheetClosingTests` (up to two
windows per test at the same right-edge spot) and `DocumentListViewTests` (its occlusion check needs
its window visible). A test that dismisses ends on the sheet-*end* signal: a sheet's close animation
runs on the main thread, and `attachedSheet` reads `nil` around a sheet's begin and end (measured,
pklnx/dokumentum-legacy#368), so the ending waits for `WindowSheetState`'s count, as `WindowSheetTracking` observes it —
hosted with the view the way the app hosts it on `LibraryRootView`
(`ArchiveSheetClosingTests.host` returns the window and its count together) — and only then does the
teardown close its windows. A window closed with a sheet still up orders the sheet out without ending
it: the count stays, with no window left to show it (measured, pklnx/dokumentum-legacy#410; a failing path may leave that,
harmless in the test host).

A shown alert is answered through its own button in these tests, never through its binding (pklnx/dokumentum-legacy#410):
SwiftUI's `AppKitDialogBridge` ends the alert's window-modal session inside the display cycle that
processed the flip, `NSSheetMoveHelper closeSheet` runs the close as a blocking animation on the main
thread, and the animation's nested run loop re-entered AppKit's update cycle through a stale driver
entry — `EXC_BAD_ACCESS` at 0, `UC::DriverCore::continueProcessing` twice on the stack; twice it
crashed the test host on the build machine (2026-11-23), and a local run under the Core suite's load
reproduced it in 3 of 10 runs. No test-side switch that turns sheet animations off was found: the one
lever tried, windows never ordered front, neither stops the alert's close animation nor keeps sheets
presenting (measured, pklnx/dokumentum-legacy#410). The app's own code never withdraws a shown alert through its binding
either: every macOS alert flag is cleared by the alert's own button action, and the models are one per
window, so no other window's code flips another's flag (pklnx/dokumentum-legacy#410). A test presses the alert's button the
way a click would (`performClick(nil)` on the `NSButton`), which ends the session from the button's
action, outside the display cycle — the alert's end brings the count back and frees the export queued
behind it, both pinned in `WindowSheetTrackingTests` and `ArchiveSheetClosingTests`.

**A test reads a hosted view's accessibility tree from the hosting view down, never from the host's application element (pklnx/dokumentum#72).** `AXUIElementCreateApplication(getpid())` and its children, walked recursively from inside the test host, never ends: the host's windows answer as the application element itself, so every level asks AppKit for the application's windows again (`accessibilityWindowsAttribute`, the window server lookup). `SerialNumberRowTests` recursed 23586 levels on the main thread until the stack guard region was hit, and the crash took the whole `DokumentumTests` run with it (measured: every run of the old walk, 9 of 9). A hosted SwiftUI view builds its tree only once an accessibility client has asked the process, so the test makes one read of the application element's role (`activateAccessibility`) and walks no further from there. It then reads from `window.contentView` down, depth-bound and iterative (`nodes(below:)`), through the elements' own `NSAccessibility` getters called by selector name (the private SwiftUI elements answer them but do not conform to `NSAccessibilityProtocol` for Swift). A new hosted-tree test follows this pattern; one that needs more than the window's own tree goes into a UI test.

**The take-over record's serialization check** (pklnx/dokumentum-legacy#54 item 11, C15). A non-async hook runs in `addEntries` between its
read and its write, on the add task's own executor thread (the actor's default executor follows the task's
preference). The hook starts `markFirstExport` in a task with a thread of its own, whose entry hook signals when it
enters the actor, and then makes a negative check: it returns when that call has entered and finished, or after two
seconds. The real actor cannot let the call enter before the bound; a reentrant mutation can, and its stale write
then loses the export mark. Nothing between the hook and its return waits for a turn of the cooperative pool, so the
one-thread run neither blocks the pool nor runs out of time. Both tasks are awaited behind safety nets before the test
asserts both changes. The counter-proofs are an `await` on a gate in exactly the read/write gap, and a second,
independent owner for the export mark.

**The timeout scale.** Every wait multiplies its timeout by `DOKUMENTUM_TEST_TIMEOUT_SCALE` (1 when it
is missing or not a positive number), for a run that is slowed down on purpose. `swift test` passes the
variable on as it is. For `xcodebuild`, set `TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE=3`: it strips
the prefix and passes the variable on to the test host. The UI tests read it too (`UITestApp.timeoutScale`, the same
rule; the UI test target does not link `DokumentumTestSupport`): a wait that goes through `UITestApp.timeout(_:)`
is scaled, today the cleanup's turn check in `ScanSmokeTests` (pklnx/dokumentum-legacy#136).

**The seam.** `ProcessingEnvironment` (`DokumentumCore`) holds what the pipeline reads from outside. A
test runs its body in `ProcessingEnvironment.$current.withValue(…) { … }`, so tests running in parallel
each see their own. It is a task-local: `Task {}` inherits it, `Task.detached` does not, so code that
detaches captures it first. Each step adds the fields it needs. `TestEnvironment.isIsolated` says
whether this run stays away from real data; it holds in the app host, in the test bundles `xcodebuild`
runs, and under `swift test`.

## The real ML tests

The tests that run the real ML stack — `VisionRecognitionTests`, the two scanned-letter tests of
`DetectionLetterTests`, and the two model tests of `FoundationModelsRealModelTests` — are deterministic under the
gate's load through two helpers of `RealML.swift` (pklnx/dokumentum-legacy#428), pinned by `RealMLTests` with stubs. What pklnx/dokumentum-legacy#428 measured: the
ML stack holds deadlines of its own, and the gate's parallel Default plan (its own load average 50–80, nothing else
running) can starve them in a run that changes no ML code — the model's context-size answer arrived 2.19 s after the
request while the failure was logged at 2.03 s, consistent with a framework-internal wait of about 2 s that ended
first (inferred from that timing; the wait itself shows in no log), so `TextBudget` computed a budget of 0 and threw
`noRoom` in both model tests at once (iOS run of 2026-11-23 20:13Z), and Vision's ML operation `main__Op2_Cast`
exceeded the runtime's async-operation deadline, thrown as
`e5rtError("e5rt_stream_completion_handler call failed", 10)` and as Vision's
`TextRecognition.CRImageReaderError 1` (macOS runs of 20:22Z and 20:31Z, each time with the model tests running
concurrently). The product recovers by its own schedule (the queue counts the attempt and backs off); these helpers
make the *tests* deterministic without weakening a check:

- **One real ML test at a time across suites** (`.realML`, `MLTestLane`): the lane is process-wide, so the model
  daemon never serves two of this process's requests at once and Vision never runs against the model's own work
  in this process — the app tests' own real-Vision case (`SyncLabGeneratorTests`, in the `DokumentumTests` host)
  stays outside the lane and the retry, a known residual: no failure of it has been seen. `.serialized` cannot
  do this — it orders a suite's own cases only. A queued case suspends on a signal and holds
  no pool thread (pklnx/dokumentum-legacy#164); the lane's `queueNet` (240 s, scaled; pinned by `RealMLTests`) is the last resort
  below which a legitimate queue stays (a case's total of queue wait plus run measured up to 94 s under the full
  iOS plan of a gate-faithful cycle, pklnx/dokumentum-legacy#428); it fails a queued case whose predecessor never ended, and a
  cancelled queued case keeps its place until its turn — the wait does not see the task's cancellation — then
  runs nothing and hands the lane on.
- **A bounded retry for each observed transient error, and nothing else**: `RetryingVisionRecognizer` retries the
  runtime's operation timeout (the `e5rt` stream-completion failure and Vision's `CRImageReaderError` wrapper, in
  the preflight too, so a one-off miss neither skips the suite on a healthy host nor fails the stage) and
  `NoRoomRetryingClassifier` retries `TextBudget.Failure.noRoom`, at most three attempts each. A failure that
  persists fails the test as before — a retry absorbs only what the next attempt answers — and every other error
  is thrown at the first attempt (`RealMLTests`).

Where the stack itself cannot run, the skips are as before: the strict-pool step skips all of these (above), and
the preflight cancels the Vision suites with the reason on a host whose Vision fails every attempt.

## Temporary folders

`TestSupport.makeTemporaryDirectory()` (Core test support) creates `DokumentumTests-<UUID>` in the system temporary
folder and registers it with `TemporaryDirectories.shared`; an `atexit` hook removes the registered folders when the
test process ends. They are not removed per test, because `makeContainerOnDisk` and `keepAlive` keep stores open until
the end of the run. Only folders the process created, and only if still named `DokumentumTests-<UUID>` directly in the
temporary folder, are removed; a process that is killed or crashed leaves its folders. A test that makes a folder
without `makeTemporaryDirectory()` removes it itself (`defer`). `TemporaryDirectoriesTests` pins this.

**Open files.** A kept store on disk holds about three file descriptors until the process ends (the store, `-wal` and
`-shm`). The `DokumentumCoreTests` process keeps some 800 such stores, about 2,550 open files at its end (measured on
the iOS simulator, pklnx/dokumentum-legacy#384). The simulator starts a test process with a soft limit of 2,560, and past it every open fails:
a store opens as unreadable (`StoreRefused`, `loadIssueModelContainer`, no store identifier) or text recognition
aborts the process, and the crash fails every test after it. `ContainerKeeper` raises the soft limit to
`ContainerKeeper.openFileLimit` (10,240, or the hard limit if lower) when it is made;
`ContainerTests.aKeptContainerRaisesTheOpenFileLimit` pins it. A macOS run has a far higher limit, so only the iOS run
shows a store too many.

Test stores live only in temporary folders, never in the archive's folders or an app group folder (the live-path guard,
[data-model.md](./data-model.md), "The live-path guard"). A test opens a store through `ArchiveStore.open` or the
`DokumentumCoreTestSupport` helpers: `makeContainer`, `makeContainerOnDisk`, and for a store that `open` cannot make
(an older model written with Core Data, a migration plan cut short of the current one) `TestSupport.addTestStore(to:at:)`
and `TestSupport.openTestContainer(for:migrationPlan:at:)`. Each refuses a live path first. A direct `ModelContainer(`,
`addPersistentStore(` or the like in another file fails the lint.

## Defaults suites

A test that needs its own `UserDefaults` suite makes it through `TestDefaultsSuite` (`DokumentumTestSupport`):
`let suite = TestDefaultsSuite(topic: "TrashSightings")`, the suite's `UserDefaults` or a `defaultsSuite:` parameter
takes `suite.name`, and `defer { suite.remove() }`. `remove()` clears the domain like `removePersistentDomain` and, on macOS, also deletes
the suite's plist from `~/Library/Preferences`, which clearing the domain alone leaves behind (pklnx/dokumentum-legacy#387). `cfprefsd`
rewrites the plist of a removed suite with the empty state up to about fifteen seconds after the removal — it does
so even after the process that used the suite has ended — so `remove()` also registers the suite with
`RemovedSuitePlists`, whose exit hook deletes the file once more when the test process ends. The hook catches only
suites removed more than about ten seconds before the process ends: a short or filtered run (one test class, the
app's classes alone) still leaves about one file per written suite, as before; a long run (the full Core suite)
leaves only the few removed at its end. Each deletion takes the exact file of a suite the process made itself —
the prefix, a topic, a UUID, no path in the name — never a pattern. On iOS the simulator's container is thrown
away with the simulator, and on Linux `UserDefaults` keeps suites in memory only, so the plist is a macOS matter
(`#if os(macOS)`; `TestDefaultsSuiteTests` pins the removal, the registration and the exit hook).
A test of a suite's file does not wait for `cfprefsd` to write it, because the file may come late or not at all (pklnx/dokumentum-legacy#462): it
writes the file it needs to `plistURL` itself, and `removalTakesTheSuitesPlistFileToo` is the example.

The first `TestDefaultsSuite` of a test process also runs the janitor (`SuitePlistJanitor`, pklnx/dokumentum-legacy#397): it lists
`~/Library/Preferences` and deletes each `DokumentumTests-*.plist` regular file older than five minutes whose name
passes the same check as the exit hook, by its exact path; a younger file stays, because a parallel test process may
still be using it. What a run leaves is therefore gone on a later test run that makes a suite and starts five minutes
or more after the last one. The pass over the real folder is on by default: the first run after the janitor arrived
deletes the old `DokumentumTests-*.plist` files of the machine, each by its exact name.
`DOKUMENTUM_PLIST_JANITOR=0` in the test process's environment switches that pass off: `swift test` passes it on as it
is; for `xcodebuild` (the app's tests) set `TEST_RUNNER_DOKUMENTUM_PLIST_JANITOR=0`, which strips the prefix like the
timeout scale above. The janitor's own tests sweep a temporary folder, never the real one.

Machines that ran tests carry the files already (about 100,000 of the dash form on the build machine, measured
2026-11-22, and 179 of the dot form the older `SpotlightStateFileTests` naming left). The janitor takes the dash form
once its first run has happened; the one-off cleanup below is for the dot form, and for the dash form where the janitor
is switched off. The patterns match only the tests' own prefixes, and they count before they delete:

    find ~/Library/Preferences -maxdepth 1 -type f -name 'DokumentumTests-*.plist' | wc -l
    find ~/Library/Preferences -maxdepth 1 -type f -name 'DokumentumTests.Spotlight.*.plist' | wc -l

After checking the counts, the same two `find` with `-delete` instead of `| wc -l` delete the files.


## The pre-merge run

The full `Default` plan of a pull request runs once, in the pre-merge gate (`scripts/pr-gate.sh`; [checks.md](./checks.md),
"The pre-merge gate"), on the build machine. Each run starts clean where it can:

- a fresh worktree of the head, checked for no untracked or ignored files and no `Config/Local.xcconfig`;
- fresh derived data per platform, so nothing comes from an earlier build;
- the `DokumentumCore` tests a second time on a one-thread pool, when `Packages/` or `.xcode-version` changed;
- a fresh iPhone 18 Pro device on iOS 27.0, created and booted for the run without a window, and deleted after it;
- the soft open-file limit raised to 10,240 (see "Temporary folders": the simulator's test process starts with 2,560),
  `TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE=1`, the unsigned path (`Config/Unsigned.xcconfig`);
- `UISmoke` compiled for testing, not run: UI test code is compiled before every merge, and the UI tests themselves run
  before a release ([release.md](./release.md), "Gates before a TestFlight build").

What it shares with the Mac's other runs: the user's `~/Library`, such as the old `DokumentumTests-*.plist` files of
`~/Library/Preferences` (see "Defaults suites"), the temporary folder and Xcode's caches outside the derived data. A
test that passes only because of such state, or fails only because of it, shows on the nightly Xcode Cloud run, which
starts on a clean machine ([checks.md](./checks.md), "Xcode Cloud").

**Known limits** (accepted on pklnx/dokumentum-legacy#394, listed in [checks.md](./checks.md), "The pre-merge gate"): the green verdict
needs result `Passed`, 0 failed and at least one passed test in each `Default` target. It does not compare the counts
with a baseline, so a pull request that adds `skippedTests` to `TestPlans/Default.xctestplan`, marks tests `.disabled`,
skips them with `XCTSkip` or changes `Config/Unsigned.xcconfig` to compile tests out stays green; the summary's counts
per target and the review are the check.
