# Setup, project and build

Where work runs, the development Mac, the Xcode project and the packages, building and testing, and the Swift toolchain in a cloud session.
The other topics: [index.md](./index.md).

## Where work runs

| Where | Used for |
|---|---|
| The build machine, local Claude Code sessions (`gh` available) | Implementation: Xcode, simulators, `xcodebuild`, `swift test` for the packages. The primary evidence for app code, except for signing and entitlements: agents have no signing identity and build unsigned, see "Build and test". |
| The maintainer's Mac, signed by the maintainer with their Apple Account | Signed builds and runs on the iPhone and the Mac: the only place that exercises the macOS entitlements and the sandbox. Release archives and the TestFlight uploads (manual, [release.md](./release.md), M6; #2, P2). The first signed Mac build passed on 2026-11-11 (pklnx/dokumentum-legacy#1 step 9, pklnx/dokumentum-legacy#4 M1); the iPhone follows with pklnx/dokumentum-legacy#4's M2/M3 ([plan.md](./plan.md), section 4). |
| Cloud session (Linux, no Xcode) | Planning, plan reviews, and everything that runs on Linux: the scripts in [checks.md](./checks.md), workflows, docs, and (once the packages exist) `swift test` and `swift format lint` for `DokumentumKit`. |
| The build machine, the pre-merge gate | The PR check for build and app tests since pklnx/dokumentum-legacy#394: the coordinator's `scripts/pr-gate.sh` posts the required status `app-tests` ([checks.md](./checks.md), "The pre-merge gate"). |
| Xcode Cloud | The `Default` plan nightly on `main` (workflow `Nightly`) and on `release/<version>` before a release (workflow `Release`) ([checks.md](./checks.md), "Xcode Cloud"); the PR check from 2026-11-20 (pklnx/dokumentum-legacy#324) to pklnx/dokumentum-legacy#394. TestFlight uploads are manual from the maintainer's Mac (#2, P2). |
| GitHub Actions, hosted runner `ubuntu-latest` (Ubuntu 26.04 x64 at pklnx/dokumentum-legacy#449; the label follows GitHub's images) | The Linux checks in [checks.md](./checks.md). No minutes billed on the public repository. |

## Setup on the development Mac

1. macOS 27, Xcode 27.x installed and selected
   (`xcode-select -p`). Agents have no signing identity and never create a
   certificate, a profile or a device registration; signed builds are the
   maintainer's (the Account Holder of the individually enrolled team).
   Selecting Xcode with `xcode-select -s` needs `sudo`; without it, set
   `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (in
   `~/.zprofile` for login shells).
2. `gh auth status` is OK.
3. Once per clone, enable the secret-scan hook:

   ```sh
   brew install gitleaks
   git config core.hooksPath .githooks
   ```
4. The iOS 27.0 simulator runtime (it has the iPhone 18 Pro), installed through Xcode, Settings,
   Components.
5. For macOS UI tests: the screen unlocked, the test runner allowed under System Settings, Privacy &
   Security, Screen & System Audio Recording, and the app window on a display that draws. Windows open on
   the display with the pointer; on a second display that is asleep or off, every window screenshot and
   `performAccessibilityAudit` fail with "Failed to create screenshot. Image creation failed".
6. If the SQL-log tests fail with `markerNotFound` although the unified log is enabled, look for a stray
   file in `/var/db/diagnostics/timesync/`; removing it fixed the log on 2026-11-07.
7. Several agents on one Mac serialize their `xcodebuild` runs through a shared lock directory (`mkdir`
   to take it, `rmdir` after the run).

## The project

`Dokumentum.xcodeproj` has one multiplatform app target (`Dokumentum`: iOS and native
macOS, iPhone only), the share extension `DokumentumShare` (iOS only, embedded through platform
filters; it links `DokumentumKit` and nothing else, see [capture.md](./capture.md), "Share extension and queue"),
`DokumentumTests` (Swift Testing, hosted by the app) and `DokumentumUITests`. Two local packages
live in `Packages/`.

- **Folders are synchronized** (`objectVersion = 77`, `PBXFileSystemSynchronizedRootGroup`):
  adding a file to `Dokumentum/`, `DokumentumShare/`, `DokumentumTests/` or `DokumentumUITests/`
  does not change `project.pbxproj`. An `Info.plist` must stay out of them ("Multiple commands
  produce"), so those files live in `Config/`.
- **Settings live in `Config/Project.xcconfig`**, the project's base configuration. A setting in the
  `.pbxproj` overrides it unseen, so `scripts/check-project.py` fails `lint` when the project or a
  target sets a key from that file. What differs per target goes through a variable named after the
  target (`DOKUMENTUM_ENTITLEMENTS_$(TARGET_NAME)` and the like), and the script asserts what each
  target resolves to; a new target needs a row in its `TARGETS`. Personal overrides go into
  `Config/Local.xcconfig` (not in git), the only include `Project.xcconfig` may have.
- **Capabilities change by editing the entitlements files in `Config/`**, which the script pins key by
  key, so an unreviewed capability fails `lint`. Do not use Xcode's Signing & Capabilities editor; strip
  whatever it writes into the `.pbxproj`. The settings of Xcode's "App Sandbox & Hardened Runtime"
  category inject entitlements past these files, so the script rejects them all, except hardened runtime
  in exactly one form (below).
- **Hardened runtime is on for the app target only** (step 8, maintainer decision P1 on #2), with no
  exception entitlements: `ENABLE_HARDENED_RUNTIME = $(DOKUMENTUM_HARDENED_RUNTIME_$(TARGET_NAME))`, `YES`
  for `Dokumentum` and `NO` for `DokumentumShare` (iOS only, where it does nothing), `DokumentumTests` and
  `DokumentumUITests`. A hardened UI test runner refuses to load the ad hoc test bundle ("mapping process
  and mapped file (non-platform) have different Team IDs"), so a project-wide `YES` breaks macOS UISmoke on
  the unsigned path. An ad hoc Debug build drops the flag from the app by itself (Xcode notes "Disabling
  hardened runtime with ad-hoc codesigning"), so unsigned test runs behave as before and
  `Config/Unsigned.xcconfig` does not touch it. An unsigned Release build keeps it (`codesign -dv` shows
  `flags=0x10002(adhoc,runtime)`), and so does the signed Mac app (`runtime`). `check-project.py`
  accepts only that line, each `DOKUMENTUM_HARDENED_RUNTIME_*` as an unconditioned `YES` or `NO`, and pins
  what each target resolves to.
- **Info.plist keys only the app has** never come from a plain build setting: an `INFOPLIST_KEY_*` setting writes
  its key into every target's generated Info.plist, also where it resolves empty (measured on pklnx/dokumentum-legacy#182: the
  extension then got an empty `LSApplicationCategoryType`, `ITSAppUsesNonExemptEncryption = false` and an
  empty orientation list). They are in the app's files: `Config/Info-iOS.plist` holds the iPhone orientations
  and, as `Config/Info-macOS.plist` does for the Mac app, the App Store keys `ITSAppUsesNonExemptEncryption =
  NO` (P6 on #2: no encryption of its own) and `LSApplicationCategoryType = public.app-category.productivity`
  (P7; a Mac upload needs it), and both list `NSUserActivityTypes = [com.apple.corespotlightitem]` for a tapped Spotlight
  result (pklnx/dokumentum-legacy#13, part 2, see [spotlight.md](./spotlight.md), "Spotlight"). The scene manifest and the launch screen stay generated, through a variable only
  the app sets (a `_Generation` setting that resolves empty adds no key). `CFBundleDisplayName` is the one
  project-wide key that every target carries on purpose: the share sheet shows the extension under that name.
  `check-project.py` allows no other `INFOPLIST_KEY_*` setting in `Project.xcconfig`, and none in the `.pbxproj`. The share extension and the test
  bundles carry none of these keys; `check-project.py` pins the files and the per-target values.
- **Privacy manifests** (`Dokumentum/PrivacyInfo.xcprivacy`, `DokumentumShare/PrivacyInfo.xcprivacy`, P5 on
  #2): no tracking, no tracking domains, no collected data. The app declares UserDefaults (`CA92.1`: its own
  per-device settings) and file timestamps (`C617.1`: the share queue in the app group container); the
  extension declares file timestamps (`C617.1`) only. `scripts/check-privacy-manifest.py` searches the Swift
  sources each target ships (its folder and the library sources of the packages it links) for Apple's
  required-reason APIs and fails on a category used but not declared, or declared but not used. Apple
  requires the declarations on iOS; the same manifest ships in the Mac app's `Contents/Resources`, where
  it is informational. A new use of such an API needs its category and an approved reason in the manifest
  of every target that ships the code. Every `Packages/*/Sources/*` folder must be scanned for a manifest or
  listed as test support, and `check-project.py` pins the package products the app and the extension link, so a
  new package target or product fails `lint` until the privacy check covers it.
- **The Mac app reads and writes files the user picks** through
  `com.apple.security.files.user-selected.read-write` (an App Sandbox key, not an App ID capability; read-only until
  pklnx/dokumentum-legacy#17, part 2, when the maintainer approved read-write on 2026-11-16): the open panel and ⌘O need it to read, and the
  backup export (File › Export Archive…) needs it to write a new folder into the folder the user picks. A drop needs
  no key when the app receives it as a file (`FileRepresentation`, a copy); a dropped file URL taken as a plain `URL`
  could not be read in the sandbox, with or without the key (probe on pklnx/dokumentum-legacy#58). The unsigned path below drops all keys, so
  only a sandboxed build shows what this key does.
- **Each package is a folder reference in the project**, not an
  `XCLocalSwiftPackageReference`. With the latter `xcodebuild` builds the package but silently drops
  its tests from a test plan and still reports success. `check-project.py` guards this.
- **Signing is automatic with the committed team.** Signed builds run on the maintainer's machine. Agents'
  local builds, the pre-merge gate and the CI test jobs (Xcode Cloud) build macOS without team and entitlements, see "The unsigned
  path".

## Build and test

From the repository root (`-derivedDataPath build` keeps a build in the ignored `build/` folder). These
are the agents' commands. A machine with a signing identity leaves out the `XCODE_XCCONFIG_FILE` prefix.

```sh
# Test plan Default: DokumentumTests, DokumentumKitTests, DokumentumTestSupportTests, DokumentumCoreTests
XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -destination 'platform=macOS' test
XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' test

# Test plan UISmoke: DokumentumUITests
XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -testPlan UISmoke -destination 'platform=macOS' test
XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum -testPlan UISmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' test

# A build for a device, compiled and embedded but not signed
xcodebuild -scheme Dokumentum -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

# The packages alone, without a simulator
swift test --package-path Packages/DokumentumKit
swift test --package-path Packages/DokumentumCore

# Formatting: the same command as `kit-linux`
swift format lint --strict --recursive --configuration .swift-format Dokumentum*/ Packages/
```

**The unsigned path.** With the team and the entitlements in the project, a macOS build without a
signing identity exits 65 (`No profiles for 'space.pklnx.Dokumentum'`); simulator builds and
`swift test` do not need one. That error ends with the advice to pass `-allowProvisioningUpdates`: it
does not apply, and the flag stays barred for agents. The fix for a forgotten prefix is the prefix.
`Config/Unsigned.xcconfig` makes the macOS build ad hoc, without a team and without entitlements. It
sets only macOS-conditioned keys, so the simulator keeps the real team and keys, which a build shows in
its `*-Simulated.xcent` files. The project does not reference the file: it reaches a build only through
this variable, or, for Xcode Cloud's test workflows, through its copy (see [checks.md](./checks.md), "Xcode Cloud"; the release workflow's jobs use the variable).

**What this leaves untested.** macOS tests in local unsigned builds and in CI (Xcode Cloud) run without the entitlements and
outside the sandbox, with no iCloud or push keys. Only the maintainer's signed build exercises them. A
macOS test passing here says nothing about behaviour that depends on them.

- Use the variable as a prefix on a command run from the repository root, and do not export it in a
  profile. Its path is resolved against the current directory. Exported, it would break every build from
  another directory and on every commit without the file.
- A wrong path fails a build loudly (exit 65, `Unable to open file ... referenced by
  XCODE_XCCONFIG_FILE`), but `-showBuildSettings` exits 0 and silently shows the override absent. Do not
  take its output as proof that the override applies.
- A device build (`generic/platform=iOS`) has no ad hoc form: it needs `CODE_SIGNING_ALLOWED=NO`, as
  above. No agent ever creates a certificate, a profile or a device registration, or passes
  `-allowProvisioningUpdates`.

The iPhone 18 Pro exists only on the iOS 27.0 simulator runtime, so the destination names the OS.
UI tests on macOS need Automation Mode: without it the run ends with "Timed out while enabling
automation mode". `automationmodetool` shows its state ("This device DOES NOT REQUIRE user
authentication" is what a run without a person needs; the mode itself stays disabled between runs).
Allowing that needs the machine's administrator password once
(`sudo automationmodetool enable-automationmode-without-authentication`).

## Swift toolchain in a cloud session

A cloud session has no Swift. For `DokumentumKit` it installs
the pinned Swift for Linux release into its own scratchpad directory, not into
the system:

```sh
# Swift 6.4.1, ubuntu24.04; SHA-256 7d246c7114077ad01dba4ad897628446ada4c489d6c7dbcf39ae3f25cbe17e8b
dir=<scratchpad>/swift-toolchain && mkdir -p "$dir" && cd "$dir"
curl -sSfL -O https://download.swift.org/swift-6.4.1-release/ubuntu2404/swift-6.4.1-RELEASE/swift-6.4.1-RELEASE-ubuntu24.04.tar.gz
echo "7d246c7114077ad01dba4ad897628446ada4c489d6c7dbcf39ae3f25cbe17e8b  swift-6.4.1-RELEASE-ubuntu24.04.tar.gz" | sha256sum --check --strict
tar -xzf swift-6.4.1-RELEASE-ubuntu24.04.tar.gz
export PATH="$dir/swift-6.4.1-RELEASE-ubuntu24.04/usr/bin:$PATH"
swift --version
```

The archive is about 1.1 GB. `swift format lint` is the formatter bundled with
it. The `kit-linux` job installs the same release, the archive for the runner's
Ubuntu release (24.04 with the checksum above, 26.04 with SHA-256
`a0c60246b2582d2cf7a5fee98e276dc363a948b34246ec8ef055f002a04c32ab`), once
per run (`.github/actions/install-swift/action.yml`). Xcode bundles its own
swift-format for local use; its version cannot be compared with this one (it
prints `main`), so `kit-linux` has the last word on formatting.
