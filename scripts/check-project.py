#!/usr/bin/env python3
"""Guards the invariants of Dokumentum.xcodeproj that a reviewer cannot easily see in a .pbxproj
diff. Python only, so it also runs on Linux (the `lint` check):

- Config/Project.xcconfig is the project's base configuration, and no target has its own.
- No project or target build configuration sets a key that the xcconfig sets, or one of the keys
  that must only ever live there: a setting in the .pbxproj overrides the xcconfig without a trace,
  and Xcode's template and capability editor write exactly these. The team must not appear in the
  target attributes either.
- Each target resolves, per SDK, to its expected bundle identifier, platforms, entitlements file,
  Info.plist file, hardened runtime and app-only Info.plist keys, through the $(TARGET_NAME) indirection in
  the xcconfig. A new target needs a row in TARGETS: without its own variables it would silently get the
  app's identifier.
- The scene manifest and the launch screen (APP_INFO_KEYS) are generated for the iOS app only: they resolve empty
  for the extension and the test bundles, so their generated Info.plists do not carry them (#2, part 1).
- The other keys only the app has are in its Info.plist files, never build settings (APP_ONLY_INFO_SETTINGS): an
  INFOPLIST_KEY_ setting writes its key into every target's Info.plist, also where it resolves empty (measured on
  pklnx/dokumentum-legacy#182: an empty category, export compliance false and an empty orientation list in the extension). The iOS file
  holds the orientations and the App Store keys of step 8 (export compliance, P6 on #2; the category, P7), the Mac
  file (MAC_APP_INFO_CONTENT) exactly those two App Store keys and NSUserActivityTypes. CFBundleDisplayName is not
  app-only: every target carries it on purpose (the share sheet shows the extension under that name), so it stays a
  project-wide setting.
- Project.xcconfig sets only the INFOPLIST_KEY_ settings of XCCONFIG_INFOPLIST_SETTINGS (CFBundleDisplayName and the
  two _Generation keys), and the .pbxproj none: any other one would reach the extension's Info.plist too (review
  B-N2 on pklnx/dokumentum-legacy#189). A new key goes into an Info.plist file, or into that list with a reason.
- The camera's usage text (NSCameraUsageDescription, pklnx/dokumentum-legacy#5, part 2) is in the iOS app's Config/Info-iOS.plist,
  non-empty, and no build setting sets INFOPLIST_KEY_NSCameraUsageDescription: Xcode writes such a key into
  every target's generated Info.plist, also where it resolves empty (measured: the extension got an empty
  NSCameraUsageDescription). So the Mac app, the extension and the test bundles never name the camera.
- Every entitlements file holds exactly the reviewed keys and values, so an unreviewed capability
  fails `lint`. A signed build adds keys of its own beyond these files (for example
  application-identifier, the team identifier and get-task-allow).
- The share extension is embedded in the iOS app only (both platform filters, in either form Xcode
  and xcodebuild accept), into PlugIns. It links exactly the package product DokumentumKit, for the
  share queue's format (plan of pklnx/dokumentum-legacy#4, part 4, T8), and nothing else, and its Info.plist holds exactly the
  reviewed keys and activation rule.
- The app links exactly the package products APP_PACKAGE_PRODUCTS (DokumentumCore and DokumentumKit), in its
  package dependencies and in its build phases: scripts/check-privacy-manifest.py scans exactly the sources of those
  products for the app's privacy manifest, so a new product must be mapped there too (review B-N1 on pklnx/dokumentum-legacy#189).
- No target in Package.swift or Package@swift-*.swift supplies `path:`, and no manifest code references `.path`
  (pklnx/dokumentum-legacy#190): the privacy check discovers package targets under Sources/, so custom target paths could escape it.
  Local package dependencies may still use `path:`. All `.path` member references are rejected without type inference,
  including reads, key paths and inout arguments; comments and strings are ignored.
- The app's iOS Info.plist holds exactly the reviewed background modes and background task identifiers
  (IOS_APP_INFO_CONTENT, plan of pklnx/dokumentum-legacy#6, part 5), and no permitted identifier falls under another one's
  wildcard: the continued-processing tasks and the processing task stay apart (N4).
- No .swift file under DokumentumShare/ contains the words SwiftData or DokumentumCore anywhere, as whole
  words, in code, strings or comments: the extension must never touch the store. On purpose a plain word
  search and no parser. It has no misses, where anything short of a real Swift lexer misreads raw strings,
  regex literals or interpolation above an import. A false failure is loud, and rewording fixes it.
- The on-device model only (plan of #1, T13, review N6): no .swift file of the repository contains the word
  PrivateCloudCompute (the framework's server model, which would send the text off the device; plan.md, section 1:
  no external services), anywhere, also in comments; and only MODEL_IMPORT_FILES import FoundationModels, in any
  form of import (an attribute, an access level, a kind). The same plain search as for the extension.
- The system's Spotlight index (pklnx/dokumentum-legacy#13, part 2, plan section 5): only SPOTLIGHT_IMPORT_FILES import CoreSpotlight, in
  any form of import: the system adapter, which no test or isolated launch creates, and its mapping test, which builds
  objects only. Every other file reaches Spotlight through the engine's protocol.
- Stores are opened only where the live-path guard runs (pklnx/dokumentum-legacy#54, item 8): no code line of any .swift file calls
  ModelContainer(, ModelContainer.init(, ModelConfiguration(, .modelContainer(for:, addPersistentStore(,
  NSPersistentContainer(, NSPersistentCloudKitContainer(, NSPersistentStoreDescription(, NSPersistentStore(,
  loadPersistentStores, `let c: ModelContainer = try .init(`, NSPersistentStoreCoordinator.metadataForPersistentStore(
  or .setMetadata( (also split over two lines: the search runs on the whole code), migratePersistentStore,
  replacePersistentStore or destroyPersistentStore, except in STORE_OPEN_FILES: the store and its compatibility
  check, which refuse a live path first in a test run, the Sync lab's schema initializer, the refused-store
  fixture, and the test helpers (TestStores.swift) that every other test opens a store through. Comments and
  string literals are not searched (code_lines); `.modelContainer(container)` and `SearchIndex.setMetadata(` are
  not matched. Known limit: a `.init(for:)` whose type comes from anywhere but a `: ModelContainer =` annotation
  on the same statement (a return type, an argument label) is not found; a word search on `.init(` would flag
  every initializer.
- No donation and no shortcut parameters (pklnx/dokumentum-legacy#13, part 3, plan section 6, D5): no code line of any .swift file calls
  updateAppShortcutParameters, uses IntentDonationManager, names donate as a word (donate(), donate (), .donate(...),
  callAsFunction(donate: ...)) or calls callAsFunction(donate (SHORTCUT_REGISTRATION). The App Shortcuts' phrases take
  no parameter, so the app never needs the first; tests call perform() directly, which donates nothing. Comments
  (// and nested /* */) and string literals are not searched, so the rule can be explained where it holds; a small
  scanner (code_lines) tells them apart, so a // or /* inside a string hides no call. Known
  limit (review N1 of pklnx/dokumentum-legacy#235): running an intent as `try await intent()` donates through callAsFunction's default
  argument, and no word search finds that form; the review catches it.
- A tapped Spotlight result (pklnx/dokumentum-legacy#13, part 2, B2): both app Info.plists list exactly SPOTLIGHT_ACTIVITY_TYPES in
  NSUserActivityTypes (the value of CSSearchableItemActionType), unconditionally; the extension's has no such key.
- Every .swift file under the Debug-only folders (DEBUG_ONLY_FOLDERS: the Sync lab of pklnx/dokumentum-legacy#31, part 2) is one
  `#if DEBUG` block: its first line that is neither blank nor a `//` comment is `#if DEBUG`, its last non-blank
  line is `#endif`, and no other line starts with `#` at column 0 (a top-level `#else` or `#endif` would let code
  out into Release builds). Release builds then do not contain the lab; the Release `strings` check of pklnx/dokumentum-legacy#31 shows it.
- Signing: the team is the plan's, CODE_SIGN_IDENTITY = - does not stand next to it, SIGNING_OVERRIDES
  are not set in the project or a target, and Config/Unsigned.xcconfig holds exactly its three
  macOS-conditioned keys. Project.xcconfig includes only Local.xcconfig, which is never committed, and
  uses only the conditions in XCCONFIG_CONDITIONS: this script resolves them on the bare SDK names, and
  Xcode also honours patterns that match only versioned names, such as [sdk=macosx*.*].
- No setting of Xcode's "App Sandbox & Hardened Runtime" category is set (CAPABILITY_SETTINGS): these
  inject entitlements past the files. The one exception is hardened runtime, decided in step 8 (P1 on #2: the
  shipped app only, no exception entitlements): Project.xcconfig sets ENABLE_HARDENED_RUNTIME only as the one
  unconditioned line `ENABLE_HARDENED_RUNTIME = $(DOKUMENTUM_HARDENED_RUNTIME_$(TARGET_NAME))`, every
  DOKUMENTUM_HARDENED_RUNTIME_* variable is an unconditioned YES or NO, and TARGETS pins YES for the app and NO
  for the extension and the test targets (a hardened UI test runner cannot load the ad hoc test bundle). The
  RUNTIME_EXCEPTION_* settings stay barred. The App Sandbox comes from the macOS entitlements file; if that alone
  turns out not to be enough in a signed build, the fix is a later change, and this rule must change with it.
- The shared scheme exists and references both test plans; Xcode Cloud only sees shared schemes.
- The test plans hold exactly the expected test targets, and each one resolves. A plan's target in
  a local package needs a folder reference to that package in the project: without one xcodebuild
  drops the target silently and reports success.
- The Xcode Cloud scripts exist and are executable (Xcode Cloud ignores them otherwise), and
  .xcode-version holds a version.
- The look (step 8, P3 and P4 on #2; the icon of pklnx/dokumentum-legacy#232 and pklnx/dokumentum-legacy#427). The app icon is Dokumentum/AppIcon.icon, text only:
  icon.json parses, every image-name exists in its Assets/ folder and is SVG text, no other file is there, the layers
  are the files ICON_LAYERS pins (sha256, copied unmodified from the design-system release ICON_SOURCE) in the order
  ICON_LAYER_ORDER, each one flat (exactly ICON_LAYER_ROOT, one group with exactly ICON_GROUP, one path), and the
  effective values of icon.json (the ground, each layer's fill and opacity, default, dark and tinted) are the ones
  ICON_GROUND and ICON_VALUES pin; a plain key next to its -specializations list fails, because Icon Composer and
  actool then ignore the list. docs/brand/ holds exactly README.md and the files BRAND_FILES pins, and the README names
  the release and commit. The old AppIcon set, which would collide with the icon, stays gone. TARGETS pins the app
  icon's name (the app only: the extension's catalog has none) and the global accent per target: AccentColor for the
  iOS app and the extension, none for the Mac app (P4's fallback, measured on pklnx/dokumentum-legacy#184).
- The accent's contrast, computed from the colour sets with WCAG's formula (CONTRAST_ROLES): the tint (AccentColor) as
  text on #ffffff and #f2f2f7 in light and on #000000, #1c1c1e and #2c2c2e in dark; white on the fill (AccentFill)
  and on the extension's AccentColor, light and dark. Each pair reaches 4.5:1. The UISmoke audit does not see a closed
  swipe action, hence this check.
- The date picker's tint (#67, part A of #45). The brand accent stays as decided: ACCENT_PINS pins the exact colours of
  AccentColor, AccentFill and the extension's AccentColor, light and dark. The date picker has its own colour set,
  DatePickerTint (dark #d4d2f9, light #484aaa), which reaches 4.5:1 on the backgrounds DATE_TINT lists: the capsule,
  the popover's chevron and, in dark, the one measured disc of today's number (`0x595967`, one cell, not the grid:
  measured again when the tint changes, checks.md). The colour is used only in Dokumentum/Platform/DatePickerTint.swift,
  as `.tint(Color(.datePickerTint))` inside `#if os(iOS)`; elsewhere the modifier call `.datePickerTint()` is the only
  form (not `Color(.datePickerTint)`, `Color.datePickerTint`, `UIColor.datePickerTint`, the names "DatePickerTint" or
  "datePickerTint" in a string, a reference to the modifier without its call). Every `DatePicker` of Dokumentum/
  (`DatePicker(`, `DatePicker<...>(`, `DatePicker.init(`; any other use of the name fails) has `.datePickerTint()` in the
  6 lines after its call and trailing closure, and the extension has no DatePicker. A text pattern: not seen are a
  picker built in a helper whose view is returned without the modifier, a name put together from pieces, and a
  modifier that belongs to the next view.
- The prominent and default buttons (pklnx/dokumentum-legacy#458): white sits on their fill, so the fill is the accent's fill role, never the
  tint (#9791f1 in dark: 2.75:1). In Dokumentum/: every `.buttonStyle(...)` whose argument has "prominent" (also
  `BorderedProminentButtonStyle()` and over a line break) has `.tint(Color(.accentFill))` in the 6 lines of its modifier
  chain after it (directive lines skipped; a tint before the style is not recognised); every default shortcut
  (`.keyboardShortcut(.defaultAction)`, `KeyboardShortcut.defaultAction`, and `.return`, `KeyEquivalent.return`,
  `"\r"` or `"\n"` with `modifiers: []`, also inside `KeyboardShortcut(...)`; not seen: a `modifiers` value held in a
  variable, `.init(...)`) and `placement: .confirmationAction` that can reach the Mac has it in the next 8
  lines (inside `#if os(macOS)` when the button is shared with the iPhone, whose glass must not change). Reaching the Mac
  is decided by a small `#if` stack: iOS-only is only `#if os(iOS)` and the `#else` of `#if os(macOS)` (`#elseif`
  replaces the top entry, `#else` flips it); every other condition, such as `#if !os(macOS)` or
  `#if canImport(UIKit)`, counts as reaching the Mac, on purpose. The fill counts the other way round: for the Mac's
  buttons only outside every `#if`, inside `#if os(macOS)` or in the `#else` of `#if os(iOS)` (`mac_tint_lines`); for a
  prominent button, which reaches both platforms, only outside every `#if` (`all_platform_tint_lines`; a fill in both
  branches is not recognised). A Mac button that cannot take the fill goes into
  UNFILLED_BUTTONS (file, line text, reason); an entry that matches no such line fails. Every `.tint(` argument (a
  ternary's branches too) is `Color(.accentFill)`, `Color(.destructiveFill)` or `.primary` (TINT_ARGUMENTS); a new
  colour is measured first. `.white` as a colour appears only as WHITE_ALLOWED lists (the corner handles' ring). The
  extension (DokumentumShare/) has no `.tint(` and no `.white`: its prominent OK takes the catalog's AccentColor,
  pinned by SHARE_FILL, so rule 1 does not run there. A text pattern, not a proof: it does not see a custom style, a
  white made another way (`Color(red:...)`), a style passed in as a parameter, or a tint on the next sibling view;
  look.md names the rule for those.
- The swipe actions and the red fills (pklnx/dokumentum-legacy#464): white sits on a swipe action's fill, and the system red under it is
  3.4 to 3.6:1, so the fill is the destructive fill (DestructiveFill, #d70015, 5.38:1; APP_DESTRUCTIVE in
  CONTRAST_ROLES). Rule 6: every `.swipeActions` block of Dokumentum/ (the bare trailing closure, `.swipeActions(...) {`
  and a `content:` closure inside the parentheses; no block fails and asks for a trailing closure) has at least as many
  `.tint(` as `Button(` or `Button {` (and at least one), each tint (a ternary's branches too) is
  `Color(.accentFill)` or `Color(.destructiveFill)` (SWIPE_TINTS; `.primary` is white in dark), and a block with
  `role: .destructive` or `role: ButtonRole.destructive` has `Color(.destructiveFill)`. Rule 7: `Color.red`,
  `UIColor.red`, `NSColor.red`, `systemRed`, and `.red` or `Color(.red)` as the argument of `.background(`, `.fill(`,
  `.backgroundStyle(`, `.listRowBackground(` or `.listRowSeparatorTint(` (RED_FILL, also split over lines) fail, and so
  does a `.foregroundStyle(.red)` or `.foregroundColor(.red)` inside a `.background` view (in its arguments, such as
  `.background(alignment: .center) { ... }`, or its trailing closure `.background { ... }`); a red glyph
  (`.foregroundStyle(.red)`) elsewhere stays. The extension also has no `.swipeActions`, no destructive role and none
  of these red fills. A text pattern: a button built in a helper outside the block is not counted, nor is the
  helper's role.
- No tracked file has a NUL byte in its first 8 KB: the repository holds text only, with no exceptions (plan of #2,
  probe 2).

    python3 scripts/check-project.py                 # from the repository root
    python3 scripts/check-project.py --self-test
"""
import fnmatch
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree
import xml.parsers.expat

PROJECT = "Dokumentum.xcodeproj/project.pbxproj"
XCCONFIG = "Config/Project.xcconfig"
LOCAL_XCCONFIG = "Config/Local.xcconfig"
UNSIGNED_XCCONFIG = "Config/Unsigned.xcconfig"
SCHEME = "Dokumentum.xcodeproj/xcshareddata/xcschemes/Dokumentum.xcscheme"
XCODE_VERSION = ".xcode-version"
CI_SCRIPTS = ["ci_scripts/ci_post_clone.sh", "ci_scripts/ci_post_xcodebuild.sh"]
TEST_PLANS = {
    "TestPlans/Default.xctestplan": {
        "DokumentumTests", "DokumentumKitTests", "DokumentumTestSupportTests", "DokumentumCoreTests",
    },
    "TestPlans/UISmoke.xctestplan": {"DokumentumUITests"},
}
# Never in the .pbxproj, whether or not the xcconfig sets them at the moment.
XCCONFIG_ONLY = {
    "CODE_SIGN_ENTITLEMENTS",
    "DEVELOPMENT_TEAM",
    "IPHONEOS_DEPLOYMENT_TARGET",
    "MACOSX_DEPLOYMENT_TARGET",
    "PRODUCT_BUNDLE_IDENTIFIER",
    "SWIFT_VERSION",
    # Not even there: see CAMERA_USAGE_KEY and APP_ONLY_INFO_SETTINGS.
    "INFOPLIST_KEY_NSCameraUsageDescription",
    "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption",
    "INFOPLIST_KEY_LSApplicationCategoryType",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone",
}
# Never in the .pbxproj either: with no signing identity, Config/Unsigned.xcconfig does this from outside.
SIGNING_OVERRIDES = {"CODE_SIGN_IDENTITY", "CODE_SIGNING_ALLOWED", "OTHER_CODE_SIGN_FLAGS"}
# Not in Project.xcconfig either. CODE_SIGN_IDENTITY may stand there, just not as "-".
XCCONFIG_SIGNING_OVERRIDES = SIGNING_OVERRIDES - {"CODE_SIGN_IDENTITY"}
# The whole category "App Sandbox & Hardened Runtime" of CoreBuildSystem.xcspec, Xcode 27.1 (25 settings).
# An explicit list, not a prefix: ENABLE_PREVIEWS and ENABLE_TESTABILITY must keep passing, and some of
# these do not start with ENABLE_. A later Xcode may add settings: compare when .xcode-version changes.
CAPABILITY_SETTINGS = {
    "AUTOMATION_APPLE_EVENTS",
    "ENABLE_APP_SANDBOX",
    "ENABLE_FILE_ACCESS_DOWNLOADS_FOLDER",
    "ENABLE_FILE_ACCESS_MOVIES_FOLDER",
    "ENABLE_FILE_ACCESS_MUSIC_FOLDER",
    "ENABLE_FILE_ACCESS_PICTURE_FOLDER",
    "ENABLE_HARDENED_RUNTIME",
    "ENABLE_INCOMING_NETWORK_CONNECTIONS",
    "ENABLE_OUTGOING_NETWORK_CONNECTIONS",
    "ENABLE_RESOURCE_ACCESS_AUDIO_INPUT",
    "ENABLE_RESOURCE_ACCESS_BLUETOOTH",
    "ENABLE_RESOURCE_ACCESS_CALENDARS",
    "ENABLE_RESOURCE_ACCESS_CAMERA",
    "ENABLE_RESOURCE_ACCESS_CONTACTS",
    "ENABLE_RESOURCE_ACCESS_LOCATION",
    "ENABLE_RESOURCE_ACCESS_PHOTO_LIBRARY",
    "ENABLE_RESOURCE_ACCESS_PRINTING",
    "ENABLE_RESOURCE_ACCESS_USB",
    "ENABLE_USER_SELECTED_FILES",
    "RUNTIME_EXCEPTION_ALLOW_DYLD_ENVIRONMENT_VARIABLES",
    "RUNTIME_EXCEPTION_ALLOW_JIT",
    "RUNTIME_EXCEPTION_ALLOW_UNSIGNED_EXECUTABLE_MEMORY",
    "RUNTIME_EXCEPTION_DEBUGGING_TOOL",
    "RUNTIME_EXCEPTION_DISABLE_EXECUTABLE_PAGE_PROTECTION",
    "RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION",
}
# Hardened runtime, per target (#2, P1): the only form of ENABLE_HARDENED_RUNTIME, and the prefix of its variables.
HARDENED_RUNTIME = "ENABLE_HARDENED_RUNTIME"
HARDENED_RUNTIME_FORM = "$(DOKUMENTUM_HARDENED_RUNTIME_$(TARGET_NAME))"
HARDENED_RUNTIME_PREFIX = "DOKUMENTUM_HARDENED_RUNTIME_"
ALLOWED_INCLUDE = '#include? "Local.xcconfig"'
# Every condition Project.xcconfig may use, as a whole. A list, not a pattern: see the docstring.
XCCONFIG_CONDITIONS = {"", "[sdk=iphone*]", "[sdk=iphoneos*]", "[sdk=iphonesimulator*]", "[sdk=macosx*]"}

# Identifiers and entitlements: docs/development/plan.md, section 2.
TEAM = "88GY2V9C2A"
CONTAINER = "iCloud.space.pklnx.Dokumentum"
APP_GROUP = "group.space.pklnx.dokumentum"
IOS_APP_ENTITLEMENTS = "Config/Dokumentum-iOS.entitlements"
MAC_APP_ENTITLEMENTS = "Config/Dokumentum-macOS.entitlements"
SHARE_ENTITLEMENTS = "Config/DokumentumShare.entitlements"
IOS_APP_INFO = "Config/Info-iOS.plist"
MAC_APP_INFO = "Config/Info-macOS.plist"
SHARE_INFO = "Config/DokumentumShare-Info.plist"
USER_SELECTED_READ_WRITE = "com.apple.security.files.user-selected.read-write"
ENTITLEMENTS = {
    IOS_APP_ENTITLEMENTS: {
        "aps-environment": "development",
        "com.apple.developer.icloud-container-identifiers": [CONTAINER],
        "com.apple.developer.icloud-services": ["CloudKit"],
        "com.apple.security.application-groups": [APP_GROUP],
    },
    MAC_APP_ENTITLEMENTS: {
        "com.apple.developer.aps-environment": "development",
        "com.apple.developer.icloud-container-identifiers": [CONTAINER],
        "com.apple.developer.icloud-services": ["CloudKit"],
        "com.apple.security.app-sandbox": True,
        # Files the user picks, read and write: the import reads them (pklnx/dokumentum-legacy#4), the backup export writes a new folder into
        # the one the user picks (pklnx/dokumentum-legacy#17, part 2; maintainer 2026-11-16). A drop received as a file needs no key.
        USER_SELECTED_READ_WRITE: True,
    },
    SHARE_ENTITLEMENTS: {"com.apple.security.application-groups": [APP_GROUP]},
}
ALL_SDKS = "iphoneos iphonesimulator macosx"
IOS_SDKS = "iphoneos iphonesimulator"
APP_TARGET = "Dokumentum"
SHARE_TARGET = "DokumentumShare"
SHARE_FOLDER = "DokumentumShare"
# The store and the model stay out of the extension (CLAUDE.md, plan.md section 3.4).
SHARE_FORBIDDEN_WORDS = {"DokumentumCore", "SwiftData"}
# Folders whose Swift files are compiled only in Debug builds (pklnx/dokumentum-legacy#31, part 2: the Sync lab writes past the app's paths).
DEBUG_ONLY_FOLDERS = ["Dokumentum/Features/SyncLab"]
# The only package product the extension links: the share queue's format, Foundation only (plan of pklnx/dokumentum-legacy#4, part 4).
SHARE_PACKAGE_PRODUCTS = ["DokumentumKit"]
# The package products the app links. scripts/check-privacy-manifest.py scans their sources for the app's manifest
# (MANIFESTS there); the two lists change together.
APP_PACKAGE_PRODUCTS = ["DokumentumCore", "DokumentumKit"]
# The only Swift files that may import FoundationModels: the classifier, and its tests, which construct the
# framework's errors (#1, part 2, review N6).
MODEL_IMPORT_FILES = {
    "Packages/DokumentumCore/Sources/DokumentumCore/Classification/FoundationModelsClassifier.swift",
    "Packages/DokumentumCore/Tests/DokumentumCoreTests/FoundationModelsClassifierTests.swift",
}
SERVER_MODEL_WORD = "PrivateCloudCompute"
MODEL_IMPORT = re.compile(
    r"^\s*(?:@[\w()., ]+\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?FoundationModels\b")
# The only Swift files that may import CoreSpotlight (pklnx/dokumentum-legacy#13, part 2, plan section 5): the system adapter and its mapping
# test, which builds CSSearchableItem objects and never calls an index.
SPOTLIGHT_IMPORT_FILES = {
    "Dokumentum/Platform/SystemSpotlightIndex.swift",
    "DokumentumTests/SystemSpotlightIndexMappingTests.swift",
}
SPOTLIGHT_IMPORT = re.compile(
    r"^\s*(?:@[\w()., ]+\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?CoreSpotlight\b")
# Registering shortcut parameters or donating (pklnx/dokumentum-legacy#13, part 3, D5): no code line may do either.
SHORTCUT_REGISTRATION = re.compile(
    r"\bupdateAppShortcutParameters\b|\bIntentDonationManager\b|\bdonate\b|\bcallAsFunction\s*\(\s*donate\b")
# The only Swift files that may open or touch a store file directly (pklnx/dokumentum-legacy#54, item 8): the store and its compatibility
# check (both refuse a live path first in a test run), the Sync lab's schema initializer, the refused-store fixture
# (refuses a live path first) and the test helpers that every other test goes through (`TestStores.swift`).
STORE_OPEN_FILES = {
    "Packages/DokumentumCore/Sources/DokumentumCore/Store/ArchiveStore.swift",
    "Packages/DokumentumCore/Sources/DokumentumCore/Store/StoreCompatibility.swift",
    "Packages/DokumentumCore/Sources/DokumentumCore/Store/DebugSchemaInitializer.swift",
    "Dokumentum/Features/Fixtures/UITestRefusedStore.swift",
    "Packages/DokumentumCore/Sources/DokumentumCoreTestSupport/TestStores.swift",
}
STORE_OPEN = re.compile(
    r"\bModelContainer\s*\(|\bModelContainer\.init\s*\(|\bModelConfiguration\s*\(|\.modelContainer\s*\(\s*for\s*:"
    r"|\baddPersistentStore\s*\(|\bNSPersistentContainer\s*\(|\bNSPersistentCloudKitContainer\s*\("
    r"|\bNSPersistentStoreDescription\s*\(|\bloadPersistentStores\b"
    r"|\bNSPersistentStoreCoordinator\s*\.\s*metadataForPersistentStore\s*\("
    r"|\bNSPersistentStoreCoordinator\s*\.\s*setMetadata\s*\("
    r"|\bNSPersistentStore\s*\("
    r"|:\s*ModelContainer\s*=\s*(?:try[!?]?\s+)?\.init\s*\("
    r"|\bmigratePersistentStore\b|\breplacePersistentStore\b|\bdestroyPersistentStore\b")
STRING_START = re.compile(r'(#*)("""|")')


def code_lines(text, keep_strings=False):
    """The code of each line of Swift `text`, with comments and string literals blanked (newlines kept, so line
    numbers stay; with `keep_strings` the string literals stay and only the comments are blanked). A small scanner with three states: code, a string literal ("...", \"\"\"...\"\"\", raw #"..."#,
    with escapes) and a block comment (nested, as Swift's). The code of an interpolation \\( ... ) inside a string
    counts as code. So a // or /* inside a string hides nothing (review D2 of pklnx/dokumentum-legacy#235), and a word in a string or a
    comment is not code."""
    out = []
    stack = []  # ["string", hashes, multiline] or ["interpolation", open parentheses]
    block = 0
    i, n = 0, len(text)

    def blank(segment):
        out.append(re.sub(r"[^\n]", " ", segment))

    def literal(segment):
        out.append(segment if keep_strings else re.sub(r"[^\n]", " ", segment))

    while i < n:
        top = stack[-1] if stack else None
        if block:
            if text.startswith("/*", i) or text.startswith("*/", i):
                block += 1 if text[i] == "/" else -1
                blank(text[i:i + 2])
                i += 2
            else:
                blank(text[i])
                i += 1
            continue
        if top and top[0] == "string":
            _, hashes, multiline = top
            escape = "\\" + "#" * hashes
            close = ('"""' if multiline else '"') + "#" * hashes
            if text.startswith(escape + "(", i):
                stack.append(["interpolation", 0])
                literal(text[i:i + len(escape) + 1])
                i += len(escape) + 1
            elif text.startswith(escape, i):
                literal(text[i:i + len(escape) + 1])
                i += len(escape) + 1
            elif text.startswith(close, i):
                stack.pop()
                literal(close)
                i += len(close)
            else:
                if text[i] == "\n" and not multiline:
                    stack.pop()  # an unterminated literal ends with its line
                literal(text[i])
                i += 1
            continue
        if text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end < 0 else end
            blank(text[i:end])
            i = end
            continue
        if text.startswith("/*", i):
            block = 1
            blank("/*")
            i += 2
            continue
        start = STRING_START.match(text, i) if text[i] in '#"' else None
        if start:
            stack.append(["string", len(start.group(1)), start.group(2) == '"""'])
            literal(start.group(0))
            i = start.end()
            continue
        if top and top[0] == "interpolation":
            if text[i] == "(":
                top[1] += 1
            elif text[i] == ")":
                if top[1] == 0:
                    stack.pop()
                    literal(")")
                    i += 1
                    continue
                top[1] -= 1
        out.append(text[i])
        i += 1
    return "".join(out).split("\n")
# What a tapped Spotlight result needs in both app Info.plists (pklnx/dokumentum-legacy#13, part 2, B2; the swiftdoc of onContinueUserActivity:
# the type must be listed in NSUserActivityTypes): CSSearchableItemActionType's value.
USER_ACTIVITY_TYPES_KEY = "NSUserActivityTypes"
SPOTLIGHT_ACTIVITY_TYPES = ["com.apple.corespotlightitem"]
# Folders that hold build output, never sources.
SKIPPED_FOLDERS = {"build", ".build", "DerivedData"}
# The App Store keys of step 8 (#2, part 1): export compliance (P6: no encryption of its own) and the category (P7).
# In the app's files on both platforms, never in a build setting (APP_ONLY_INFO_SETTINGS).
APP_STORE_INFO = {
    "ITSAppUsesNonExemptEncryption": False,
    "LSApplicationCategoryType": "public.app-category.productivity",
}
# The app's whole iOS Info.plist file (plan of pklnx/dokumentum-legacy#6, part 5, T13 and N4): CloudKit's silent pushes, and the
# processing task with the continued-processing tasks, whose identifiers do not overlap; the iPhone orientations and
# the App Store keys (#2, part 1). A change of the rule is a change here, on purpose.
BACKGROUND_TASK_PREFIX = "space.pklnx.Dokumentum."
IOS_APP_INFO_CONTENT = {
    "BGTaskSchedulerPermittedIdentifiers": [
        "space.pklnx.Dokumentum.continued.*",
        "space.pklnx.Dokumentum.backgroundProcessing",
    ],
    "UIBackgroundModes": ["remote-notification", "processing"],
    "UISupportedInterfaceOrientations~iphone": [
        "UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
    ],
    USER_ACTIVITY_TYPES_KEY: SPOTLIGHT_ACTIVITY_TYPES,
    **APP_STORE_INFO,
}
# The Mac app's whole Info.plist file: the App Store keys and the Spotlight result's activity type.
MAC_APP_INFO_CONTENT = {**APP_STORE_INFO, USER_ACTIVITY_TYPES_KEY: SPOTLIGHT_ACTIVITY_TYPES}
# The only INFOPLIST_KEY_ settings Project.xcconfig may set; the .pbxproj sets none. CFBundleDisplayName goes into every
# target on purpose; the _Generation keys resolve empty outside the iOS app (APP_INFO_KEYS). Anything else would reach
# the extension's and the test bundles' Info.plists and belongs into an Info.plist file (review B-N2 on pklnx/dokumentum-legacy#189).
XCCONFIG_INFOPLIST_SETTINGS = {
    "INFOPLIST_KEY_CFBundleDisplayName",
    "INFOPLIST_KEY_UIApplicationSceneManifest_Generation",
    "INFOPLIST_KEY_UILaunchScreen_Generation",
}
INFOPLIST_SETTING_PREFIX = "INFOPLIST_KEY_"
# Keys only the app has, which therefore never come from a build setting: such a setting writes its key into every
# target's generated Info.plist, also where it resolves empty (measured on pklnx/dokumentum-legacy#182). Not CFBundleDisplayName, which every
# target carries on purpose.
APP_ONLY_INFO_SETTINGS = {
    "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption",
    "INFOPLIST_KEY_LSApplicationCategoryType",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone",
}
# The extension's whole Info.plist file: PDFs and images only. A change of the rule is a change here, on purpose.
SHARE_INFO_CONTENT = {"NSExtension": {
    "NSExtensionAttributes": {
        "NSExtensionActivationRule": (
            "SUBQUERY(extensionItems, $item, SUBQUERY($item.attachments, $attachment, "
            'ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO "com.adobe.pdf" OR '
            'ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO "public.image").@count >= 1).@count >= 1'),
    },
    "NSExtensionPointIdentifier": "com.apple.share-services",
    "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
}}


# The look (step 8, P3 and P4 on #2; docs/development/look.md, "Look"). The app icon is an Icon Composer bundle of
# text only. A set and an .icon with the same name would collide, so the old AppIcon set stays gone.
APP_ICON = "Dokumentum/AppIcon.icon"
APP_ICON_JSON = f"{APP_ICON}/icon.json"
APP_ICON_ASSETS = f"{APP_ICON}/Assets"
APP_ICON_SET = "Dokumentum/Assets.xcassets/AppIcon.appiconset"
# The layers are the design system's own files (pklnx/dokumentum-legacy#427), copied unmodified and never edited here: ICON_SOURCE names the
# release and commit they come from (the script cannot prove that offline; the sha256 in ICON_LAYERS and BRAND_FILES say
# which bytes are accepted). Each layer is flat: a root with exactly ICON_LAYER_ROOT, one group with exactly ICON_GROUP
# around one path whose fill is a plain colour (the opacities live in icon.json). A new mark is the maintainer's
# decision: it comes from the design system first, then the layers, docs/brand/ and these pins are replaced together.
ICON_SOURCE = {"repository": "pklnx/design-system", "release": "v0.4.0",
               "commit": "e5978b5d7738ea1680495e4995d765af9e219673", "folder": "project/assets/Logos/products"}
# The only elements of a layer, and the attributes of its path.
ICON_ELEMENTS = {"g", "path"}
ICON_PATH_ATTRIBUTES = {"d", "fill", "transform"}
ICON_LAYER_ROOT = {"viewBox": "0 0 1024 1024", "width": "1024", "height": "1024"}
ICON_GROUP = {"transform": "scale(10.24)"}
ICON_LAYER_PREFIX = "dokumentum-icon-layer-"
# Top layer first, as icon.json lists them.
ICON_LAYER_ORDER = [f"{ICON_LAYER_PREFIX}{name}.svg" for name in ("bookmark", "lines", "fold", "front", "back")]
ICON_LAYERS = {
    "dokumentum-icon-layer-back.svg": "c44f67a7e71b91e81cec4c9ba1b035ab35c67e03e01cbd76ab6b1be25224156d",
    "dokumentum-icon-layer-bookmark.svg": "a6d7927325859715062e1f0b8f00bd443676228c3b88ce48e7e31acae8451ac2",
    "dokumentum-icon-layer-fold.svg": "dac878c7c8e00f7615c78ed1df97a9a2cba823fb4158e617b94332b0c74c7147",
    "dokumentum-icon-layer-front.svg": "89320c6b4b9bd7b5ac2a6e652d3d32cfedf7aacb440c5329a2381bbb5102e6e5",
    "dokumentum-icon-layer-lines.svg": "ac28ed6c589c790340caf1e719a0f1ae6e3d5718545f2c3b9ce349117b0d60c9",
}
BRAND_FOLDER = "docs/brand"
BRAND_README = "README.md"
BRAND_FILES = {
    "dokumentum-mark-light.svg": "537a057d3d14cbb899357c3af1f2c2465de665bf0f4cc8494d9633dbeaf86dee",
    "dokumentum-mark-dark.svg": "ee4f36aa142d64f7875f8ee80a743e6acd2a8c1c2571c9bbafd5844f15315d1b",
    "dokumentum-mark-black.svg": "7651c10b201494e4c08acdf65271ae2fb1d2f3e36ebbda1c1a70cdaab6db01c6",
    "dokumentum-mark-white.svg": "7a22fa657c59ee8a136200bca547666fbf6bbf98a33c25f363583bcbff0cdf66",
    "dokumentum-mark-small-light.svg": "19b0dddb5efbd1f6720420282d7f138013edd4da3c32c854fd3c83a361ef3033",
    "dokumentum-mark-small-dark.svg": "243c79c4d78ebd7587cb24b8fbb3151c3f6cc113da2fb5b153365b386805aff2",
    "dokumentum-lockup-light.svg": "c1ac028397d57781eaa9dec16b74bf937ab008f5536d420eeabfc5470a91bbee",
    "dokumentum-lockup-dark.svg": "86bfda60e96e57884205c0dae3e3189a24299cb3a6308cac6120eb2663be6c82",
    "dokumentum-lockup-black.svg": "6f225613c73fe61d8a99e78a5640533d4808dbbcba43173c82aff6398bc2dcfb",
    "dokumentum-lockup-white.svg": "b07e5d5fc521359da491277b909407e85f1003b68d23a9355677144bd54c83d8",
}


def icon_colour(value):
    """"#rrggbb" as icon.json spells a colour: extended sRGB, five decimals, opaque."""
    red, green, blue = (int(value[index:index + 2], 16) / 255 for index in (1, 3, 5))
    return f"extended-srgb:{red:.5f},{green:.5f},{blue:.5f},1.00000"


def icon_solid(value):
    return {"solid": icon_colour(value)}


def icon_gradient(top, bottom):
    """A vertical gradient from `top` to `bottom`, as Icon Composer writes it."""
    return {"linear-gradient": [icon_colour(top), icon_colour(bottom)],
            "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


# The effective values of icon.json (the maintainer's table of 2026-11-24, pklnx/dokumentum-legacy#427), per appearance: "default" is the
# plain value or the list's entry without an appearance. A missing entry means none: the layer's own SVG fill for
# the default, Icon Composer's derived colour for dark and tinted. An absent opacity counts as {"default": 1}. The
# tinted ground shows in no rendition (the system tint replaces it); it is pinned because the table has it.
ICON_GROUND = {"fill": {"default": icon_gradient("#7d80dc", "#484aaa"), "dark": icon_gradient("#2a2a2e", "#0f0f11"),
                        "tinted": icon_gradient("#3a3a3e", "#1a1a1c")}}
ICON_VALUES = {
    "bookmark": {"fill": {"dark": icon_solid("#ffffff"), "tinted": icon_solid("#1a1a1c")}, "opacity": {"default": 1}},
    "lines": {"fill": {"dark": icon_solid("#ffffff"), "tinted": icon_solid("#1a1a1c")}, "opacity": {"default": 0.32}},
    "fold": {"fill": {"dark": icon_solid("#ffffff"), "tinted": icon_solid("#1a1a1c")}, "opacity": {"default": 0.2}},
    "front": {"fill": {"default": icon_gradient("#ffffff", "#eef0ff"), "dark": icon_gradient("#7d80dc", "#484aaa"),
                       "tinted": icon_gradient("#f2f2f7", "#b9b9c2")}, "opacity": {"default": 1}},
    "back": {"fill": {"dark": icon_solid("#7d80dc"), "tinted": icon_solid("#ffffff")},
             "opacity": {"default": 0.55, "dark": 0.533, "tinted": 0.35}},
}
APP_ICON_SETTING = "ASSETCATALOG_COMPILER_APPICON_NAME"
ACCENT_SETTING = "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME"
# The accent's two roles (P4): the tint (AccentColor) as text and glyphs on iOS's backgrounds, the fill (AccentFill,
# and the extension's AccentColor, whose only use is the prominent OK button) under white text. Each colour must reach
# MINIMUM_CONTRAST against every background of its role, in light and in dark; a colour set without a dark colour shows
# its universal colour in dark too. The UISmoke audit does not see a closed swipe action, hence this computed check.
APP_TINT = "Dokumentum/Assets.xcassets/AccentColor.colorset"
APP_FILL = "Dokumentum/Assets.xcassets/AccentFill.colorset"
APP_DESTRUCTIVE = "Dokumentum/Assets.xcassets/DestructiveFill.colorset"  # pklnx/dokumentum-legacy#464: white under it on a swipe action
SHARE_FILL = "DokumentumShare/Assets.xcassets/AccentColor.colorset"
APP_DATE_TINT = "Dokumentum/Assets.xcassets/DatePickerTint.colorset"  # #67: the date picker's own, lighter tint in dark
MINIMUM_CONTRAST = 4.5
WHITE = 0xFFFFFF
TINT_BACKGROUNDS = {"light": [0xFFFFFF, 0xF2F2F7], "dark": [0x000000, 0x1C1C1E, 0x2C2C2E]}
FILL_BACKGROUNDS = {"light": [WHITE], "dark": [WHITE]}
# The date picker's tint (#67, part A of #45) is text and a glyph on the picker's capsule and on its glass popover on
# the iPhone. The backgrounds are measured on the iPhone simulator (iOS 27) with the colour as decided: the capsule
# (`#3e3e42` dark, `#efeff0` light), the popover's chevron (`#424245`, `#ffffff`), and the lightest pixel of today's
# disc, the tint at about 17 % over the glass (`#595967`, `#e5e5f5`). The dark `0x595967` is ONE measured cell, not the
# grid: it is the disc of today's number on 4 December 2026 (row 1, Friday) and is measured again whenever the tint
# changes (checks.md). The glass follows what lies under it, so other cells can differ.
DATE_TINT = {"light": [0xEFEFF0, 0xFFFFFF, 0xE5E5F5], "dark": [0x3E3E42, 0x424245, 0x595967]}
CONTRAST_ROLES = {
    APP_TINT: ("the tint, as text on", TINT_BACKGROUNDS),
    APP_DATE_TINT: ("the date picker tint, as text on", DATE_TINT),
    APP_FILL: ("the fill, under the text", FILL_BACKGROUNDS),
    APP_DESTRUCTIVE: ("the destructive fill, under the text", FILL_BACKGROUNDS),
    SHARE_FILL: ("the extension's fill, under the text", FILL_BACKGROUNDS),
}
# The brand accent stays as decided (#67, part A of #45: only the date picker gets a lighter tint in dark). The contrast
# check above only needs 4.5:1, so a colour set that drifts to another passing value would go unseen; these exact
# values are pinned, per colour set and mode. A new brand colour is the maintainer's decision, and changes here.
ACCENT_PINS = {
    APP_TINT: {"light": 0x484AAA, "dark": 0x9791F1},
    APP_FILL: {"light": 0x484AAA, "dark": 0x484AAA},
    SHARE_FILL: {"light": 0x484AAA, "dark": 0x484AAA},
}
# A tracked file with a NUL byte in its first BINARY_PROBE_BYTES is binary. The repository holds text only (plan of #2,
# probe 2: the icon too), with no exceptions.
BINARY_PROBE_BYTES = 8192


def on_ios_and_mac(ios, mac):
    return {"iphoneos": ios, "iphonesimulator": ios, "macosx": mac}


# The camera's usage text (pklnx/dokumentum-legacy#5, part 2, P1): only in the iOS app's Info.plist file, never as a build setting. The
# text itself is the maintainer's; its German is in Dokumentum/InfoPlist.xcstrings.
CAMERA_USAGE_KEY = "NSCameraUsageDescription"
CAMERA_USAGE_SETTING = "INFOPLIST_KEY_NSCameraUsageDescription"
# The catalog's entry is `manual`, so Xcode does not follow the plist: its English text is pinned to the plist's here.
INFOPLIST_CATALOG = "Dokumentum/InfoPlist.xcstrings"
assert CAMERA_USAGE_SETTING in XCCONFIG_ONLY


# The generated keys only the iOS app has, and what the app resolves them to per SDK; every other target resolves
# them empty, and a _Generation setting that resolves empty adds no key (#2, part 1).
APP_INFO_KEYS = {
    "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": on_ios_and_mac("YES", ""),
    "INFOPLIST_KEY_UILaunchScreen_Generation": on_ios_and_mac("YES", ""),
}
NO_APP_INFO_KEYS = {key: on_ios_and_mac("", "") for key in APP_INFO_KEYS}
# Keys TARGETS gives per SDK; the files among them must exist.
PER_SDK_KEYS = ["CODE_SIGN_ENTITLEMENTS", "INFOPLIST_FILE", HARDENED_RUNTIME, APP_ICON_SETTING, ACCENT_SETTING,
                *APP_INFO_KEYS]
FILE_KEYS = {"CODE_SIGN_ENTITLEMENTS", "INFOPLIST_FILE"}


# What each target must resolve to, per SDK it supports.
TARGETS = {
    APP_TARGET: {
        "PRODUCT_BUNDLE_IDENTIFIER": "space.pklnx.Dokumentum",
        "SUPPORTED_PLATFORMS": ALL_SDKS,
        "CODE_SIGN_ENTITLEMENTS": on_ios_and_mac(IOS_APP_ENTITLEMENTS, MAC_APP_ENTITLEMENTS),
        "INFOPLIST_FILE": on_ios_and_mac(IOS_APP_INFO, MAC_APP_INFO),
        HARDENED_RUNTIME: on_ios_and_mac("YES", "YES"),
        APP_ICON_SETTING: on_ios_and_mac("AppIcon", "AppIcon"),
        # P4's Mac fallback: white on the list's selection reached 3.76:1 in dark under the tint (measured on pklnx/dokumentum-legacy#184).
        ACCENT_SETTING: on_ios_and_mac("AccentColor", ""),
        **APP_INFO_KEYS,
    },
    SHARE_TARGET: {
        "PRODUCT_BUNDLE_IDENTIFIER": "space.pklnx.Dokumentum.Share",
        "SUPPORTED_PLATFORMS": IOS_SDKS,
        "CODE_SIGN_ENTITLEMENTS": on_ios_and_mac(SHARE_ENTITLEMENTS, None),
        "INFOPLIST_FILE": on_ios_and_mac(SHARE_INFO, None),
        HARDENED_RUNTIME: on_ios_and_mac("NO", None),
        APP_ICON_SETTING: on_ios_and_mac("", None),
        ACCENT_SETTING: on_ios_and_mac("AccentColor", None),
        **NO_APP_INFO_KEYS,
    },
    "DokumentumTests": {
        "PRODUCT_BUNDLE_IDENTIFIER": "space.pklnx.Dokumentum.Tests",
        "SUPPORTED_PLATFORMS": ALL_SDKS,
        "CODE_SIGN_ENTITLEMENTS": on_ios_and_mac("", ""),
        "INFOPLIST_FILE": on_ios_and_mac("", ""),
        HARDENED_RUNTIME: on_ios_and_mac("NO", "NO"),
        APP_ICON_SETTING: on_ios_and_mac("", ""),
        ACCENT_SETTING: on_ios_and_mac("", ""),
        **NO_APP_INFO_KEYS,
    },
    "DokumentumUITests": {
        "PRODUCT_BUNDLE_IDENTIFIER": "space.pklnx.Dokumentum.UITests",
        "SUPPORTED_PLATFORMS": ALL_SDKS,
        "CODE_SIGN_ENTITLEMENTS": on_ios_and_mac("", ""),
        "INFOPLIST_FILE": on_ios_and_mac("", ""),
        HARDENED_RUNTIME: on_ios_and_mac("NO", "NO"),
        APP_ICON_SETTING: on_ios_and_mac("", ""),
        ACCENT_SETTING: on_ios_and_mac("", ""),
        **NO_APP_INFO_KEYS,
    },
}
# Config/Unsigned.xcconfig: macOS only, so the simulator keeps the real team and keys.
UNSIGNED_SETTINGS = {
    "CODE_SIGN_IDENTITY": [("[sdk=macosx*]", "-")],
    "DEVELOPMENT_TEAM": [("[sdk=macosx*]", "")],
    "CODE_SIGN_ENTITLEMENTS": [("[sdk=macosx*]", "")],
}


def parse_plist(text):
    """Parses the old-style (OpenStep) property list format of a .pbxproj into dicts, lists and strings."""
    token = re.compile(r'\s+|//[^\n]*|/\*.*?\*/|"((?:[^"\\]|\\.)*)"|([\w$/.:\-]+)|([{}()=;,])', re.S)
    tokens = []
    position = 0
    while position < len(text):
        match = token.match(text, position)
        if not match:
            raise ValueError(f"unexpected character {text[position]!r} at offset {position}")
        position = match.end()
        if match.group(1) is not None:
            tokens.append(("string", re.sub(r"\\(.)", r"\1", match.group(1))))
        elif match.group(2) is not None:
            tokens.append(("string", match.group(2)))
        elif match.group(3) is not None:
            tokens.append((match.group(3), match.group(3)))

    index = 0

    def expect(kind):
        nonlocal index
        if index >= len(tokens) or tokens[index][0] != kind:
            found = tokens[index][1] if index < len(tokens) else "the end"
            raise ValueError(f"expected {kind!r}, found {found!r}")
        index += 1
        return tokens[index - 1][1]

    def value():
        nonlocal index
        if index >= len(tokens):
            raise ValueError("unexpected end")
        kind, text_value = tokens[index]
        if kind == "string":
            index += 1
            return text_value
        if kind == "{":
            index += 1
            result = {}
            while tokens[index][0] != "}":
                key = expect("string")
                expect("=")
                result[key] = value()
                expect(";")
            index += 1
            return result
        if kind == "(":
            index += 1
            result = []
            while tokens[index][0] != ")":
                result.append(value())
                if tokens[index][0] != ")":
                    expect(",")
            index += 1
            return result
        raise ValueError(f"unexpected {text_value!r}")

    try:
        result = value()
    except IndexError:
        raise ValueError("unexpected end") from None
    if index != len(tokens):
        raise ValueError(f"unexpected {tokens[index][1]!r} after the end")
    return result


def parse_xcconfig(text):
    """The settings of an xcconfig: {key: [(condition, value)]}. The key has no [sdk=...] condition."""
    settings = {}
    for line in text.splitlines():
        # Xcode also accepts a space before a condition: `KEY [sdk=*] = value`. A space inside the bracket
        # stays, because Xcode reads it as part of the pattern, and such a condition fails check_xcconfig.
        match = re.match(r"\s*([A-Za-z_]\w*)((?:\s*\[[^\]]*\])*)\s*=\s*(.*?)\s*$", line)
        if match:
            value = re.sub(r"\s*//.*$", "", match.group(3))
            settings.setdefault(match.group(1), []).append(("".join(re.findall(r"\[[^\]]*\]", match.group(2))), value))
    return settings


def xcconfig_includes(text):
    """The #include lines of an xcconfig, stripped. Xcode also accepts `# include`."""
    return [line.strip() for line in text.splitlines() if re.match(r"\s*#\s*include", line)]


def resolve(settings, name, target, sdk, depth=0):
    """What a setting of the xcconfig resolves to for a target and an SDK, inner $(...) first. As in the
    build system the last line that applies wins. A condition that is not on the SDK counts as applying,
    so a line set for one configuration only shows up as a wrong value instead of being overlooked."""
    if name == "TARGET_NAME":
        return target
    value = ""
    for condition, candidate in settings.get(name, []):
        sdks = re.findall(r"\[sdk=([^\]]*)\]", condition)
        if all(fnmatch.fnmatch(sdk, pattern) for pattern in sdks):
            value = candidate
    return expand(settings, value, target, sdk, depth + 1)


def expand(settings, value, target, sdk, depth=0):
    """A value with its $(NAME) and $(NAME:default=x) references replaced."""
    if depth > 16:
        raise ValueError(f"{value} refers to itself")

    def replacement(match):
        name, _, default = match.group(1).partition(":default=")
        return resolve(settings, name, target, sdk, depth) or default

    while True:
        expanded = re.sub(r"\$\(([^$()]*)\)", replacement, value)
        if expanded == value:
            return value
        value = expanded


def setting_name(key):
    """A build setting's name without its condition: `KEY[sdk=macosx*]` becomes `KEY`."""
    return key.split("[", 1)[0].strip()


def file_reference_paths(objects, group_id, prefix=""):
    """{object id: path relative to the project} for everything below a group."""
    paths = {}
    group = objects.get(group_id, {})
    for child_id in group.get("children", []):
        child = objects.get(child_id, {})
        path = child.get("path", "")
        full = str(pathlib.PurePosixPath(prefix, path)) if path else prefix
        if child.get("isa") == "PBXGroup":
            paths.update(file_reference_paths(objects, child_id, full))
        elif child.get("sourceTree") == "<group>":
            paths[child_id] = full
    return paths


def second_base_configuration_keys(configuration):
    """baseConfigurationReferenceAnchor and ...RelativePath: the form of a base configuration that lies
    inside a synchronized folder."""
    return sorted(key for key in configuration if key.startswith("baseConfigurationReference")
                  and key != "baseConfigurationReference")


def check_build_configurations(objects, project, paths, xcconfig_keys):
    problems = []
    protected = xcconfig_keys | XCCONFIG_ONLY
    configurations = objects.get(project.get("buildConfigurationList"), {}).get("buildConfigurations", [])
    if not configurations:
        problems.append("the project has no build configurations")
    for configuration_id in configurations:
        configuration = objects.get(configuration_id, {})
        where = f"project configuration {configuration.get('name')}"
        if paths.get(configuration.get("baseConfigurationReference")) != XCCONFIG:
            problems.append(f"{where}: its base configuration must be {XCCONFIG}")
        for key in second_base_configuration_keys(configuration):
            problems.append(f"{where}: {key} names another base configuration; {XCCONFIG} is the only one")
        for key in sorted(configuration.get("buildSettings", {})):
            problems += check_project_setting(where, key, protected)
    for target_id in project.get("targets", []):
        target = objects.get(target_id, {})
        for configuration_id in objects.get(target.get("buildConfigurationList"), {}).get("buildConfigurations", []):
            configuration = objects.get(configuration_id, {})
            where = f"target {target.get('name')}, configuration {configuration.get('name')}"
            if "baseConfigurationReference" in configuration:
                problems.append(f"{where}: has its own base configuration; {XCCONFIG} is the only one")
            for key in second_base_configuration_keys(configuration):
                problems.append(f"{where}: {key} names its own base configuration; {XCCONFIG} is the only one")
            for key in sorted(configuration.get("buildSettings", {})):
                problems += check_project_setting(where, key, protected)
    for target_id, attributes in project.get("attributes", {}).get("TargetAttributes", {}).items():
        name = objects.get(target_id, {}).get("name", target_id)
        if "DevelopmentTeam" in attributes:
            problems.append(f"target {name}: DevelopmentTeam in its target attributes; the team belongs into {XCCONFIG}")
        if "ProvisioningStyle" in attributes:
            problems.append(f"target {name}: ProvisioningStyle in its target attributes; CODE_SIGN_STYLE belongs into {XCCONFIG}")
    return problems


def check_project_setting(where, key, protected):
    """One build setting of a project or target configuration in the .pbxproj."""
    name = setting_name(key)
    if name in CAPABILITY_SETTINGS:
        return [f"{where}: sets {key}, which injects entitlements past the entitlements files"]
    if name in SIGNING_OVERRIDES:
        return [f"{where}: sets {key}; no project or target overrides signing ({UNSIGNED_XCCONFIG} does, from outside)"]
    if name.startswith(INFOPLIST_SETTING_PREFIX) and name not in protected:
        return [f"{where}: sets {key}; Info.plist keys come from {XCCONFIG} (XCCONFIG_INFOPLIST_SETTINGS) or the "
                "Info.plist files in Config/, never from the .pbxproj"]
    if name in protected:
        return [f"{where}: sets {key}, which belongs into {XCCONFIG}"]
    return []


def check_xcconfig(text, settings):
    """Signing, capability settings and includes in Project.xcconfig."""
    problems = []
    for line in xcconfig_includes(text):
        if line != ALLOWED_INCLUDE:
            problems.append(f"{XCCONFIG}: {line}; the only include allowed is {ALLOWED_INCLUDE}")
    for key in sorted(CAPABILITY_SETTINGS & set(settings)):
        if key == HARDENED_RUNTIME and settings[key] == [("", HARDENED_RUNTIME_FORM)]:
            continue
        for condition, value in settings[key]:
            if key == HARDENED_RUNTIME:
                problems.append(f"{XCCONFIG}: sets {key}{condition} = {value}; hardened runtime is set per target, "
                                f"only as the one line {key} = {HARDENED_RUNTIME_FORM} (#2, P1)")
            else:
                problems.append(f"{XCCONFIG}: sets {key}{condition} = {value}, which injects entitlements past "
                                "the entitlements files")
    for key, lines in sorted(settings.items()):
        if key.startswith(HARDENED_RUNTIME_PREFIX):
            for condition, value in lines:
                if condition or value not in ("YES", "NO"):
                    problems.append(f"{XCCONFIG}: sets {key}{condition} = {value}; a target's hardened runtime is "
                                    "one unconditioned YES or NO")
    for key in sorted(XCCONFIG_SIGNING_OVERRIDES & set(settings)):
        problems.append(f"{XCCONFIG}: sets {key}; a build that signs differently says so on its command line")
    if CAMERA_USAGE_SETTING in settings:
        problems.append(f"{XCCONFIG}: uses {CAMERA_USAGE_SETTING}, which puts the key into every target's Info.plist; "
                        f"the text belongs into {IOS_APP_INFO}")
    for key in sorted(settings):
        if key.startswith(INFOPLIST_SETTING_PREFIX) and key not in XCCONFIG_INFOPLIST_SETTINGS | {CAMERA_USAGE_SETTING}:
            problems.append(f"{XCCONFIG}: sets {key}, which is not in XCCONFIG_INFOPLIST_SETTINGS: an INFOPLIST_KEY_ "
                            "setting reaches every target's Info.plist, also the extension's; put the key into the "
                            "app's Info.plist files, or into that list with a reason")
    for key in sorted(APP_ONLY_INFO_SETTINGS & set(settings)):
        problems.append(f"{XCCONFIG}: uses {key}, which puts the key into every target's Info.plist, also the "
                        f"extension's; it belongs into {IOS_APP_INFO} and {MAC_APP_INFO}")
    for key, lines in sorted(settings.items()):
        for condition, _ in lines:
            if condition not in XCCONFIG_CONDITIONS:
                problems.append(f"{XCCONFIG}: {key}{condition} uses a condition this script cannot resolve; "
                                "use [sdk=macosx*] or [sdk=iphone*]")
    if settings.get("DEVELOPMENT_TEAM") != [("", TEAM)]:
        problems.append(f"{XCCONFIG}: DEVELOPMENT_TEAM must be one line with the team {TEAM}")
    if settings.get("CODE_SIGN_STYLE") != [("", "Automatic")]:
        problems.append(f"{XCCONFIG}: CODE_SIGN_STYLE must be one line with Automatic")
    if any(value for _, value in settings.get("DEVELOPMENT_TEAM", [])):
        for condition, value in settings.get("CODE_SIGN_IDENTITY", []):
            if expand(settings, value, "", "macosx").strip("\"'") == "-":
                problems.append(f"{XCCONFIG}: CODE_SIGN_IDENTITY{condition} = - next to a team gives an ad hoc "
                                "macOS build with exit 0")
    for _, value in settings.get("SUPPORTED_PLATFORMS", []):
        if ":default=" in value:
            problems.append(f"{XCCONFIG}: SUPPORTED_PLATFORMS uses :default=, which makes a simulator build exit 70; "
                            "use one explicit variable per target")
    return problems


def check_targets(root, objects, project, settings):
    """Each target against its row in TARGETS, on every SDK it supports."""
    problems = []
    names = {objects.get(target_id, {}).get("name") for target_id in project.get("targets", [])}
    for name in sorted(set(TARGETS) - names):
        problems.append(f"{PROJECT}: target {name} is missing")
    for name in sorted(names - set(TARGETS), key=str):
        problems.append(f"{PROJECT}: target {name} has no row in TARGETS in scripts/check-project.py")
    for name in sorted(set(TARGETS) & names):
        expected = TARGETS[name]
        sdks = expected["SUPPORTED_PLATFORMS"].split()
        for key in ("PRODUCT_BUNDLE_IDENTIFIER", "SUPPORTED_PLATFORMS"):
            for sdk in sdks:
                actual = resolve(settings, key, name, sdk)
                if actual != expected[key]:
                    problems.append(f"target {name}: {key} resolves to '{actual}' on {sdk}, expected '{expected[key]}'")
        for key in PER_SDK_KEYS:
            for sdk in sdks:
                actual = resolve(settings, key, name, sdk)
                if actual != expected[key][sdk]:
                    problems.append(f"target {name}: {key} resolves to '{actual}' on {sdk}, "
                                    f"expected '{expected[key][sdk]}'")
                if key in FILE_KEYS and actual and not (root / actual).is_file():
                    problems.append(f"target {name}: {key} on {sdk} names {actual}, which does not exist")
    return problems


def read_plist(root, name):
    """A property list as (dict, problem); the dict is None when it cannot be read."""
    path = root / name
    if not path.is_file():
        return None, f"{name} is missing"
    try:
        return plistlib.loads(path.read_bytes()), None
    except (plistlib.InvalidFileException, xml.parsers.expat.ExpatError, ValueError) as error:
        return None, f"{name}: not a valid property list: {error}"


def check_entitlements(root):
    """Exactly the reviewed keys and values; an unreviewed capability fails here."""
    problems = []
    for name, expected in ENTITLEMENTS.items():
        actual, problem = read_plist(root, name)
        if problem:
            problems.append(problem)
            continue
        for key in sorted(set(actual) - set(expected)):
            problems.append(f"{name}: {key} is not a reviewed entitlement")
        for key in sorted(set(expected) - set(actual)):
            problems.append(f"{name}: {key} is missing")
        for key in sorted(set(actual) & set(expected)):
            if actual[key] != expected[key]:
                problems.append(f"{name}: {key} is {actual[key]!r}, expected {expected[key]!r}")
    for path in sorted((root / "Config").glob("*.entitlements")):
        name = f"Config/{path.name}"
        if name not in ENTITLEMENTS:
            problems.append(f"{name} is not a reviewed entitlements file")
    return problems


def check_user_activity_types(root):
    """NSUserActivityTypes: exactly SPOTLIGHT_ACTIVITY_TYPES in both app Info.plists, absent in the extension's."""
    problems = []
    for name in (IOS_APP_INFO, MAC_APP_INFO):
        actual, problem = read_plist(root, name)
        if problem:
            continue
        if actual.get(USER_ACTIVITY_TYPES_KEY) != SPOTLIGHT_ACTIVITY_TYPES:
            problems.append(f"{name}: {USER_ACTIVITY_TYPES_KEY} must be exactly {SPOTLIGHT_ACTIVITY_TYPES} (a tapped "
                            f"Spotlight result, pklnx/dokumentum-legacy#13), found {actual.get(USER_ACTIVITY_TYPES_KEY)!r}")
    actual, problem = read_plist(root, SHARE_INFO)
    if not problem and USER_ACTIVITY_TYPES_KEY in actual:
        problems.append(f"{SHARE_INFO}: has {USER_ACTIVITY_TYPES_KEY}; only the app continues Spotlight results")
    return problems


def check_camera_catalog(root, camera):
    """The catalog's English camera text must equal the Info.plist's (a missing `en` compiles to the bare key)."""
    try:
        entry = json.loads((root / INFOPLIST_CATALOG).read_text(encoding="utf-8"))["strings"][CAMERA_USAGE_KEY]
        english = entry["localizations"]["en"]["stringUnit"]["value"]
    except (OSError, ValueError, KeyError, TypeError):
        return [f"{INFOPLIST_CATALOG}: {CAMERA_USAGE_KEY} has no English text; it must equal the one in {IOS_APP_INFO}"]
    if english != camera:
        return [f"{INFOPLIST_CATALOG}: the English {CAMERA_USAGE_KEY} text {english!r} differs from the one in "
                f"{IOS_APP_INFO}, {camera!r}"]
    return []


def check_info_plists(root):
    problems = check_user_activity_types(root)
    actual, problem = read_plist(root, IOS_APP_INFO)
    if problem:
        problems.append(problem)
    else:
        camera = actual.pop(CAMERA_USAGE_KEY, None)
        if not isinstance(camera, str) or not camera.strip():
            problems.append(f"{IOS_APP_INFO}: {CAMERA_USAGE_KEY} must hold the camera's usage text, found {camera!r}")
        else:
            problems += check_camera_catalog(root, camera)
        if actual != IOS_APP_INFO_CONTENT or not isinstance(actual.get("ITSAppUsesNonExemptEncryption"), bool):
            problems.append(f"{IOS_APP_INFO}: must hold exactly the reviewed background modes and task identifiers "
                            f"and {CAMERA_USAGE_KEY} (IOS_APP_INFO_CONTENT in scripts/check-project.py), found {actual}")
        problems += check_task_identifiers(actual.get("BGTaskSchedulerPermittedIdentifiers"))
    actual, problem = read_plist(root, MAC_APP_INFO)
    if problem:
        problems.append(problem)
    elif actual != MAC_APP_INFO_CONTENT or any(type(actual[key]) is not type(value)
                                               for key, value in MAC_APP_INFO_CONTENT.items()):
        problems.append(f"{MAC_APP_INFO}: must hold exactly the App Store keys and {USER_ACTIVITY_TYPES_KEY} "
                        "(MAC_APP_INFO_CONTENT in "
                        f"scripts/check-project.py), found {actual}")
    actual, problem = read_plist(root, SHARE_INFO)
    if problem:
        problems.append(problem)
    elif actual != SHARE_INFO_CONTENT:
        problems.append(f"{SHARE_INFO}: must hold exactly the reviewed keys and activation rule "
                        f"(SHARE_INFO_CONTENT in scripts/check-project.py), found {actual}")
    return problems


def check_task_identifiers(identifiers):
    """Background task identifiers: under the app's bundle identifier, no duplicates, and none falls under
    another one's wildcard (`<prefix>.*`), so a continued-processing task can never take the processing task's
    identifier (plan of pklnx/dokumentum-legacy#6, N4)."""
    if identifiers is None:
        return []
    if not isinstance(identifiers, list) or not all(isinstance(item, str) for item in identifiers):
        return [f"{IOS_APP_INFO}: BGTaskSchedulerPermittedIdentifiers must be a list of strings"]
    problems = []
    for identifier in identifiers:
        if not identifier.startswith(BACKGROUND_TASK_PREFIX):
            problems.append(f"{IOS_APP_INFO}: task identifier {identifier} is not under {BACKGROUND_TASK_PREFIX}")
    for duplicate in sorted({item for item in identifiers if identifiers.count(item) > 1}):
        problems.append(f"{IOS_APP_INFO}: task identifier {duplicate} is listed twice")
    for wildcard in identifiers:
        if not wildcard.endswith(".*"):
            continue
        for other in identifiers:
            if other != wildcard and other.startswith(wildcard[:-1]):
                problems.append(f"{IOS_APP_INFO}: task identifier {other} overlaps the wildcard {wildcard}")
    return problems


def check_local_xcconfig(root):
    """Config/Local.xcconfig overrides everything, so it stays personal. A file in the tree is fine; a
    committed one is not. A directory without git (the self-test's fixtures) has nothing committed."""
    try:
        result = subprocess.run(["git", "-C", str(root), "ls-files", "--", LOCAL_XCCONFIG], capture_output=True, text=True)
    except OSError as error:
        return [f"{LOCAL_XCCONFIG}: cannot ask git whether it is committed: {error}"]
    if result.returncode != 0:
        if (root / ".git").exists():
            return [f"{LOCAL_XCCONFIG}: cannot ask git whether it is committed: {result.stderr.strip()}"]
        return []
    if result.stdout.strip():
        return [f"{LOCAL_XCCONFIG} is committed; it overrides everything and stays personal"]
    return []


def check_share_sources(root):
    """The words of SHARE_FORBIDDEN_WORDS, anywhere in the extension's Swift files (see the docstring)."""
    problems = []
    pattern = re.compile(r"\b(" + "|".join(sorted(SHARE_FORBIDDEN_WORDS)) + r")\b")
    for path in sorted((root / SHARE_FOLDER).rglob("*.swift")):
        lines = path.read_bytes().decode("utf-8", errors="replace").splitlines()
        for number, line in enumerate(lines, start=1):
            for word in pattern.findall(line):
                problems.append(f"{path.relative_to(root)}:{number}: contains the word {word}; the extension never "
                                "touches the store (plan.md, section 3.4). Reword it if it is only a comment")
    return problems


def swift_sources(root):
    """Every .swift file under `root`, without build output and hidden folders, in a stable order."""
    paths = []
    for folder, folders, files in os.walk(root):
        folders[:] = sorted(name for name in folders if name not in SKIPPED_FOLDERS and not name.startswith("."))
        paths += [pathlib.Path(folder) / name for name in sorted(files) if name.endswith(".swift")]
    return paths


def check_model_sources(root):
    """The server model's word anywhere, imports of FoundationModels outside MODEL_IMPORT_FILES, and direct store
    opens outside STORE_OPEN_FILES (see the docstring)."""
    problems = []
    for path in swift_sources(root):
        relative = path.relative_to(root).as_posix()
        text = path.read_bytes().decode("utf-8", errors="replace")
        lines = text.splitlines()
        code_text = "\n".join(code_lines(text))
        for number, code in enumerate(code_text.split("\n"), start=1):
            if SHORTCUT_REGISTRATION.search(code):
                problems.append(f"{relative}:{number}: registers shortcut parameters or donates an intent; the app never "
                                "does (pklnx/dokumentum-legacy#13, part 3, D5)")
        # The store rules search the whole code, so a call split over two lines is found; the line is the match's first.
        open_lines = sorted({code_text.count("\n", 0, match.start()) + 1 for match in STORE_OPEN.finditer(code_text)})
        for number in open_lines if relative not in STORE_OPEN_FILES else []:
            problems.append(f"{relative}:{number}: opens or touches a store file directly; only STORE_OPEN_FILES do "
                            f"({', '.join(sorted(name.rsplit('/', 1)[-1] for name in STORE_OPEN_FILES))}); a test "
                            "opens a store through TestSupport.addTestStore or openTestContainer (pklnx/dokumentum-legacy#54, item 8)")
        for number, line in enumerate(lines, start=1):
            if SERVER_MODEL_WORD in line:
                problems.append(f"{relative}:{number}: contains {SERVER_MODEL_WORD}; the app uses only the on-device "
                                "model, never the server model (plan of #1, T13). Reword it if it is only a comment")
            if MODEL_IMPORT.search(line) and relative not in MODEL_IMPORT_FILES:
                problems.append(f"{relative}:{number}: imports FoundationModels; only the classifier and its tests do "
                                f"({', '.join(sorted(MODEL_IMPORT_FILES))})")
            if SPOTLIGHT_IMPORT.search(line) and relative not in SPOTLIGHT_IMPORT_FILES:
                problems.append(f"{relative}:{number}: imports CoreSpotlight; only the system adapter and its mapping "
                                f"test do ({', '.join(sorted(SPOTLIGHT_IMPORT_FILES))})")
    return problems


def check_package_target_paths(root):
    """Reject explicit target paths and .path member references; keep the privacy scan's default layout (pklnx/dokumentum-legacy#190)."""
    problems = []
    target = re.compile(r"\.\s*`?(?:target|executableTarget|testTarget|systemLibrary|binaryTarget|plugin|macro)`?\s*\(")
    argument = re.compile(r"[()]|\bpath`?\s*:")
    member = re.compile(r"\.\s*`?path\b`?")
    for path in swift_sources(root):
        if path.name != "Package.swift" and not fnmatch.fnmatchcase(path.name, "Package@swift-*.swift"):
            continue
        code = "\n".join(code_lines(path.read_text(encoding="utf-8")))
        for match in member.finditer(code):
            number = code.count("\n", 0, match.start()) + 1
            problems.append(f"{path.relative_to(root)}:{number}: referencing .path is not allowed; "
                            "use the default package layout so scripts/check-privacy-manifest.py "
                            "can discover every source target")
        for call in target.finditer(code):
            depth = 1
            for token in argument.finditer(code, call.end()):
                if token.group() == "(":
                    depth += 1
                elif token.group() == ")":
                    depth -= 1
                    if depth == 0:
                        break
                elif depth == 1:
                    number = code.count("\n", 0, token.start()) + 1
                    problems.append(f"{path.relative_to(root)}:{number}: target path: is not allowed; "
                                    "use the default package layout so scripts/check-privacy-manifest.py "
                                    "can discover every source target")
    return problems


def check_debug_only_sources(root):
    """Each Swift file of DEBUG_ONLY_FOLDERS is one top-level `#if DEBUG` … `#endif` block (see the docstring)."""
    problems = []
    for folder in DEBUG_ONLY_FOLDERS:
        for path in sorted((root / folder).rglob("*.swift")):
            name = path.relative_to(root)
            lines = path.read_bytes().decode("utf-8", errors="replace").splitlines()
            code = [(number, line) for number, line in enumerate(lines, start=1)
                    if line.strip() and not line.strip().startswith("//")]
            if not code or code[0][1].rstrip() != "#if DEBUG":
                problems.append(f"{name}: must start with #if DEBUG (Debug builds only, {folder})")
                continue
            if code[-1][1].rstrip() != "#endif":
                problems.append(f"{name}: must end with the #endif of its #if DEBUG ({folder})")
                continue
            for number, line in code[1:-1]:
                if line.startswith("#"):
                    problems.append(f"{name}:{number}: a top-level {line.split()[0]} inside the #if DEBUG block; "
                                    "only nested, indented conditions are allowed")
    return problems


def check_unsigned_xcconfig(root):
    path = root / UNSIGNED_XCCONFIG
    if not path.is_file():
        return [f"{UNSIGNED_XCCONFIG} is missing"]
    text = path.read_text(encoding="utf-8")
    problems = []
    if parse_xcconfig(text) != UNSIGNED_SETTINGS:
        problems.append(f"{UNSIGNED_XCCONFIG}: must hold exactly CODE_SIGN_IDENTITY[sdk=macosx*] = -, "
                        "DEVELOPMENT_TEAM[sdk=macosx*] = and CODE_SIGN_ENTITLEMENTS[sdk=macosx*] =")
    if xcconfig_includes(text):
        problems.append(f"{UNSIGNED_XCCONFIG}: includes another file")
    return problems


def platform_filters(entry):
    """Both forms xcodebuild accepts: `platformFilter = ios;` and `platformFilters = (ios, );`."""
    filters = set(entry.get("platformFilters", []))
    if "platformFilter" in entry:
        filters.add(entry["platformFilter"])
    return filters


def embeds_into_plugins(phase):
    """Both forms of the destination: `dstSubfolderSpec = 13;` and Xcode's newer `dstSubfolder = PlugIns;`."""
    destination = phase.get("dstSubfolderSpec") == "13" or phase.get("dstSubfolder") == "PlugIns"
    return destination and not phase.get("dstPath")


def product_names(objects, identifiers):
    """The productName of each XCSwiftPackageProductDependency, sorted (a missing one as its identifier)."""
    return sorted(str(objects.get(identifier, {}).get("productName", identifier)) for identifier in identifiers)


def check_share_extension(objects, project):
    """Embedded in the iOS app only, through both platform filters, into PlugIns; links exactly DokumentumKit."""
    by_name = {objects.get(target_id, {}).get("name"): target_id for target_id in project.get("targets", [])}
    if APP_TARGET not in by_name or SHARE_TARGET not in by_name:
        return []  # check_targets reports it.
    app, share_id = objects[by_name[APP_TARGET]], by_name[SHARE_TARGET]
    share = objects[share_id]
    problems = []

    dependencies = [objects.get(identifier, {}) for identifier in app.get("dependencies", [])]
    dependencies = [entry for entry in dependencies if entry.get("target") == share_id]
    if len(dependencies) != 1:
        problems.append(f"target {APP_TARGET}: needs one dependency on {SHARE_TARGET}, found {len(dependencies)}")
    for entry in dependencies:
        if platform_filters(entry) != {"ios"}:
            problems.append(f"target {APP_TARGET}: its dependency on {SHARE_TARGET} must be filtered to ios, "
                            f"found {sorted(platform_filters(entry))}")

    embedded = []
    for phase_id in app.get("buildPhases", []):
        phase = objects.get(phase_id, {})
        if phase.get("isa") == "PBXCopyFilesBuildPhase":
            entries = [objects.get(identifier, {}) for identifier in phase.get("files", [])]
            found = [entry for entry in entries if entry.get("fileRef") == share.get("productReference")]
            embedded += found
            if found and not embeds_into_plugins(phase):
                problems.append(f"target {APP_TARGET}: {phase.get('name')} must copy {SHARE_TARGET} into PlugIns")
    if len(embedded) != 1:
        problems.append(f"target {APP_TARGET}: needs to embed {SHARE_TARGET} once, found {len(embedded)}")
    for entry in embedded:
        if platform_filters(entry) != {"ios"}:
            problems.append(f"target {APP_TARGET}: the embedded {SHARE_TARGET} must be filtered to ios, "
                            f"found {sorted(platform_filters(entry))}")

    linked = product_names(objects, share.get("packageProductDependencies", []))
    if linked != SHARE_PACKAGE_PRODUCTS:
        problems.append(f"target {SHARE_TARGET}: must link exactly the package products {SHARE_PACKAGE_PRODUCTS}, "
                        f"found {linked}; the extension never links the store's package (plan.md, section 3.4)")
    in_phases = []
    for phase_id in share.get("buildPhases", []):
        for identifier in objects.get(phase_id, {}).get("files", []):
            entry = objects.get(identifier, {})
            if "productRef" in entry:
                in_phases.append(entry["productRef"])
    in_phases = product_names(objects, in_phases)
    if in_phases != SHARE_PACKAGE_PRODUCTS:
        problems.append(f"target {SHARE_TARGET}: its build phases must link exactly the package products "
                        f"{SHARE_PACKAGE_PRODUCTS}, found {in_phases} (plan.md, section 3.4)")
    return problems


def check_app_packages(objects, project):
    """The app links exactly APP_PACKAGE_PRODUCTS, as dependencies and in its build phases."""
    by_name = {objects.get(target_id, {}).get("name"): target_id for target_id in project.get("targets", [])}
    if APP_TARGET not in by_name:
        return []  # check_targets reports it.
    app = objects[by_name[APP_TARGET]]
    problems = []
    linked = product_names(objects, app.get("packageProductDependencies", []))
    if linked != APP_PACKAGE_PRODUCTS:
        problems.append(f"target {APP_TARGET}: must link exactly the package products {APP_PACKAGE_PRODUCTS}, found "
                        f"{linked}; a new product needs its sources in scripts/check-privacy-manifest.py's MANIFESTS")
    in_phases = []
    for phase_id in app.get("buildPhases", []):
        for identifier in objects.get(phase_id, {}).get("files", []):
            entry = objects.get(identifier, {})
            if "productRef" in entry:
                in_phases.append(entry["productRef"])
    in_phases = product_names(objects, in_phases)
    if in_phases != APP_PACKAGE_PRODUCTS:
        problems.append(f"target {APP_TARGET}: its build phases must link exactly the package products "
                        f"{APP_PACKAGE_PRODUCTS}, found {in_phases}")
    return problems


def check_scheme(root, target_ids):
    path = root / SCHEME
    if not path.is_file():
        return [f"{SCHEME} is missing; Xcode Cloud only sees shared schemes"]
    try:
        scheme = xml.etree.ElementTree.fromstring(path.read_text(encoding="utf-8"))
    except xml.etree.ElementTree.ParseError as error:
        return [f"{SCHEME}: not valid XML: {error}"]
    problems = []
    references = scheme.findall("./TestAction/TestPlans/TestPlanReference")
    found = {reference.get("reference", "").replace("container:", "") for reference in references}
    for plan in sorted(set(TEST_PLANS) - found):
        problems.append(f"{SCHEME}: does not reference {plan}")
    defaults = [r.get("reference", "") for r in references if r.get("default") == "YES"]
    if defaults != ["container:TestPlans/Default.xctestplan"]:
        problems.append(f"{SCHEME}: the default test plan must be TestPlans/Default.xctestplan, found {defaults}")
    for reference in scheme.iter("BuildableReference"):
        if reference.get("BlueprintIdentifier") not in target_ids:
            problems.append(
                f"{SCHEME}: {reference.get('BlueprintName')} points at a target that does not exist "
                f"({reference.get('BlueprintIdentifier')})")
    return problems


def check_test_plan(root, plan, expected, target_ids, paths):
    path = root / plan
    if not path.is_file():
        return [f"{plan} is missing"]
    try:
        entries = json.loads(path.read_text(encoding="utf-8")).get("testTargets", [])
    except ValueError as error:
        return [f"{plan}: not valid JSON: {error}"]
    problems = []
    names = {entry.get("target", {}).get("name") for entry in entries}
    for name in sorted(expected - names):
        problems.append(f"{plan}: {name} is missing")
    for name in sorted(names - expected, key=str):
        problems.append(f"{plan}: {name} is not expected here")
    project_folders = set(paths.values())
    for entry in entries:
        target = entry.get("target", {})
        name, identifier = target.get("name"), target.get("identifier")
        container = target.get("containerPath", "").replace("container:", "", 1).replace("\\/", "/")
        if container == "Dokumentum.xcodeproj":
            if target_ids.get(identifier) != name:
                problems.append(f"{plan}: {name} points at a target that does not exist ({identifier})")
        elif container not in project_folders:
            problems.append(f"{plan}: {name} is in {container}, which has no folder reference in the project, "
                            "so xcodebuild drops it silently")
        elif not (root / container / "Tests" / str(name)).is_dir() or identifier != name:
            problems.append(f"{plan}: {name} does not resolve to a test target in {container}")
    return problems


def svg_text_problem(data):
    """Why `data` is not SVG text, or None: UTF-8 without NUL bytes whose root element is <svg>."""
    if b"\0" in data:
        return "has NUL bytes"
    try:
        root = xml.etree.ElementTree.fromstring(data.decode("utf-8"))
    except (UnicodeDecodeError, xml.etree.ElementTree.ParseError) as error:
        return f"is not XML text ({error})"
    if root.tag not in ("svg", "{http://www.w3.org/2000/svg}svg"):
        return f"has the root element {root.tag}"
    return None


def svg_foreign_tags(element, allowed):
    """The local names of the elements in the subtree below `element` that are not in `allowed`, in document order."""
    return [child.tag.rpartition("}")[2] for child in element.iter()
            if child is not element and child.tag.rpartition("}")[2] not in allowed]


def icon_layer_problems(file, layer):
    """Why the layer at `file` (parsed) is not flat: exactly one group with exactly ICON_GROUP around exactly one
    path, a plain fill, no text and no other element; the hash pin forbids any change, these say what is wrong."""
    problems = []
    if dict(layer.attrib) != ICON_LAYER_ROOT:
        problems.append(f"{file}: its root has the attributes {dict(layer.attrib)}, expected {ICON_LAYER_ROOT}")
    for tag in svg_foreign_tags(layer, ICON_ELEMENTS):
        problems.append(f"{file}: has a <{tag}> element; a layer holds one group with one path")
    groups = list(layer)
    if len(groups) != 1 or groups[0].tag.rpartition("}")[2] != "g" or dict(groups[0].attrib) != ICON_GROUP:
        return problems + [f"{file}: is not one group with exactly the attributes {ICON_GROUP}"]
    group = groups[0]
    paths = [child.tag.rpartition("}")[2] for child in group]
    if paths != ["path"]:
        return problems + [f"{file}: its group holds {paths}, not exactly one path"]
    if any((element.text or "").strip() or (element.tail or "").strip() for element in layer.iter()):
        problems.append(f"{file}: has text; a layer holds no text")
    path = group[0]
    for attribute in sorted(set(path.attrib) - ICON_PATH_ATTRIBUTES):
        problems.append(f"{file}: its path has the attribute {attribute}; only {sorted(ICON_PATH_ATTRIBUTES)} "
                        "(the opacities live in icon.json)")
    fill = path.attrib.get("fill", "")
    if not re.fullmatch(r"#[0-9a-fA-F]{6}", fill):
        problems.append(f"{file}: the fill of its path is {fill!r}, not a plain #rrggbb colour")
    return problems


def icon_effective(owner, key, where):
    """(values, problems) of `key` ("fill" or "opacity") on `owner`, a dict of icon.json (the root or a layer): the
    values by appearance, "default" for the plain key or the list entry without an appearance. A plain key next to
    its list is a problem: Icon Composer and actool then ignore the list."""
    values, problems = {}, []
    listed = owner.get(f"{key}-specializations")
    if key in owner:
        values["default"] = owner[key]
    if listed is not None:
        if key in owner:
            problems.append(f'{where} has both "{key}" and "{key}-specializations"; Icon Composer and actool then '
                            "ignore the list")
        if not isinstance(listed, list):
            return values, problems + [f'{where} "{key}-specializations" is not a list']
        for entry in listed:
            if not isinstance(entry, dict) or "value" not in entry:
                problems.append(f'{where} "{key}-specializations" has an entry without a value')
                continue
            appearance = entry.get("appearance", "default")
            if appearance in values and not (appearance == "default" and key in owner):
                problems.append(f'{where} {key}-specializations has {appearance} twice')
            values.setdefault(appearance, entry["value"])
    return values, problems


def icon_value_problems(owner, where, pinned):
    """The problems of `owner`'s effective values against `pinned` ({key: {appearance: value}}); every key with a
    -specializations list is checked for the plain key next to it, the pinned or not."""
    problems = []
    keys = {name[:-len("-specializations")] for name in owner if name.endswith("-specializations")} | set(pinned)
    for key in sorted(keys):
        values, found = icon_effective(owner, key, where)
        problems += found
        if key in pinned:
            if key == "opacity" and not values:
                values = {"default": 1}
            if values != pinned[key] and not found:
                problems.append(f"{where} {key} is {json.dumps(values, sort_keys=True)}, "
                                f"{'ICON_GROUND' if where == 'the ground' else 'ICON_VALUES'} pins "
                                f"{json.dumps(pinned[key], sort_keys=True)}")
    return problems


def check_app_icon(root):
    """The .icon bundle: icon.json parses, its layers exist, are SVG text, pinned, flat and in order, and its effective
    values are the pinned ones."""
    problems = []
    if (root / APP_ICON_SET).exists():
        problems.append(f"{APP_ICON_SET} exists; it would collide with {APP_ICON}, the app icon (#2, P3)")
    path = root / APP_ICON_JSON
    if not path.is_file():
        return problems + [f"{APP_ICON_JSON} is missing"]
    try:
        icon = json.loads(path.read_text(encoding="utf-8"))
        layers = [layer for group in icon["groups"] for layer in group["layers"]]
        names = [layer["image-name"] for layer in layers]
    except (UnicodeDecodeError, ValueError, KeyError, TypeError) as error:
        return problems + [f"{APP_ICON_JSON}: cannot be parsed as an Icon Composer file with groups of layers: {error!r}"]
    if not names:
        problems.append(f"{APP_ICON_JSON}: has no layer")
    for name in names:
        if not isinstance(name, str) or not name or "/" in name or name.startswith("."):
            problems.append(f"{APP_ICON_JSON}: the image-name {name!r} is not a file name in {APP_ICON_ASSETS}")
            continue
        layer = root / APP_ICON_ASSETS / name
        if not layer.is_file():
            problems.append(f"{APP_ICON_JSON}: names {name}, which does not exist in {APP_ICON_ASSETS}")
            continue
        data = layer.read_bytes()
        problem = svg_text_problem(data)
        if problem:
            problems.append(f"{APP_ICON_ASSETS}/{name}: {problem}; every layer is SVG text (#2, P3)")
            continue
        if hashlib.sha256(data).hexdigest() != ICON_LAYERS.get(name):
            problems.append(f"{APP_ICON_ASSETS}/{name}: is not the layer that ICON_LAYERS pins; the layers are copied "
                            f"unmodified from the design system ({ICON_SOURCE['release']}), never edited by hand")
        # The shape is checked next to a wrong hash too: a layer replaced together with its hash stays flat.
        problems += icon_layer_problems(f"{APP_ICON_ASSETS}/{name}", xml.etree.ElementTree.fromstring(data.decode("utf-8")))
    assets = root / APP_ICON_ASSETS
    # Hidden files (Finder's .DS_Store) are not in git and not compiled into the icon.
    present = sorted(entry.name for entry in assets.iterdir() if not entry.name.startswith(".")) if assets.is_dir() else []
    for name in present:
        if name not in names:
            problems.append(f"{APP_ICON_ASSETS}/{name}: is not a layer of {APP_ICON_JSON}")
    if sorted(names, key=str) != sorted(ICON_LAYERS):
        problems.append(f"{APP_ICON_JSON}: the layers are {sorted(names, key=str)}, ICON_LAYERS pins {sorted(ICON_LAYERS)}")
    elif names != ICON_LAYER_ORDER:
        problems.append(f"{APP_ICON_JSON}: the layers {names} are not in the order {ICON_LAYER_ORDER} (top first)")
    problems += icon_value_problems(icon, "the ground", ICON_GROUND)
    for layer in layers:
        name = layer.get("image-name")
        short = name[len(ICON_LAYER_PREFIX):-len(".svg")] if name in ICON_LAYERS else None
        where = f"layer {short or layer.get('name')}"
        problems += icon_value_problems(layer, where, ICON_VALUES.get(short, {}))
    return problems


def check_brand(root):
    """docs/brand/ holds exactly the README and the files BRAND_FILES pins, all SVG text, and the README names the
    release and the commit of ICON_SOURCE."""
    problems = []
    folder = root / BRAND_FOLDER
    present = sorted(entry.name for entry in folder.iterdir() if not entry.name.startswith(".")) if folder.is_dir() else []
    for name in present:
        if name != BRAND_README and name not in BRAND_FILES:
            problems.append(f"{BRAND_FOLDER}/{name}: is not a brand file; the folder holds {BRAND_README} and the files "
                            "of BRAND_FILES")
    for name, digest in BRAND_FILES.items():
        file = folder / name
        if not file.is_file():
            problems.append(f"{BRAND_FOLDER}/{name} is missing")
            continue
        data = file.read_bytes()
        problem = svg_text_problem(data)
        if problem:
            problems.append(f"{BRAND_FOLDER}/{name}: {problem}; every brand file is SVG text")
        if hashlib.sha256(data).hexdigest() != digest:
            problems.append(f"{BRAND_FOLDER}/{name}: is not the file that BRAND_FILES pins; the brand files are copied "
                            f"unmodified from the design system ({ICON_SOURCE['release']}), never edited by hand")
    readme = folder / BRAND_README
    if not readme.is_file():
        problems.append(f"{BRAND_FOLDER}/{BRAND_README} is missing")
    else:
        text = readme.read_text(encoding="utf-8")
        if ICON_SOURCE["commit"] not in text or ICON_SOURCE["release"] not in text:
            problems.append(f"{BRAND_FOLDER}/{BRAND_README}: does not name the release {ICON_SOURCE['release']} and the "
                            f"commit {ICON_SOURCE['commit']} of ICON_SOURCE")
    return problems


def colour_component(text):
    """A colour set's component as 0-1: "0xRR" and "255" are 8-bit, a value with a point is a fraction."""
    text = str(text).strip()
    if text.lower().startswith("0x"):
        value = int(text, 16) / 255
    elif "." in text:
        value = float(text)
    else:
        value = int(text) / 255
    if not 0 <= value <= 1:
        raise ValueError(f"{text} is out of range")
    return value


def read_colour_set(root, name):
    """{"light": 0xRRGGBB, "dark": 0xRRGGBB} of a colour set, or a problem. Only sRGB, opaque, universal colours, with
    no appearance but dark; the universal colour also shows in dark when there is no dark one."""
    path = root / name / "Contents.json"
    if not path.is_file():
        return None, f"{name}/Contents.json is missing"
    try:
        entries = json.loads(path.read_text(encoding="utf-8"))["colors"]
        colours = {}
        for entry in entries:
            appearances = entry.get("appearances", [])
            if entry.get("idiom") != "universal" or appearances not in (
                    [], [{"appearance": "luminosity", "value": "dark"}], [{"appearance": "luminosity", "value": "light"}]):
                return None, (f"{name}: only universal colours with no appearance but light or dark are checked, found "
                              f"{entry.get('idiom')} {appearances}")
            colour = entry["color"]
            if colour.get("color-space") != "srgb":
                return None, f"{name}: the colour space is {colour.get('color-space')}, the contrast check needs srgb"
            components = colour["components"]
            # Xcode writes the alpha as a fraction in every form ("1.000").
            if float(components.get("alpha", "1")) != 1:
                return None, f"{name}: a colour is not opaque"
            rgb = 0
            for channel in ("red", "green", "blue"):
                rgb = rgb << 8 | round(colour_component(components[channel]) * 255)
            mode = appearances[0]["value"] if appearances else "any"
            colours[mode] = rgb
    except (UnicodeDecodeError, ValueError, KeyError, TypeError, AttributeError, IndexError) as error:
        return None, f"{name}/Contents.json: cannot be read as a colour set: {error!r}"
    light = colours.get("light", colours.get("any"))
    dark = colours.get("dark", colours.get("any"))
    if light is None or dark is None:
        return None, f"{name}: needs a universal colour, or a light and a dark one"
    return {"light": light, "dark": dark}, None


def relative_luminance(rgb):
    """WCAG 2 relative luminance of an sRGB colour 0xRRGGBB."""
    def linear(channel):
        value = channel / 255
        return value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4
    return 0.2126 * linear(rgb >> 16 & 0xFF) + 0.7152 * linear(rgb >> 8 & 0xFF) + 0.0722 * linear(rgb & 0xFF)


def contrast_ratio(first, second):
    """WCAG 2 contrast ratio of two sRGB colours."""
    lighter, darker = sorted((relative_luminance(first), relative_luminance(second)), reverse=True)
    return (lighter + 0.05) / (darker + 0.05)


def check_accent_contrast(root):
    """Every role's colour reaches MINIMUM_CONTRAST on every background of its role (CONTRAST_ROLES, #2, P4)."""
    problems = []
    for name, (role, backgrounds) in CONTRAST_ROLES.items():
        colours, problem = read_colour_set(root, name)
        if problem:
            problems.append(problem)
            continue
        for mode, others in backgrounds.items():
            for other in others:
                ratio = contrast_ratio(colours[mode], other)
                if ratio < MINIMUM_CONTRAST:
                    # Compared unrounded; a ratio that rounds to the minimum is shown with four decimals.
                    shown = f"{ratio:.2f}" if round(ratio, 2) < MINIMUM_CONTRAST else f"{ratio:.4f}"
                    problems.append(f"{name}: {role} #{other:06x} in {mode} mode is #{colours[mode]:06x}, "
                                    f"{shown}:1; at least {MINIMUM_CONTRAST}:1 (#2, P4)")
    return problems


def check_accent_pins(root):
    """The brand accent's colour sets hold exactly the values of ACCENT_PINS (#67): the date picker's lighter tint
    changes nothing else. An unreadable colour set is reported by `check_accent_contrast`."""
    problems = []
    for name, pinned in ACCENT_PINS.items():
        colours, problem = read_colour_set(root, name)
        if problem:
            continue
        for mode, value in pinned.items():
            if colours[mode] != value:
                problems.append(f"{name}: the {mode} colour is #{colours[mode]:06x}, pinned to #{value:06x}; the brand "
                                "accent does not change, only the date picker has its own tint, DatePickerTint (#67, look.md)")
    return problems


# The prominent and default buttons (pklnx/dokumentum-legacy#458, after #2, P4): white sits on the button's fill there, so the fill is the
# accent's fill role (AccentFill), never the tint, which is #9791f1 in dark (white on it: 2.75:1).
PROMINENT_TINT = ".tint(Color(.accentFill))"
PROMINENT_WINDOW = 6  # lines of the modifier chain after `.buttonStyle(... prominent ...)`, directive lines skipped
DEFAULT_WINDOW = 8  # the same after `.keyboardShortcut(.defaultAction)` or `placement: .confirmationAction`
# `Color(.destructiveFill)`: the destructive swipe actions (pklnx/dokumentum-legacy#464); `.primary`: bordered buttons.
TINT_ARGUMENTS = {"Color(.accentFill)", "Color(.destructiveFill)", ".primary"}
DESTRUCTIVE_TINT = "Color(.destructiveFill)"
SWIPE_ACTIONS = re.compile(r"\.swipeActions\b\s*[({]")
SWIPE_BUTTON = re.compile(r"\bButton\s*[({]")
# A swipe action's tint is one of the two fills white sits on: `.primary` is white in dark (pklnx/dokumentum-legacy#464, loop review N3).
SWIPE_TINTS = {"Color(.accentFill)", DESTRUCTIVE_TINT}
# `role: .destructive` and `role: ButtonRole.destructive`, matched in squeezed text (no white space).
DESTRUCTIVE_ROLE = re.compile(r"role:(?:ButtonRole)?\.destructive\b")
# A red under white (pklnx/dokumentum-legacy#464): the system red is 3.4 to 3.6:1 there. A red glyph (`.foregroundStyle(.red)`) is not a fill.
RED_FILL = re.compile(r"\b(?:Color|UIColor|NSColor)\.red\b|\bsystemRed\b"
                      r"|\.(?:background|fill|backgroundStyle|listRowBackground|listRowSeparatorTint)\("
                      r"\s*(?:Color\(\s*)?\.red\b")
# A shape painted red inside a `.background` view: its arguments (`.background(alignment: .center) { ... }`, a
# `content:` closure, a view argument) and its trailing closure. `.foregroundStyle(.red)` there is the fill, not a
# glyph.
RED_IN_BACKGROUND = re.compile(r"\.background\s*[({]")
RED_PAINT = re.compile(r"\.(?:foregroundStyle|foregroundColor)\(\s*\.red\b")
# `.white` as a colour in Dokumentum/, by file: the corner handles' ring (PhotoCleanupView, on the fill, 7.41:1).
WHITE_ALLOWED = {"Dokumentum/Features/Scan/PhotoCleanupView.swift": 1}
# A Mac button that cannot take the fill: (file, text of its line, reason). Empty: all of them do. An entry that no
# longer matches such a line fails, so the list cannot rot. The line is compared after `code_lines` blanked its string
# literals, so an entry whose line holds one never matches and fails as stale: write the line without its literal.
UNFILLED_BUTTONS = []
PROMINENT_FOLDER = "Dokumentum"
DIRECTIVE = re.compile(r"\s*#(if|elseif|else|endif)\b(.*)")


def closing_index(text, start):
    """The index after the bracket that closes the one at text[start], or None."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] in "([{":
            depth += 1
        elif text[index] in ")]}":
            depth -= 1
            if depth == 0:
                return index + 1
    return None


def tint_branches(argument):
    """The colours a `.tint(` argument can take: a ternary's two branches (nested ones too), else the argument."""
    argument = argument.strip()
    if argument.startswith("(") and closing_index(argument, 0) == len(argument):
        return tint_branches(argument[1:-1])
    depth = 0
    question = None
    for index, character in enumerate(argument):
        if character in "([{":
            depth += 1
        elif character in ")]}":
            depth -= 1
        elif depth == 0 and character == "?" and question is None:
            question = index
        elif depth == 0 and character == ":" and question is not None:
            return tint_branches(argument[question + 1:index]) + tint_branches(argument[index + 1:])
    return [argument]


def balanced(call):
    """`call` (a match without white space, such as `.fill(Color(.red`) with its open parentheses closed."""
    return call + ")" * (call.count("(") - call.count(")"))


def red_fills(text):
    """The red fills of Swift `text` (code lines): (line number, the matched text without white space, its
    parentheses closed) for each RED_FILL match, and for a `.foregroundStyle(.red)` or `.foregroundColor(.red)` inside
    a `.background` view: in its arguments or in its trailing closure. A match is also found when the call is split
    over lines (`.fill(` and `.red)` on two)."""
    found = []
    for match in RED_FILL.finditer(text):
        found.append((text.count("\n", 0, match.start()) + 1, balanced(re.sub(r"\s+", "", match.group(0)))))
    for match in RED_IN_BACKGROUND.finditer(text):
        end = closing_index(text, match.end() - 1)
        if end is None:
            continue
        if text[match.end() - 1] == "(":
            trailing = re.match(r"\s*\{", text[end:])
            if trailing:
                end = closing_index(text, end + trailing.end() - 1) or end
        for paint in RED_PAINT.finditer(text[match.end():end]):
            offset = match.end() + paint.start()
            red = balanced(re.sub(r"\s+", "", paint.group(0)))
            found.append((text.count("\n", 0, offset) + 1, f".background {{ ... {red} }}"))
    return found


def swipe_block(text, match):
    """The text of the closure of the `.swipeActions` that `match` found: the `{ ... }` after its arguments (the
    trailing closure), the one of a `content:` argument, or the one right after the match (the bare form); None when
    there is none."""
    if text[match.end() - 1] == "{":
        start = match.end() - 1
    else:
        end = closing_index(text, match.end() - 1)
        if end is None:
            return None
        content = re.search(r"\bcontent\s*:\s*\{", text[match.end():end])
        if content:
            start = match.end() + content.end() - 1
        else:
            rest = re.match(r"\s*\{", text[end:])
            if not rest:
                return None
            start = end + rest.end() - 1
    end = closing_index(text, start)
    return None if end is None else text[start:end]


def ios_only_lines(lines):
    """The indexes of the lines only iOS compiles, by a small `#if` stack: `#if` pushes an entry, `#elseif` replaces
    the top one, `#else` flips it, `#endif` pops. An entry is iOS-only only when its own condition is `os(iOS)`, or it
    is the `#else` of `os(macOS)` alone; every other condition (`!os(macOS)`, `canImport(UIKit)`, DEBUG ...) is
    ignored, so such a line is treated as reaching the Mac, on purpose (the strict side)."""
    stack = []  # [the conditions of this chain so far, iOS-only now]
    only = set()
    for index, line in enumerate(lines):
        directive = DIRECTIVE.match(line)
        if directive:
            kind, condition = directive.group(1), re.sub(r"\s+", "", directive.group(2))
            if kind == "if":
                stack.append([[condition], condition == "os(iOS)"])
            elif kind == "elseif" and stack:
                stack[-1] = [stack[-1][0] + [condition], condition == "os(iOS)"]
            elif kind == "else" and stack:
                stack[-1][1] = stack[-1][0] == ["os(macOS)"]
            elif kind == "endif" and stack:
                stack.pop()
            continue
        if any(entry[1] for entry in stack):
            only.add(index)
    return only


def tint_lines(lines, counts, empty_only=False):
    """The indexes of the code lines whose fill tint counts, by the same small `#if` stack as `ios_only_lines`: each
    entry holds the conditions of its chain so far and whether its branch counts now. `counts(kind, conditions)` says
    so for a branch: `kind` is "if", "elseif" or "else", `conditions` the chain's conditions up to and including this
    branch. A line counts when every open entry counts; with `empty_only` only a line outside every `#if` does."""
    stack = []
    counted = set()
    for index, line in enumerate(lines):
        directive = DIRECTIVE.match(line)
        if directive:
            kind, condition = directive.group(1), re.sub(r"\s+", "", directive.group(2))
            if kind == "if":
                stack.append([[condition], counts(kind, [condition])])
            elif kind == "elseif" and stack:
                chain = stack[-1][0] + [condition]
                stack[-1] = [chain, counts(kind, chain)]
            elif kind == "else" and stack:
                stack[-1][1] = counts(kind, stack[-1][0])
            elif kind == "endif" and stack:
                stack.pop()
            continue
        if not stack or (not empty_only and all(entry[1] for entry in stack)):
            counted.add(index)
    return counted


def mac_tint_lines(lines):
    """The indexes of the lines whose fill tint counts for the Mac: outside every `#if`, inside `#if os(macOS)` (also an
    `#elseif os(macOS)`), or in the `#else` of `#if os(iOS)` alone. A tint inside `#if os(iOS)`, `#if !os(macOS)`,
    `#if canImport(UIKit)`, `#if DEBUG` or any other condition does not count: it may not reach the Mac."""
    return tint_lines(lines, lambda kind, conditions: conditions[-1] == "os(macOS)" if kind != "else"
                      else conditions == ["os(iOS)"])


def all_platform_tint_lines(lines):
    """The indexes of the lines outside every `#if`: the only tint that reaches both platforms, which a prominent
    button needs (a fill in both branches of a conditional is not recognised)."""
    return tint_lines(lines, lambda kind, conditions: False, empty_only=True)


def chain_has_tint(lines, index, window, counting):
    """True when line `index` or one of the next `window` lines (directive lines skipped) has the fill tint on a line
    of `counting` (the indexes `mac_tint_lines` or `all_platform_tint_lines` return)."""
    seen = 0
    for number in range(index, len(lines)):
        if DIRECTIVE.match(lines[number]):
            continue
        if number in counting and PROMINENT_TINT in re.sub(r"\s+", "", lines[number]):
            return True
        seen += 1
        if seen > window:
            break
    return False


# The default shortcut's forms, matched on the squeezed argument of `.keyboardShortcut(`: `.defaultAction`,
# `KeyboardShortcut.defaultAction`, and a return key (`.return`, `KeyEquivalent.return`, "\r", "\n") with
# `modifiers: []`, bare or inside `KeyboardShortcut(...)`. `.keyboardShortcut(.return)` alone is Command-Return.
RETURN_KEY = r"(?:\.return|KeyEquivalent\.return|\"\\r\"|\"\\n\")"
DEFAULT_SHORTCUT = re.compile(
    r"(?:KeyboardShortcut)?\.defaultAction"
    rf"|{RETURN_KEY},modifiers:\[\](?:,.*)?"
    rf"|KeyboardShortcut\({RETURN_KEY},modifiers:\[\]\)(?:,.*)?")
SHORTCUT_CALL = re.compile(r"\.keyboardShortcut\s*\(")


def default_shortcuts(blanked, raw):
    """The offsets of the `.keyboardShortcut(` calls of `blanked` (the code, comments and strings blanked) whose argument
    in `raw` (the same text, strings kept) is one of the default shortcut's forms (DEFAULT_SHORTCUT)."""
    found = []
    for match in SHORTCUT_CALL.finditer(blanked):
        end = closing_index(blanked, match.end() - 1)
        if end is not None and DEFAULT_SHORTCUT.fullmatch(re.sub(r"\s+", "", raw[match.end():end - 1])):
            found.append(match.start())
    return found


def check_prominent_fill(root, allowed=None):
    """White-on-fill buttons of Dokumentum/ (rules 1 to 4) and the extension (rule 5; see the docstring)."""
    allowed = UNFILLED_BUTTONS if allowed is None else allowed
    problems = []
    matched = set()
    for path in swift_sources(root / PROMINENT_FOLDER):
        relative = path.relative_to(root).as_posix()
        raw = path.read_bytes().decode("utf-8", errors="replace")
        lines = code_lines(raw)
        text = "\n".join(lines)
        ios_only = ios_only_lines(lines)
        mac_tint, all_tint = mac_tint_lines(lines), all_platform_tint_lines(lines)

        def report(number, message):
            line_text = lines[number - 1].strip()
            for entry in allowed:
                if entry[0] == relative and entry[1] == line_text:
                    matched.add(tuple(entry))
                    return
            problems.append(f"{relative}:{number}: {message}")

        for match in re.finditer(r"\.buttonStyle\(", text):
            end = closing_index(text, match.end() - 1)
            if end is not None and "prominent" in text[match.end():end].lower():
                number = text.count("\n", 0, match.start()) + 1
                if not chain_has_tint(lines, number - 1, PROMINENT_WINDOW, all_tint):
                    report(number, f"a prominent button without {PROMINENT_TINT} in the {PROMINENT_WINDOW} lines "
                                   "after the style: white sits on the tint, which is #9791f1 in dark (2.75:1); add the "
                                   "fill tint after the style (look.md). A tint before the style is not recognised")
        starts = default_shortcuts(text, raw) + [match.start() for match in re.finditer(r"placement:\s*\.confirmationAction", text)]
        for start in sorted(starts):
            number = text.count("\n", 0, start) + 1
            if number - 1 in ios_only:
                continue
            if not chain_has_tint(lines, number - 1, DEFAULT_WINDOW, mac_tint):
                report(number, f"a default or confirmation button that reaches the Mac without {PROMINENT_TINT} in "
                               f"the {DEFAULT_WINDOW} lines after it (inside #if os(macOS) for a shared one). iOS-only "
                               "is only `#if os(iOS)` and the `#else` of `#if os(macOS)`; other forms such as "
                               "`#if !os(macOS)` or `#if canImport(UIKit)` count as reaching the Mac, on purpose; "
                               "the fill counts only outside every `#if`, in `#if os(macOS)` or in the `#else` of "
                               "`#if os(iOS)`")
        for match in re.finditer(r"\.tint\(", text):
            end = closing_index(text, match.end() - 1)
            number = text.count("\n", 0, match.start()) + 1
            argument = text[match.end():end - 1] if end is not None else ""
            for branch in tint_branches(argument):
                if relative == DATE_TINT_FILE and re.sub(r"\s+", "", branch) == DATE_TINT_ARGUMENT:
                    continue  # the one place the date picker's colour is used (check_date_picker_tint)
                if re.sub(r"\s+", "", branch) not in TINT_ARGUMENTS:
                    problems.append(f"{relative}:{number}: .tint({branch.strip()}) is none of "
                                    f"{', '.join(sorted(TINT_ARGUMENTS))}; measure the contrast of the label on it, "
                                    "then add it to TINT_ARGUMENTS (look.md)")
        for match in SWIPE_ACTIONS.finditer(text):
            number = text.count("\n", 0, match.start()) + 1
            block = swipe_block(text, match)
            if block is None:
                problems.append(f"{relative}:{number}: a swipe action without a block the check can read: use a "
                                "trailing closure, `.swipeActions(...) { ... }`, or `content: { ... }` (pklnx/dokumentum-legacy#464)")
                continue
            squeezed = re.sub(r"\s+", "", block)
            tints, buttons = squeezed.count(".tint("), len(SWIPE_BUTTON.findall(re.sub(r"\s+", " ", block)))
            if tints == 0 or tints < buttons:
                problems.append(f"{relative}:{number}: a swipe action without an explicit fill ({tints} `.tint(` for "
                                f"{buttons} `Button(`): add `.tint({DESTRUCTIVE_TINT})` to a destructive one, "
                                "`.tint(Color(.accentFill))` otherwise, one tint per button; the system's red under "
                                "white is 3.4 to 3.6:1 (look.md)")
            elif DESTRUCTIVE_ROLE.search(squeezed) and DESTRUCTIVE_TINT not in squeezed:
                problems.append(f"{relative}:{number}: a destructive swipe action without {DESTRUCTIVE_TINT} "
                                "(look.md)")
            for tint in re.finditer(r"\.tint\(", block):
                end = closing_index(block, tint.end() - 1)
                argument = block[tint.end():end - 1] if end is not None else ""
                for branch in tint_branches(argument):
                    if re.sub(r"\s+", "", branch) in TINT_ARGUMENTS - SWIPE_TINTS:
                        problems.append(f"{relative}:{number}: a swipe action tinted .tint({branch.strip()}): white "
                                        f"sits on a swipe action's tint, so it is {' or '.join(sorted(SWIPE_TINTS))} "
                                        "(look.md)")
        for number, red in red_fills(text):
            problems.append(f"{relative}:{number}: a red fill `{red}`: white on "
                            f"red needs {DESTRUCTIVE_TINT} (5.38:1), the system red is 3.4 to 3.6:1 (look.md)")
        whites = len(re.findall(r"\.white\b", text))
        if whites != WHITE_ALLOWED.get(relative, 0):
            problems.append(f"{relative}: has {whites} `.white` colour(s), WHITE_ALLOWED says "
                            f"{WHITE_ALLOWED.get(relative, 0)}; white on the accent needs the fill (look.md)")
    for entry in allowed:
        if tuple(entry) not in matched:
            problems.append(f"UNFILLED_BUTTONS: {entry[0]}: {entry[1]!r} matches no button without the fill tint "
                            "any more; remove the entry")
    extension_has = ("a swipe action, a destructive role or a red fill in the extension; it has none, and white on "
                     "red needs the destructive fill, which only the app's catalog holds (pklnx/dokumentum-legacy#464)")
    for path in swift_sources(root / SHARE_FOLDER):
        relative = path.relative_to(root).as_posix()
        code = code_lines(path.read_bytes().decode("utf-8", errors="replace"))
        for number, line in enumerate(code, start=1):
            if ".tint(" in line or re.search(r"\.white\b", line):
                problems.append(f"{relative}:{number}: a tint or a white in the extension; its "
                                "prominent OK takes the catalog's AccentColor, pinned by SHARE_FILL (pklnx/dokumentum-legacy#458)")
            if re.search(r"\.swipeActions\b", line) or DESTRUCTIVE_ROLE.search(re.sub(r"\s+", "", line)):
                problems.append(f"{relative}:{number}: {extension_has}")
        # The red fills over the whole text, so a call split over lines is seen as in the app.
        for number, _ in red_fills("\n".join(code)):
            problems.append(f"{relative}:{number}: {extension_has}")
    return problems


# The date picker's tint (#67, part A of #45). Its colour is used in one file, by one modifier; every `DatePicker` of the
# app takes the modifier, so none keeps the brand tint, which is 3.87:1 on the capsule in dark.
DATE_TINT_FILE = "Dokumentum/Platform/DatePickerTint.swift"
DATE_TINT_ARGUMENT = "Color(.datePickerTint)"
DATE_TINT_MODIFIER = re.compile(r"\.datePickerTint\s*\(\s*\)")
# Any other mention of the colour: `Color(.datePickerTint)`, `Color.datePickerTint`, `UIColor.datePickerTint`,
# `ColorResource.datePickerTint`, the names "DatePickerTint" and "datePickerTint" in strings (`Color("...")`,
# `UIColor(named:)`), a reference to the modifier without its call.
DATE_TINT_NAME = re.compile(r"datepickertint", re.IGNORECASE)
DATE_PICKER = re.compile(r"\bDatePicker\b")
DATE_PICKER_CALL = re.compile(r"\bDatePicker\s*(?:<[^<>()]*>)?\s*(?:\.init\s*)?\(")
DATE_PICKER_WINDOW = 6  # lines of the modifier chain after the picker's call, directive lines skipped


def check_date_picker_tint(root):
    """The date picker's colour is used in `DATE_TINT_FILE` only, there as `.tint(Color(.datePickerTint))` inside
    `#if os(iOS)`, and every `DatePicker` of Dokumentum/ has `.datePickerTint()` in the DATE_PICKER_WINDOW lines
    after its call (or its trailing closure); a picker with no tint of its own would draw the brand tint, which is
    3.87:1 on the open capsule in dark. A text pattern: it does not see a picker built in a helper whose view is
    returned without the modifier, a name put together from pieces, or a modifier that belongs to the next view."""
    problems = []
    file = root / DATE_TINT_FILE
    if not file.is_file():
        problems.append(f"{DATE_TINT_FILE} is missing: it holds the one use of the date picker's colour (#67)")
    else:
        lines = code_lines(file.read_bytes().decode("utf-8", errors="replace"))
        tint = f".tint({DATE_TINT_ARGUMENT})"
        tinted = [number for number, line in enumerate(lines) if tint in re.sub(r"\s+", "", line)]
        if (len(tinted) != 1 or re.sub(r"\s+", "", lines[tinted[0]]).count(tint) != 1
                or re.sub(r"\s+", "", "".join(lines)).count(tint) != 1 or tinted[0] not in ios_only_lines(lines)):
            problems.append(f"{DATE_TINT_FILE}: needs exactly one `.tint({DATE_TINT_ARGUMENT})`, inside `#if os(iOS)` "
                            "(the Mac's compact picker is a text field and keeps the system's look) (#67)")
    for folder in (PROMINENT_FOLDER, SHARE_FOLDER):
        for path in swift_sources(root / folder):
            relative = path.relative_to(root).as_posix()
            raw = path.read_bytes().decode("utf-8", errors="replace")
            text = "\n".join(code_lines(raw, keep_strings=True))  # comments blanked, strings kept
            code = "\n".join(code_lines(raw))
            if relative != DATE_TINT_FILE:
                allowed = {match.start() + 1 for match in DATE_TINT_MODIFIER.finditer(text)}  # after the point
                for match in DATE_TINT_NAME.finditer(text):
                    if match.start() not in allowed:
                        number = text.count("\n", 0, match.start()) + 1
                        problems.append(f"{relative}:{number}: the date picker's colour DatePickerTint is used only in "
                                        f"{DATE_TINT_FILE}; elsewhere the modifier `.datePickerTint()` is the only form (#67)")
            pickers = [match.start() for match in DATE_PICKER.finditer(code)]
            calls = {match.start(): match for match in DATE_PICKER_CALL.finditer(code)}
            for index, start in enumerate(pickers):
                number = code.count("\n", 0, start) + 1
                if folder == SHARE_FOLDER:
                    problems.append(f"{relative}:{number}: a DatePicker in the extension, whose catalog has no "
                                    "DatePickerTint; the app's pickers take .datePickerTint() (#67)")
                    continue
                if relative == DATE_TINT_FILE:
                    continue
                if start not in calls:
                    problems.append(f"{relative}:{number}: a use of DatePicker that is not a call the check can read "
                                    "(`DatePicker(`, `DatePicker<...>(`, `DatePicker.init(`); write the call, then "
                                    "put .datePickerTint() after it (#67)")
                    continue
                end = closing_index(code, calls[start].end() - 1)
                if end is None:
                    problems.append(f"{relative}:{number}: a DatePicker call the check cannot read (#67)")
                    continue
                after = re.match(r"\s*\{", code[end:])
                if after:  # the trailing closure (the label)
                    end = closing_index(code, end + after.end() - 1) or end
                limit = end
                seen = 0
                for line_end in re.finditer(r"\n", code[end:]):
                    seen += 1
                    limit = end + line_end.end()
                    if seen > DATE_PICKER_WINDOW:
                        break
                else:
                    limit = len(code)
                if index + 1 < len(pickers):
                    limit = min(limit, pickers[index + 1])
                if not DATE_TINT_MODIFIER.search(code[end:limit]):
                    problems.append(f"{relative}:{number}: a DatePicker without .datePickerTint() in the "
                                    f"{DATE_PICKER_WINDOW} lines after it (and its trailing closure): the picker would "
                                    "draw the brand tint, 3.87:1 on its open capsule in dark (look.md, #67)")
    return problems


def tracked_files(root):
    """The files git tracks under `root`; in a folder without git (the self-test's fixtures), every file."""
    try:
        result = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], capture_output=True)
    except OSError as error:
        raise ValueError(f"cannot ask git for the tracked files: {error}")
    if result.returncode == 0:
        return [name for name in result.stdout.decode("utf-8", errors="surrogateescape").split("\0") if name]
    if (root / ".git").exists():
        raise ValueError(f"cannot ask git for the tracked files: {result.stderr.decode(errors='replace').strip()}")
    return sorted(path.relative_to(root).as_posix() for path in root.rglob("*") if path.is_file())


def check_text_only(root):
    """No tracked file has a NUL byte in its first BINARY_PROBE_BYTES (#2, probe 2): the repository holds text only."""
    try:
        names = tracked_files(root)
    except ValueError as error:
        return [str(error)]
    problems = []
    for name in names:
        path = root / name
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as file:
            if b"\0" in file.read(BINARY_PROBE_BYTES):
                problems.append(f"{name}: has a NUL byte in its first {BINARY_PROBE_BYTES} bytes, so it is binary; the "
                                "repository holds text only (plan of #2, probe 2)")
    return problems


def check(root):
    """The problems of the repository at `root` (empty when it is fine)."""
    problems = []
    project_path = root / PROJECT
    xcconfig_path = root / XCCONFIG
    if not project_path.is_file():
        return [f"{PROJECT} is missing"]
    if not xcconfig_path.is_file():
        return [f"{XCCONFIG} is missing"]
    try:
        document = parse_plist(project_path.read_text(encoding="utf-8"))
    except ValueError as error:
        return [f"{PROJECT}: cannot be parsed: {error}"]
    objects = document.get("objects", {})
    project = objects.get(document.get("rootObject"), {})
    if project.get("isa") != "PBXProject":
        return [f"{PROJECT}: rootObject is not a PBXProject"]

    xcconfig_text = xcconfig_path.read_text(encoding="utf-8")
    settings = parse_xcconfig(xcconfig_text)
    paths = file_reference_paths(objects, project.get("mainGroup"))
    problems += check_build_configurations(objects, project, paths, set(settings))
    try:
        problems += check_xcconfig(xcconfig_text, settings)
        problems += check_targets(root, objects, project, settings)
    except ValueError as error:
        problems.append(f"{XCCONFIG}: {error}")
    problems += check_share_extension(objects, project)
    problems += check_app_packages(objects, project)
    problems += check_package_target_paths(root)
    problems += check_share_sources(root)
    problems += check_model_sources(root)
    problems += check_debug_only_sources(root)
    problems += check_local_xcconfig(root)
    problems += check_entitlements(root)
    problems += check_info_plists(root)
    problems += check_unsigned_xcconfig(root)
    problems += check_app_icon(root)
    problems += check_brand(root)
    problems += check_accent_contrast(root)
    problems += check_accent_pins(root)
    problems += check_prominent_fill(root)
    problems += check_date_picker_tint(root)
    problems += check_text_only(root)

    target_ids = {target_id: objects.get(target_id, {}).get("name") for target_id in project.get("targets", [])}
    problems += check_scheme(root, target_ids)
    for plan, expected in TEST_PLANS.items():
        problems += check_test_plan(root, plan, expected, target_ids, paths)

    for script in CI_SCRIPTS:
        if not (root / script).is_file():
            problems.append(f"{script} is missing")
        elif not os.access(root / script, os.X_OK):
            problems.append(f"{script} is not executable, so Xcode Cloud does not run it")
    version = root / XCODE_VERSION
    if not version.is_file() or not re.fullmatch(r"\d+\.\d+(\.\d+)?\s*", version.read_text(encoding="utf-8")):
        problems.append(f"{XCODE_VERSION} must hold one Xcode version, e.g. 27.1")
    return problems


FIXTURE_PROJECT = """// !$*UTF8*$!
{
	objects = {
		A0 = {isa = PBXProject; attributes = {TargetAttributes = {A1 = {CreatedOnToolsVersion = 27.1;};};};
			buildConfigurationList = A2; mainGroup = A3; targets = (A1 /* Dokumentum */, A7, A8, C0, );};
		A1 /* Dokumentum */ = {isa = PBXNativeTarget; buildConfigurationList = A4; name = Dokumentum;
			buildPhases = (C2, F0, ); dependencies = (C3, ); packageProductDependencies = (D0, D3, );};
		A2 = {isa = XCConfigurationList; buildConfigurations = (A5, );};
		A3 = {isa = PBXGroup; children = (A6, B0, B1, ); sourceTree = "<group>";};
		A4 = {isa = XCConfigurationList; buildConfigurations = (A9, );};
		A5 = {isa = XCBuildConfiguration; baseConfigurationReference = B2; buildSettings = {
			ENABLE_TESTABILITY = YES; ONLY_ACTIVE_ARCH = YES;}; name = Debug;};
		A6 = {isa = PBXGroup; children = (B2, ); path = Config; sourceTree = "<group>";};
		A7 = {isa = PBXNativeTarget; name = DokumentumTests;};
		A8 = {isa = PBXNativeTarget; name = DokumentumUITests;};
		A9 = {isa = XCBuildConfiguration; buildSettings = {
			"LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]" = "@executable_path/../Frameworks";}; name = Debug;};
		B0 = {isa = PBXFileReference; lastKnownFileType = wrapper; path = Packages/DokumentumKit; sourceTree = "<group>";};
		B1 = {isa = PBXFileReference; lastKnownFileType = wrapper; path = Packages/DokumentumCore; sourceTree = "<group>";};
		B2 = {isa = PBXFileReference; path = Project.xcconfig; sourceTree = "<group>";};
		C0 = {isa = PBXNativeTarget; name = DokumentumShare; buildPhases = (C5, ); packageProductDependencies = (D1, );
			productReference = C1;};
		C1 = {isa = PBXFileReference; path = DokumentumShare.appex; sourceTree = BUILT_PRODUCTS_DIR;};
		C2 = {isa = PBXCopyFilesBuildPhase; dstPath = ""; dstSubfolderSpec = 13; files = (C4, ); name = "Embed Foundation Extensions";};
		C3 = {isa = PBXTargetDependency; platformFilters = (ios, ); target = C0;};
		C4 = {isa = PBXBuildFile; fileRef = C1; platformFilters = (ios, );};
		C5 = {isa = PBXFrameworksBuildPhase; files = (C6, );};
		C6 = {isa = PBXBuildFile; productRef = D2;};
		D0 = {isa = XCSwiftPackageProductDependency; productName = DokumentumCore;};
		D1 = {isa = XCSwiftPackageProductDependency; productName = DokumentumKit;};
		D2 = {isa = XCSwiftPackageProductDependency; productName = DokumentumKit;};
		D3 = {isa = XCSwiftPackageProductDependency; productName = DokumentumKit;};
		F0 = {isa = PBXFrameworksBuildPhase; files = (F1, F2, );};
		F1 = {isa = PBXBuildFile; productRef = D0;};
		F2 = {isa = PBXBuildFile; productRef = D3;};
	};
	rootObject = A0;
}
"""
FIXTURE_XCCONFIG = """// A comment = not a setting
IPHONEOS_DEPLOYMENT_TARGET = 27.0
TARGETED_DEVICE_FAMILY = 1
ENABLE_PREVIEWS = YES
DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = YES
DOKUMENTUM_HARDENED_RUNTIME_DokumentumShare = NO
DOKUMENTUM_HARDENED_RUNTIME_DokumentumTests = NO
DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests = NO
ENABLE_HARDENED_RUNTIME = $(DOKUMENTUM_HARDENED_RUNTIME_$(TARGET_NAME))
CODE_SIGN_STYLE = Automatic
DEVELOPMENT_TEAM = 88GY2V9C2A
DOKUMENTUM_BUNDLE_ID_SUFFIX_Dokumentum =
DOKUMENTUM_BUNDLE_ID_SUFFIX_DokumentumShare = .Share
DOKUMENTUM_BUNDLE_ID_SUFFIX_DokumentumTests = .Tests
DOKUMENTUM_BUNDLE_ID_SUFFIX_DokumentumUITests = .UITests
PRODUCT_BUNDLE_IDENTIFIER = space.pklnx.Dokumentum$(DOKUMENTUM_BUNDLE_ID_SUFFIX_$(TARGET_NAME))
DOKUMENTUM_PLATFORMS_Dokumentum = iphoneos iphonesimulator macosx
DOKUMENTUM_PLATFORMS_DokumentumShare = iphoneos iphonesimulator
DOKUMENTUM_PLATFORMS_DokumentumTests = iphoneos iphonesimulator macosx
DOKUMENTUM_PLATFORMS_DokumentumUITests = iphoneos iphonesimulator macosx
SUPPORTED_PLATFORMS = $(DOKUMENTUM_PLATFORMS_$(TARGET_NAME))
DOKUMENTUM_ENTITLEMENTS_Dokumentum = Config/Dokumentum-iOS.entitlements
DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx*] = Config/Dokumentum-macOS.entitlements
DOKUMENTUM_ENTITLEMENTS_DokumentumShare = Config/DokumentumShare.entitlements
CODE_SIGN_ENTITLEMENTS = $(DOKUMENTUM_ENTITLEMENTS_$(TARGET_NAME))
DOKUMENTUM_INFOPLIST_Dokumentum = Config/Info-iOS.plist
DOKUMENTUM_INFOPLIST_Dokumentum[sdk=macosx*] = Config/Info-macOS.plist
DOKUMENTUM_INFOPLIST_DokumentumShare = Config/DokumentumShare-Info.plist
INFOPLIST_FILE = $(DOKUMENTUM_INFOPLIST_$(TARGET_NAME))
INFOPLIST_KEY_CFBundleDisplayName = Dokumentum
DOKUMENTUM_IOS_APP_SCENES_Dokumentum = YES
INFOPLIST_KEY_UIApplicationSceneManifest_Generation[sdk=iphone*] = $(DOKUMENTUM_IOS_APP_SCENES_$(TARGET_NAME))
INFOPLIST_KEY_UILaunchScreen_Generation[sdk=iphone*] = $(DOKUMENTUM_IOS_APP_SCENES_$(TARGET_NAME))
DOKUMENTUM_APPICON_Dokumentum = AppIcon
ASSETCATALOG_COMPILER_APPICON_NAME = $(DOKUMENTUM_APPICON_$(TARGET_NAME))
DOKUMENTUM_ACCENT_Dokumentum = AccentColor
DOKUMENTUM_ACCENT_DokumentumShare = AccentColor
DOKUMENTUM_ACCENT_Dokumentum[sdk=macosx*] =
ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = $(DOKUMENTUM_ACCENT_$(TARGET_NAME))
#include? "Local.xcconfig"
"""
FIXTURE_UNSIGNED = """// A comment
CODE_SIGN_IDENTITY[sdk=macosx*] = -
DEVELOPMENT_TEAM[sdk=macosx*] =
CODE_SIGN_ENTITLEMENTS[sdk=macosx*] =
"""
FIXTURE_SCHEME = """<Scheme><BuildAction><BuildActionEntries><BuildActionEntry>
<BuildableReference BlueprintIdentifier="A1" BlueprintName="Dokumentum"/>
</BuildActionEntry></BuildActionEntries></BuildAction><TestAction><TestPlans>
<TestPlanReference reference="container:TestPlans/Default.xctestplan" default="YES"/>
<TestPlanReference reference="container:TestPlans/UISmoke.xctestplan"/>
</TestPlans></TestAction></Scheme>
"""


def fixture_plan(*targets):
    return json.dumps({"testTargets": [
        {"target": {"containerPath": container, "identifier": identifier, "name": name}}
        for container, identifier, name in targets]})


def fixture_colour(rgb, appearance=None, space="srgb", alpha="1.000"):
    """One entry of a colour set's "colors", in Xcode's hexadecimal form."""
    entry = {"color": {"color-space": space, "components": {
        "alpha": alpha, "red": f"0x{rgb[0:2]}", "green": f"0x{rgb[2:4]}", "blue": f"0x{rgb[4:6]}"}}, "idiom": "universal"}
    if appearance:
        entry["appearances"] = [{"appearance": "luminosity", "value": appearance}]
    return entry


def fixture_colour_set(*entries):
    return json.dumps({"colors": list(entries), "info": {"author": "xcode", "version": 1}}, indent=2)


# The colour sets as decided (#2, P4).
FIXTURE_COLOUR_SETS = {
    APP_TINT: fixture_colour_set(fixture_colour("484AAA"), fixture_colour("9791F1", "dark")),
    APP_FILL: fixture_colour_set(fixture_colour("484AAA")),
    APP_DESTRUCTIVE: fixture_colour_set(fixture_colour("D70015")),
    SHARE_FILL: fixture_colour_set(fixture_colour("484AAA")),
    APP_DATE_TINT: fixture_colour_set(fixture_colour("484AAA"), fixture_colour("D4D2F9", "dark")),  # #67, option A
}

# The date picker's modifier as the app holds it (#67): the one file that uses the colour.
FIXTURE_DATE_TINT_SWIFT = """import SwiftUI

struct DatePickerTint: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content.tint(Color(.datePickerTint))
        #else
            content
        #endif
    }
}

extension View {
    func datePickerTint() -> some View {
        modifier(DatePickerTint())
    }
}
"""


FIXTURE_DEFAULT_PLAN = fixture_plan(
    ("container:Dokumentum.xcodeproj", "A7", "DokumentumTests"),
    ("container:Packages/DokumentumKit", "DokumentumKitTests", "DokumentumKitTests"),
    ("container:Packages/DokumentumKit", "DokumentumTestSupportTests", "DokumentumTestSupportTests"),
    ("container:Packages/DokumentumCore", "DokumentumCoreTests", "DokumentumCoreTests"))


def write_fixture(root):
    files = {
        PROJECT: FIXTURE_PROJECT,
        XCCONFIG: FIXTURE_XCCONFIG,
        UNSIGNED_XCCONFIG: FIXTURE_UNSIGNED,
        SCHEME: FIXTURE_SCHEME,
        f"{SHARE_FOLDER}/ShareViewController.swift": "import UIKit\n",
        DATE_TINT_FILE: FIXTURE_DATE_TINT_SWIFT,
        "TestPlans/Default.xctestplan": FIXTURE_DEFAULT_PLAN,
        "TestPlans/UISmoke.xctestplan": fixture_plan(("container:Dokumentum.xcodeproj", "A8", "DokumentumUITests")),
        XCODE_VERSION: "27.1\n",
        "Packages/DokumentumKit/Tests/DokumentumKitTests/.gitkeep": "",
        "Packages/DokumentumKit/Tests/DokumentumTestSupportTests/.gitkeep": "",
        "Packages/DokumentumCore/Tests/DokumentumCoreTests/.gitkeep": "",
    }
    files.update({script: "#!/bin/bash\n" for script in CI_SCRIPTS})
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    for script in CI_SCRIPTS:
        os.chmod(root / script, 0o755)
    for name, content in ENTITLEMENTS.items():
        (root / name).write_bytes(plistlib.dumps(content))
    (root / IOS_APP_INFO).write_bytes(plistlib.dumps(IOS_APP_INFO_FIXTURE))
    (root / SHARE_INFO).write_bytes(plistlib.dumps(SHARE_INFO_CONTENT))
    (root / INFOPLIST_CATALOG).parent.mkdir(parents=True, exist_ok=True)
    (root / INFOPLIST_CATALOG).write_text(json.dumps({"strings": {CAMERA_USAGE_KEY: {"localizations": {"en": {
        "stringUnit": {"state": "translated", "value": IOS_APP_INFO_FIXTURE[CAMERA_USAGE_KEY]}}}}}}), encoding="utf-8")
    (root / MAC_APP_INFO).write_bytes(plistlib.dumps(MAC_APP_INFO_CONTENT))
    # The real icon.json, layers and brand files: their hashes and values are pinned, so the fixture cannot make up its
    # own (and "the fixture is fine" proves that the repository's own files pass).
    repository = pathlib.Path(__file__).resolve().parent.parent
    (root / APP_ICON_ASSETS).mkdir(parents=True)
    (root / APP_ICON_JSON).write_bytes((repository / APP_ICON_JSON).read_bytes())
    for name in ICON_LAYERS:
        (root / APP_ICON_ASSETS / name).write_bytes((repository / APP_ICON_ASSETS / name).read_bytes())
    (root / BRAND_FOLDER).mkdir(parents=True)
    for name in [BRAND_README, *BRAND_FILES]:
        (root / BRAND_FOLDER / name).write_bytes((repository / BRAND_FOLDER / name).read_bytes())
    for name, text in FIXTURE_COLOUR_SETS.items():
        (root / name).mkdir(parents=True)
        (root / name / "Contents.json").write_text(text, encoding="utf-8")


# The self-test's Info.plist: the reviewed content plus a camera text (its value is the maintainer's, not pinned).
IOS_APP_INFO_FIXTURE = {**IOS_APP_INFO_CONTENT, CAMERA_USAGE_KEY: "Dokumentum uses the camera."}


def self_test_post_clone():
    """The real ci_post_clone.sh under Xcode Cloud's variables, with stand-ins for xcodebuild and sw_vers."""
    script = pathlib.Path(__file__).resolve().parent.parent / CI_SCRIPTS[0]
    copied, error, left = "copied Config/Unsigned.xcconfig", "error: ", "left Config/ alone"
    cases = [
        ("the workflow PR", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "PR"}, False, 0, copied, True),
        ("the workflow Main", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "Main"}, False, 0, copied, True),
        ("the workflow main", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "main"}, False, 0, copied, True),
        ("the workflow Nightly", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "Nightly"}, False, 0, copied, True),
        ("the workflow Release", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "Release"}, False, 0, copied, True),
        ("an archive workflow", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "Archive"}, False, 0, left, False),
        ("a similar name", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "PR-Release"}, False, 0, left, False),
        ("another similar name", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "Nightly-Archive"}, False, 0, left, False),
        ("no workflow under Xcode Cloud", {"CI_XCODE_CLOUD": "TRUE"}, False, 1, "CI_WORKFLOW is not set", False),
        ("outside Xcode Cloud", {}, False, 0, left, False),
        ("a Local.xcconfig already there", {"CI_XCODE_CLOUD": "TRUE", "CI_WORKFLOW": "PR"}, True, 1, error, True),
    ]
    for description, variables, local_exists, code, output, local_afterwards in cases:
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            tools = root / "tools"
            tools.mkdir()
            (tools / "xcodebuild").write_text(
                '#!/bin/sh\ncase "$1" in\n-version) echo "Xcode 27.1";;\n'
                '*) echo "-sdk iphoneos27.1"; echo "-sdk iphonesimulator27.1"; echo "-sdk macosx27.0";;\nesac\n')
            (tools / "sw_vers").write_text("#!/bin/sh\nexit 0\n")
            os.chmod(tools / "xcodebuild", 0o755)
            os.chmod(tools / "sw_vers", 0o755)
            (root / "Config").mkdir()
            (root / XCODE_VERSION).write_text("27.1\n")
            (root / XCCONFIG).write_text("IPHONEOS_DEPLOYMENT_TARGET = 27.0\nMACOSX_DEPLOYMENT_TARGET = 27.0\n")
            (root / UNSIGNED_XCCONFIG).write_text(FIXTURE_UNSIGNED)
            if local_exists:
                (root / LOCAL_XCCONFIG).write_text("// personal\n")
            environment = {key: value for key, value in os.environ.items() if not key.startswith("CI_")}
            environment.update(variables, CI_PRIMARY_REPOSITORY_PATH=str(root),
                               PATH=f"{tools}{os.pathsep}{os.environ['PATH']}")
            result = subprocess.run(["bash", str(script)], env=environment, capture_output=True, text=True)
            combined = result.stdout + result.stderr
            assert result.returncode == code, f"{description}: exit {result.returncode}, expected {code}: {combined}"
            assert output in combined, f"{description}: expected {output!r} in {combined}"
            local = root / LOCAL_XCCONFIG
            assert local.exists() == local_afterwards, f"{description}: Local.xcconfig exists: {local.exists()}"
            if local_afterwards and not local_exists:
                assert local.read_text() == FIXTURE_UNSIGNED, f"{description}: not a copy of the unsigned file"
    return len(cases)


def self_test():
    def edit(name, old, new):
        def apply(root):
            path = root / name
            text = path.read_text(encoding="utf-8")
            assert old in text, f"the fixture has no {old!r}"
            path.write_text(text.replace(old, new), encoding="utf-8")
        return apply

    def in_target(line):
        return edit(PROJECT, '"LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]"', f'{line} = x;\n\t\t\t"LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]"')

    def in_project(line):
        return edit(PROJECT, "ONLY_ACTIVE_ARCH = YES;", f"ONLY_ACTIVE_ARCH = YES; {line} = x;")

    def in_xcconfig(line):
        return edit(XCCONFIG, "ENABLE_PREVIEWS = YES", f"ENABLE_PREVIEWS = YES\n{line}")

    def in_xcconfig_last(line):
        return edit(XCCONFIG, '#include? "Local.xcconfig"', f'{line}\n#include? "Local.xcconfig"')

    def in_subfolder(root):
        (root / SHARE_FOLDER / "Sub").mkdir()
        (root / SHARE_FOLDER / "Sub" / "Store.swift").write_text("import SwiftData\n", encoding="utf-8")

    def committed_local(root):
        (root / LOCAL_XCCONFIG).write_text("// committed\n")
        for arguments in (["init", "-q"], ["add", "-f", LOCAL_XCCONFIG]):
            subprocess.run(["git", "-C", str(root), *arguments], check=True, capture_output=True)

    def set_entitlement(name, key, value):
        def apply(root):
            content = plistlib.loads((root / name).read_bytes())
            content[key] = value
            (root / name).write_bytes(plistlib.dumps(content))
        return apply

    def replace_entitlement(name, key, new_key):
        def apply(root):
            content = plistlib.loads((root / name).read_bytes())
            value = content.pop(key)
            if new_key:
                content[new_key] = value
            (root / name).write_bytes(plistlib.dumps(content))
        return apply

    def write(name, text):
        return lambda root: (root / name).write_text(text, encoding="utf-8")

    def write_deep(name, text):
        def apply(root):
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(text, encoding="utf-8")
        return apply

    def remove(name):
        return lambda root: (root / name).unlink()

    def not_executable(name):
        return lambda root: os.chmod(root / name, 0o644)

    def write_bytes(name, data):
        def apply(root):
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_bytes(data)
        return apply

    def in_git(*names):
        """A repository of the fixture's files; `names` are left untracked."""
        def apply(root):
            subprocess.run(["git", "-C", str(root), "init", "-q"], check=True, capture_output=True)
            subprocess.run(["git", "-C", str(root), "add", "-A", "--", ".", *[f":!{name}" for name in names]],
                           check=True, capture_output=True)
        return apply

    def then(*steps):
        def apply(root):
            for step in steps:
                step(root)
        return apply

    def colour_set(name, *entries):
        return write(f"{name}/Contents.json", fixture_colour_set(*entries))

    def colour(rgb, appearance=None, **options):
        return fixture_colour(rgb, appearance, **options)

    def layer(name):
        return f"{APP_ICON_ASSETS}/{name}"

    def edit_icon(change):
        """Edit icon.json: load it, let `change` mutate the document, dump it again."""
        def apply(root):
            path = root / APP_ICON_JSON
            document = json.loads(path.read_text(encoding="utf-8"))
            change(document)
            path.write_text(json.dumps(document, indent=2, sort_keys=True, separators=(",", " : ")) + "\n", encoding="utf-8")
        return apply

    def layer_entry(document, name):
        return next(entry for entry in document["groups"][0]["layers"] if entry["name"] == name)

    def brand(name):
        return f"{BRAND_FOLDER}/{name}"

    def view(body, name="V"):
        """A Swift file of the fixture's app folder with `body` as the view's code."""
        return write_deep(f"Dokumentum/Features/{name}.swift", "struct V: View {\n    var body: some View {\n"
                          + "".join(f"        {line}\n" for line in body) + "    }\n}\n")

    def share_view(body):
        return write(f"{SHARE_FOLDER}/ShareViewController.swift", "import UIKit\n" + "".join(f"{line}\n" for line in body))

    fill = ".tint(Color(.accentFill))"
    prominent = ["Button(\"x\") {}", "    .buttonStyle(.borderedProminent)"]
    default_button = ["Button(\"Done\", action: close)", "    .keyboardShortcut(.defaultAction)"]
    confirmation = ["ToolbarItem(placement: .confirmationAction) {", "    Button(\"Save\", action: save)",
                    "        .disabled(!ok)"]
    no_fill = "a prominent button without .tint(Color(.accentFill))"
    no_default_fill = "a default or confirmation button that reaches the Mac without"
    picker = ["DatePicker(\"Date\", selection: $d, displayedComponents: .date)"]
    no_date_tint = "a DatePicker without .datePickerTint()"
    only_modifier = "the modifier `.datePickerTint()` is the only form"
    only_pins = "only the pins"  # no contrast problem: the colour passes 4.5:1, and only ACCENT_PINS (#67) objects

    front = "dokumentum-icon-layer-front.svg"
    back = "dokumentum-icon-layer-back.svg"
    fold = "dokumentum-icon-layer-fold.svg"
    lines = "dokumentum-icon-layer-lines.svg"
    png = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\4\0\0\0\4\0\x08\x06\0\0\0"
    fractions = {"color": {"color-space": "srgb", "components": {
        "alpha": "1.000", "red": "0.412", "green": "0.161", "blue": "0.769"}}, "idiom": "universal"}
    integers = {"appearances": [{"appearance": "luminosity", "value": "dark"}], "color": {"color-space": "srgb",
                "components": {"alpha": "1.000", "red": "190", "green": "149", "blue": "255"}}, "idiom": "universal"}
    high_contrast = {"appearances": [{"appearance": "contrast", "value": "high"}], **fixture_colour("4F2196")}

    cases = [
        ("the fixture is fine", lambda root: None, None),
        ("target IPHONEOS_DEPLOYMENT_TARGET", in_target("IPHONEOS_DEPLOYMENT_TARGET"), "sets IPHONEOS_DEPLOYMENT_TARGET"),
        ("target MACOSX_DEPLOYMENT_TARGET", in_target("MACOSX_DEPLOYMENT_TARGET"), "sets MACOSX_DEPLOYMENT_TARGET"),
        ("target SWIFT_VERSION", in_target("SWIFT_VERSION"), "sets SWIFT_VERSION"),
        ("target bundle identifier", in_target("PRODUCT_BUNDLE_IDENTIFIER"), "sets PRODUCT_BUNDLE_IDENTIFIER"),
        ("target team", in_target("DEVELOPMENT_TEAM"), "sets DEVELOPMENT_TEAM"),
        ("target entitlements", in_target("CODE_SIGN_ENTITLEMENTS"), "sets CODE_SIGN_ENTITLEMENTS"),
        ("target entitlements with a condition", in_target('"CODE_SIGN_ENTITLEMENTS[sdk=macosx*]"'),
         "sets CODE_SIGN_ENTITLEMENTS[sdk=macosx*]"),
        ("target key from the xcconfig", in_target("TARGETED_DEVICE_FAMILY"), "sets TARGETED_DEVICE_FAMILY"),
        ("project key from the xcconfig", in_project("TARGETED_DEVICE_FAMILY"), "sets TARGETED_DEVICE_FAMILY"),
        ("project deployment target", in_project("IPHONEOS_DEPLOYMENT_TARGET"), "sets IPHONEOS_DEPLOYMENT_TARGET"),
        ("target's own base configuration", edit(PROJECT, "A9 = {isa = XCBuildConfiguration;",
                                                 "A9 = {isa = XCBuildConfiguration; baseConfigurationReference = B2;"),
         "has its own base configuration"),
        ("no base configuration", edit(PROJECT, "baseConfigurationReference = B2;", ""), "base configuration must be"),
        ("another base configuration", edit(PROJECT, "path = Project.xcconfig", "path = Other.xcconfig"),
         "base configuration must be"),
        ("team in the target attributes", edit(PROJECT, "CreatedOnToolsVersion = 27.1;", "DevelopmentTeam = X;"),
         "DevelopmentTeam"),
        ("project cannot be parsed", edit(PROJECT, "rootObject = A0;", "rootObject = ;"), "cannot be parsed"),
        ("project cut off", edit(PROJECT, "\t};\n\trootObject = A0;\n}\n", ""), "cannot be parsed"),
        ("project file missing", remove(PROJECT), "is missing"),
        ("xcconfig missing", remove(XCCONFIG), "is missing"),
        ("the singular filter form is fine too", edit(PROJECT, "platformFilters = (ios, );", "platformFilter = ios;"), None),
        ("one filter in each form is fine", edit(PROJECT, "fileRef = C1; platformFilters = (ios, );",
                                                 "fileRef = C1; platformFilter = ios;"), None),
        ("entitlements file missing", edit(XCCONFIG, "DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx*] = Config/Dokumentum-macOS.entitlements",
                                           "DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx*] = Config/None.entitlements"),
         "which does not exist"),
        # Target mapping.
        ("literal entitlements give every target the app's", edit(XCCONFIG, "$(DOKUMENTUM_ENTITLEMENTS_$(TARGET_NAME))",
                                                                  "Config/Dokumentum-iOS.entitlements"),
         "target DokumentumShare: CODE_SIGN_ENTITLEMENTS resolves to 'Config/Dokumentum-iOS.entitlements'"),
        ("literal entitlements reach the test targets", edit(XCCONFIG, "$(DOKUMENTUM_ENTITLEMENTS_$(TARGET_NAME))",
                                                             "Config/Dokumentum-iOS.entitlements"),
         "target DokumentumTests: CODE_SIGN_ENTITLEMENTS resolves to"),
        ("the extension gets the app's entitlements", edit(XCCONFIG, "DokumentumShare = Config/DokumentumShare.entitlements",
                                                           "DokumentumShare = Config/Dokumentum-iOS.entitlements"),
         "target DokumentumShare: CODE_SIGN_ENTITLEMENTS"),
        ("the extension has no entitlements", edit(XCCONFIG, "DOKUMENTUM_ENTITLEMENTS_DokumentumShare = Config/DokumentumShare.entitlements\n", ""),
         "target DokumentumShare: CODE_SIGN_ENTITLEMENTS resolves to ''"),
        ("the Mac app gets the iOS entitlements", edit(XCCONFIG, "[sdk=macosx*] = Config/Dokumentum-macOS.entitlements",
                                                       "[sdk=macosx*] = Config/Dokumentum-iOS.entitlements"),
         "resolves to 'Config/Dokumentum-iOS.entitlements' on macosx"),
        ("a test target gets entitlements", in_xcconfig("DOKUMENTUM_ENTITLEMENTS_DokumentumTests = Config/DokumentumShare.entitlements"),
         "target DokumentumTests: CODE_SIGN_ENTITLEMENTS"),
        ("entitlements for a configuration only", edit(
            XCCONFIG, "CODE_SIGN_ENTITLEMENTS = $(DOKUMENTUM",
            "DOKUMENTUM_ENTITLEMENTS_Dokumentum[config=Release] = Config/DokumentumShare.entitlements\nCODE_SIGN_ENTITLEMENTS = $(DOKUMENTUM"),
         "target Dokumentum: CODE_SIGN_ENTITLEMENTS"),
        ("the extension has no bundle ID suffix", edit(XCCONFIG, "DOKUMENTUM_BUNDLE_ID_SUFFIX_DokumentumShare = .Share\n", ""),
         "target DokumentumShare: PRODUCT_BUNDLE_IDENTIFIER resolves to 'space.pklnx.Dokumentum'"),
        ("another bundle identifier", edit(XCCONFIG, "space.pklnx.Dokumentum$(", "space.pklnx.Other$("),
         "PRODUCT_BUNDLE_IDENTIFIER resolves to"),
        ("the extension on macOS", edit(XCCONFIG, "DOKUMENTUM_PLATFORMS_DokumentumShare = iphoneos iphonesimulator",
                                        "DOKUMENTUM_PLATFORMS_DokumentumShare = iphoneos iphonesimulator macosx"),
         "target DokumentumShare: SUPPORTED_PLATFORMS"),
        ("a target without a platform variable", edit(XCCONFIG, "DOKUMENTUM_PLATFORMS_DokumentumTests = iphoneos iphonesimulator macosx\n", ""),
         "target DokumentumTests: SUPPORTED_PLATFORMS"),
        ("platforms through :default=", edit(XCCONFIG, "$(DOKUMENTUM_PLATFORMS_$(TARGET_NAME))",
                                             "$(DOKUMENTUM_PLATFORMS_$(TARGET_NAME):default=iphoneos iphonesimulator macosx)"),
         "uses :default="),
        ("the app's Info.plist reaches macOS", edit(XCCONFIG, "DOKUMENTUM_INFOPLIST_Dokumentum[sdk=macosx*] = Config/Info-macOS.plist\n", ""),
         "target Dokumentum: INFOPLIST_FILE resolves to 'Config/Info-iOS.plist' on macosx"),
        ("the app has no Info.plist", edit(XCCONFIG, "DOKUMENTUM_INFOPLIST_Dokumentum = Config/Info-iOS.plist\n", ""),
         "target Dokumentum: INFOPLIST_FILE resolves to '' on iphoneos"),
        ("literal Info.plist", edit(XCCONFIG, "$(DOKUMENTUM_INFOPLIST_$(TARGET_NAME))", "Config/Info-iOS.plist"),
         "target DokumentumShare: INFOPLIST_FILE"),
        ("an unconditional line after the condition wins", edit(
            XCCONFIG, "INFOPLIST_FILE = $(DOKUMENTUM_INFOPLIST_$(TARGET_NAME))",
            "DOKUMENTUM_INFOPLIST_Dokumentum = Config/Info-iOS.plist\nINFOPLIST_FILE = $(DOKUMENTUM_INFOPLIST_$(TARGET_NAME))"),
         "resolves to 'Config/Info-iOS.plist' on macosx"),
        ("the camera text missing", replace_entitlement(IOS_APP_INFO, CAMERA_USAGE_KEY, None),
         "NSCameraUsageDescription must hold the camera's usage text, found None"),
        ("the camera text empty", set_entitlement(IOS_APP_INFO, CAMERA_USAGE_KEY, " "),
         "NSCameraUsageDescription must hold the camera's usage text, found ' '"),
        ("the catalog's English camera text differs",
         edit(INFOPLIST_CATALOG, "Dokumentum uses the camera.", "Dokumentum uses the camera!"),
         "the English NSCameraUsageDescription text 'Dokumentum uses the camera!' differs"),
        ("the catalog has no English camera text", write(INFOPLIST_CATALOG, "{}"),
         "NSCameraUsageDescription has no English text"),
        ("the camera text as a setting for every target", in_xcconfig(f"{CAMERA_USAGE_SETTING}[sdk=iphone*] = Camera."),
         "uses INFOPLIST_KEY_NSCameraUsageDescription"),
        ("the camera text on a target", in_target(f'"{CAMERA_USAGE_SETTING}[sdk=iphone*]"'),
         "sets INFOPLIST_KEY_NSCameraUsageDescription"),
        ("a self-referring setting", edit(XCCONFIG, "DOKUMENTUM_BUNDLE_ID_SUFFIX_Dokumentum =\n",
                                          "DOKUMENTUM_BUNDLE_ID_SUFFIX_Dokumentum = $(DOKUMENTUM_BUNDLE_ID_SUFFIX_Dokumentum)\n"),
         "refers to itself"),
        ("a self-referring identity", in_xcconfig("CODE_SIGN_IDENTITY = $(CODE_SIGN_IDENTITY)"), "refers to itself"),
        ("a target without a row", edit(PROJECT, "C0 = {isa = PBXNativeTarget; name = DokumentumShare;",
                                        "C0 = {isa = PBXNativeTarget; name = DokumentumOther;"),
         "DokumentumOther has no row in TARGETS"),
        ("the extension target is gone", edit(PROJECT, "A7, A8, C0, )", "A7, A8, )"), "target DokumentumShare is missing"),
        # Platform filters and embedding.
        ("dependency without a filter", edit(PROJECT, "isa = PBXTargetDependency; platformFilters = (ios, );", "isa = PBXTargetDependency;"),
         "its dependency on DokumentumShare must be filtered to ios"),
        ("embed without a filter", edit(PROJECT, "fileRef = C1; platformFilters = (ios, );", "fileRef = C1;"),
         "the embedded DokumentumShare must be filtered to ios"),
        ("dependency with another filter", edit(PROJECT, "isa = PBXTargetDependency; platformFilters = (ios, );",
                                                "isa = PBXTargetDependency; platformFilter = macos;"),
         "must be filtered to ios"),
        ("embed for two platforms", edit(PROJECT, "fileRef = C1; platformFilters = (ios, );",
                                         "fileRef = C1; platformFilters = (ios, macos, );"),
         "must be filtered to ios"),
        ("both forms that disagree", edit(PROJECT, "fileRef = C1; platformFilters = (ios, );",
                                          "fileRef = C1; platformFilter = macos; platformFilters = (ios, );"),
         "must be filtered to ios"),
        ("no dependency on the extension", edit(PROJECT, "dependencies = (C3, );", "dependencies = ();"),
         "needs one dependency on DokumentumShare"),
        ("the extension not embedded", edit(PROJECT, "files = (C4, );", "files = ();"), "needs to embed DokumentumShare once"),
        ("the extension links DokumentumCore instead", edit(PROJECT, "packageProductDependencies = (D1, );",
                                                            "packageProductDependencies = (D0, );"),
         "must link exactly the package products ['DokumentumKit'], found ['DokumentumCore']"),
        ("the extension links DokumentumCore too", edit(PROJECT, "packageProductDependencies = (D1, );",
                                                        "packageProductDependencies = (D1, D0, );"),
         "found ['DokumentumCore', 'DokumentumKit']"),
        ("the extension links no package", edit(PROJECT, "packageProductDependencies = (D1, );", ""),
         "must link exactly the package products ['DokumentumKit'], found []"),
        # Signing.
        ("target identity", in_target("CODE_SIGN_IDENTITY"), "sets CODE_SIGN_IDENTITY"),
        ("target identity with a condition", in_target('"CODE_SIGN_IDENTITY[sdk=macosx*]"'), "sets CODE_SIGN_IDENTITY[sdk=macosx*]"),
        ("project identity", in_project("CODE_SIGN_IDENTITY"), "sets CODE_SIGN_IDENTITY"),
        ("target CODE_SIGNING_ALLOWED", in_target("CODE_SIGNING_ALLOWED"), "sets CODE_SIGNING_ALLOWED"),
        ("project CODE_SIGNING_ALLOWED", in_project("CODE_SIGNING_ALLOWED"), "sets CODE_SIGNING_ALLOWED"),
        ("xcconfig CODE_SIGNING_ALLOWED", in_xcconfig("CODE_SIGNING_ALLOWED = NO"), "sets CODE_SIGNING_ALLOWED"),
        ("ad hoc next to a team", in_xcconfig("CODE_SIGN_IDENTITY = -"), "next to a team"),
        ("ad hoc on macOS next to a team", in_xcconfig("CODE_SIGN_IDENTITY[sdk=macosx*] = -"), "next to a team"),
        ("ad hoc in quotes", in_xcconfig('CODE_SIGN_IDENTITY = "-"'), "next to a team"),
        ("ad hoc with a comment", in_xcconfig("CODE_SIGN_IDENTITY = - // for now"), "next to a team"),
        ("ad hoc through a variable", in_xcconfig("MY_IDENTITY = -\nCODE_SIGN_IDENTITY = $(MY_IDENTITY)"), "next to a team"),
        ("a real identity next to the team is fine", in_xcconfig("CODE_SIGN_IDENTITY = Apple Development"), None),
        ("no team", edit(XCCONFIG, "DEVELOPMENT_TEAM = 88GY2V9C2A", "DEVELOPMENT_TEAM ="), "must be one line with the team"),
        ("another team", edit(XCCONFIG, "DEVELOPMENT_TEAM = 88GY2V9C2A", "DEVELOPMENT_TEAM = AAAAAAAAAA"), "must be one line with the team"),
        ("the team cleared on macOS", in_xcconfig("DEVELOPMENT_TEAM[sdk=macosx*] ="), "must be one line with the team"),
        ("manual signing", edit(XCCONFIG, "CODE_SIGN_STYLE = Automatic", "CODE_SIGN_STYLE = Manual"), "CODE_SIGN_STYLE must be"),
        ("provisioning style in the target attributes", edit(PROJECT, "CreatedOnToolsVersion = 27.1;", "ProvisioningStyle = Manual;"),
         "ProvisioningStyle"),
        # Includes.
        ("xcconfig includes the unsigned file", edit(XCCONFIG, '#include? "Local.xcconfig"', '#include "Unsigned.xcconfig"'),
         '#include "Unsigned.xcconfig"; the only include allowed'),
        ("xcconfig includes the unsigned file, optionally", in_xcconfig('#include? "Unsigned.xcconfig"'), "the only include allowed"),
        ("xcconfig requires Local.xcconfig", edit(XCCONFIG, '#include? "Local.xcconfig"', '#include "Local.xcconfig"'),
         "the only include allowed"),
        # Capability settings.
        # Hardened runtime (#2, P1): the app only, per target.
        ("hardened runtime project-wide YES", edit(XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}",
                                                   "ENABLE_HARDENED_RUNTIME = YES"),
         "sets ENABLE_HARDENED_RUNTIME = YES; hardened runtime is set per target"),
        ("hardened runtime project-wide NO", edit(XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}",
                                                  "ENABLE_HARDENED_RUNTIME = NO"),
         "sets ENABLE_HARDENED_RUNTIME = NO; hardened runtime is set per target"),
        ("hardened runtime project-wide NO: the app is not hardened", edit(
            XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}", "ENABLE_HARDENED_RUNTIME = NO"),
         "target Dokumentum: ENABLE_HARDENED_RUNTIME resolves to 'NO' on macosx, expected 'YES'"),
        ("hardened runtime project-wide YES: the UI tests are hardened", edit(
            XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}", "ENABLE_HARDENED_RUNTIME = YES"),
         "target DokumentumUITests: ENABLE_HARDENED_RUNTIME resolves to 'YES' on macosx, expected 'NO'"),
        ("hardened runtime with a condition", edit(XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}",
                                                   f"ENABLE_HARDENED_RUNTIME[sdk=macosx*] = {HARDENED_RUNTIME_FORM}"),
         "ENABLE_HARDENED_RUNTIME[sdk=macosx*] = $(DOKUMENTUM_HARDENED_RUNTIME_$(TARGET_NAME)); hardened runtime"),
        ("hardened runtime per target plus a conditioned line", in_xcconfig_last("ENABLE_HARDENED_RUNTIME[sdk=macosx*] = YES"),
         "sets ENABLE_HARDENED_RUNTIME[sdk=macosx*] = YES; hardened runtime"),
        ("hardened runtime missing", edit(XCCONFIG, f"ENABLE_HARDENED_RUNTIME = {HARDENED_RUNTIME_FORM}\n", ""),
         "target Dokumentum: ENABLE_HARDENED_RUNTIME resolves to '' on macosx, expected 'YES'"),
        ("the UI tests hardened", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests = NO",
                                       "DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests = YES"),
         "target DokumentumUITests: ENABLE_HARDENED_RUNTIME resolves to 'YES' on macosx, expected 'NO'"),
        ("the unit tests hardened", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_DokumentumTests = NO",
                                         "DOKUMENTUM_HARDENED_RUNTIME_DokumentumTests = YES"),
         "target DokumentumTests: ENABLE_HARDENED_RUNTIME resolves to 'YES'"),
        ("the extension hardened", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_DokumentumShare = NO",
                                        "DOKUMENTUM_HARDENED_RUNTIME_DokumentumShare = YES"),
         "target DokumentumShare: ENABLE_HARDENED_RUNTIME resolves to 'YES' on iphoneos, expected 'NO'"),
        ("the app not hardened", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = YES",
                                      "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = NO"),
         "target Dokumentum: ENABLE_HARDENED_RUNTIME resolves to 'NO'"),
        ("the app's variable missing", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = YES\n", ""),
         "target Dokumentum: ENABLE_HARDENED_RUNTIME resolves to ''"),
        ("a target's variable with a condition", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = YES",
                                                      "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum[sdk=macosx*] = YES"),
         "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum[sdk=macosx*] = YES; a target's hardened runtime is one unconditioned"),
        ("a target's variable through another variable", edit(XCCONFIG, "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = YES",
                                                               "MY_RUNTIME = YES\nDOKUMENTUM_HARDENED_RUNTIME_Dokumentum = $(MY_RUNTIME)"),
         "DOKUMENTUM_HARDENED_RUNTIME_Dokumentum = $(MY_RUNTIME); a target's hardened runtime"),
        ("the UI tests hardened later in the file", in_xcconfig_last("DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests = YES"),
         "target DokumentumUITests: ENABLE_HARDENED_RUNTIME resolves to 'YES'"),
        ("a runtime exception", in_xcconfig("RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION = YES"),
         "sets RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION = YES, which injects"),
        # The app-only Info.plist keys (#2, part 1).
        ("the scene manifest for every target", edit(
            XCCONFIG, "_Generation[sdk=iphone*] = $(DOKUMENTUM_IOS_APP_SCENES_$(TARGET_NAME))\nINFOPLIST_KEY_UILaunch",
            "_Generation[sdk=iphone*] = YES\nINFOPLIST_KEY_UILaunch"),
         "target DokumentumShare: INFOPLIST_KEY_UIApplicationSceneManifest_Generation resolves to 'YES' on iphoneos, expected ''"),
        ("the launch screen for every target", edit(
            XCCONFIG, "INFOPLIST_KEY_UILaunchScreen_Generation[sdk=iphone*] = $(DOKUMENTUM_IOS_APP_SCENES_$(TARGET_NAME))",
            "INFOPLIST_KEY_UILaunchScreen_Generation[sdk=iphone*] = YES"),
         "target DokumentumTests: INFOPLIST_KEY_UILaunchScreen_Generation resolves to 'YES'"),
        ("no scene manifest in the app", edit(XCCONFIG, "DOKUMENTUM_IOS_APP_SCENES_Dokumentum = YES\n", ""),
         "target Dokumentum: INFOPLIST_KEY_UIApplicationSceneManifest_Generation resolves to '' on iphoneos, expected 'YES'"),
        ("the scene manifest on macOS", in_xcconfig_last(
            "INFOPLIST_KEY_UIApplicationSceneManifest_Generation[sdk=macosx*] = $(DOKUMENTUM_IOS_APP_SCENES_$(TARGET_NAME))"),
         "target Dokumentum: INFOPLIST_KEY_UIApplicationSceneManifest_Generation resolves to 'YES' on macosx"),
        # The allow-list of INFOPLIST_KEY_ settings (review B-N2 on pklnx/dokumentum-legacy#189).
        ("iPad orientations as a setting", in_xcconfig_last(
            "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = UIInterfaceOrientationPortrait"),
         "sets INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad, which is not in XCCONFIG_INFOPLIST_SETTINGS"),
        ("the status bar style as a setting", in_xcconfig_last("INFOPLIST_KEY_UIStatusBarStyle = UIStatusBarStyleDefault"),
         "sets INFOPLIST_KEY_UIStatusBarStyle, which is not in XCCONFIG_INFOPLIST_SETTINGS"),
        ("a conditioned unknown key", in_xcconfig_last("INFOPLIST_KEY_UIStatusBarStyle[sdk=iphone*] = UIStatusBarStyleDefault"),
         "sets INFOPLIST_KEY_UIStatusBarStyle, which is not in XCCONFIG_INFOPLIST_SETTINGS"),
        ("an unknown key through a variable", in_xcconfig_last(
            "DOKUMENTUM_STYLE_Dokumentum = UIStatusBarStyleDefault\nINFOPLIST_KEY_UIStatusBarStyle = $(DOKUMENTUM_STYLE_$(TARGET_NAME))"),
         "sets INFOPLIST_KEY_UIStatusBarStyle, which is not in XCCONFIG_INFOPLIST_SETTINGS"),
        ("an unknown key on a target", in_target("INFOPLIST_KEY_UIStatusBarStyle"),
         "sets INFOPLIST_KEY_UIStatusBarStyle; Info.plist keys come from"),
        ("an unknown key on the project", in_project('"INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad[sdk=iphone*]"'),
         "sets INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad[sdk=iphone*]; Info.plist keys come from"),
        ("the display name on a target", in_target("INFOPLIST_KEY_CFBundleDisplayName"),
         "sets INFOPLIST_KEY_CFBundleDisplayName, which belongs into"),
        ("export compliance as a setting", in_xcconfig("INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO"),
         "uses INFOPLIST_KEY_ITSAppUsesNonExemptEncryption, which puts the key into every target's Info.plist"),
        ("export compliance through a variable", in_xcconfig(
            "DOKUMENTUM_ENCRYPTION_Dokumentum = NO\nINFOPLIST_KEY_ITSAppUsesNonExemptEncryption = $(DOKUMENTUM_ENCRYPTION_$(TARGET_NAME))"),
         "uses INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"),
        ("the category as a setting", in_xcconfig("INFOPLIST_KEY_LSApplicationCategoryType = public.app-category.productivity"),
         "uses INFOPLIST_KEY_LSApplicationCategoryType"),
        ("the orientations as an iPhone setting", in_xcconfig(
            "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone[sdk=iphone*] = UIInterfaceOrientationPortrait"),
         "uses INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone"),
        ("the orientations as a setting", in_xcconfig("INFOPLIST_KEY_UISupportedInterfaceOrientations = UIInterfaceOrientationPortrait"),
         "uses INFOPLIST_KEY_UISupportedInterfaceOrientations,"),
        ("the category on a target", in_target("INFOPLIST_KEY_LSApplicationCategoryType"),
         "sets INFOPLIST_KEY_LSApplicationCategoryType, which belongs into"),
        ("export compliance on the project", in_project("INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"),
         "sets INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"),
        ("encryption declared on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "ITSAppUsesNonExemptEncryption": True}).decode()),
         "must hold exactly the reviewed background modes"),
        ("export compliance as a number on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "ITSAppUsesNonExemptEncryption": 0}).decode()),
         "must hold exactly the reviewed background modes"),
        ("no export compliance on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {k: v for k, v in IOS_APP_INFO_FIXTURE.items() if k != "ITSAppUsesNonExemptEncryption"}).decode()),
         "must hold exactly the reviewed background modes"),
        ("another category on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "LSApplicationCategoryType": "public.app-category.business"}).decode()),
         "must hold exactly the reviewed background modes"),
        ("portrait only on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "UISupportedInterfaceOrientations~iphone": ["UIInterfaceOrientationPortrait"]}).decode()),
         "must hold exactly the reviewed background modes"),
        ("the Mac file is gone", remove(MAC_APP_INFO), f"{MAC_APP_INFO} is missing"),
        ("the Mac app without a file", edit(XCCONFIG, "DOKUMENTUM_INFOPLIST_Dokumentum[sdk=macosx*] = Config/Info-macOS.plist",
                                            "DOKUMENTUM_INFOPLIST_Dokumentum[sdk=macosx*] ="),
         "target Dokumentum: INFOPLIST_FILE resolves to '' on macosx, expected 'Config/Info-macOS.plist'"),
        ("encryption declared on the Mac", write(MAC_APP_INFO, plistlib.dumps(
            {**MAC_APP_INFO_CONTENT, "ITSAppUsesNonExemptEncryption": True}).decode()),
         f"{MAC_APP_INFO}: must hold exactly the App Store keys"),
        ("export compliance as a number on the Mac", write(MAC_APP_INFO, plistlib.dumps(
            {**MAC_APP_INFO_CONTENT, "ITSAppUsesNonExemptEncryption": 0}).decode()),
         f"{MAC_APP_INFO}: must hold exactly the App Store keys"),
        ("no category on the Mac", write(MAC_APP_INFO, plistlib.dumps({"ITSAppUsesNonExemptEncryption": False}).decode()),
         f"{MAC_APP_INFO}: must hold exactly the App Store keys"),
        ("an extra key on the Mac", write(MAC_APP_INFO, plistlib.dumps({**MAC_APP_INFO_CONTENT, "X": "y"}).decode()),
         f"{MAC_APP_INFO}: must hold exactly the App Store keys"),
        ("the extension declares export compliance", write(SHARE_INFO, plistlib.dumps(
            {**SHARE_INFO_CONTENT, "ITSAppUsesNonExemptEncryption": False}).decode()),
         "must hold exactly the reviewed keys"),
        ("target hardened runtime", in_target("ENABLE_HARDENED_RUNTIME"), "sets ENABLE_HARDENED_RUNTIME"),
        ("project hardened runtime", in_project("ENABLE_HARDENED_RUNTIME"), "sets ENABLE_HARDENED_RUNTIME"),
        ("target hardened-runtime variable", in_target("DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests"),
         "sets DOKUMENTUM_HARDENED_RUNTIME_DokumentumUITests, which belongs into"),
        ("capability setting NO", in_xcconfig("ENABLE_APP_SANDBOX = NO"), "ENABLE_APP_SANDBOX = NO"),
        ("capability setting with a condition", in_target('"ENABLE_OUTGOING_NETWORK_CONNECTIONS[sdk=macosx*]"'),
         "sets ENABLE_OUTGOING_NETWORK_CONNECTIONS[sdk=macosx*], which injects"),
        # Entitlements files.
        ("an extra entitlement", set_entitlement(MAC_APP_ENTITLEMENTS, "com.apple.security.network.client", True),
         "com.apple.security.network.client is not a reviewed entitlement"),
        ("an extra entitlement in the extension", set_entitlement(SHARE_ENTITLEMENTS, "aps-environment", "development"),
         "aps-environment is not a reviewed entitlement"),
        ("an app group on the Mac", set_entitlement(MAC_APP_ENTITLEMENTS, "com.apple.security.application-groups", [APP_GROUP]),
         "com.apple.security.application-groups is not a reviewed entitlement"),
        ("another container", set_entitlement(IOS_APP_ENTITLEMENTS, "com.apple.developer.icloud-container-identifiers", ["iCloud.other"]),
         "icloud-container-identifiers is ['iCloud.other']"),
        ("another group", set_entitlement(SHARE_ENTITLEMENTS, "com.apple.security.application-groups", ["group.other"]),
         "application-groups is ['group.other']"),
        ("the sandbox off", set_entitlement(MAC_APP_ENTITLEMENTS, "com.apple.security.app-sandbox", False), "app-sandbox is False"),
        ("no user-selected files on the Mac", replace_entitlement(MAC_APP_ENTITLEMENTS, USER_SELECTED_READ_WRITE, None),
         f"{USER_SELECTED_READ_WRITE} is missing"),
        ("user-selected files read only", replace_entitlement(MAC_APP_ENTITLEMENTS, USER_SELECTED_READ_WRITE,
                                                              "com.apple.security.files.user-selected.read-only"),
         "com.apple.security.files.user-selected.read-only is not a reviewed entitlement"),
        ("user-selected files read only and read-write", set_entitlement(
            MAC_APP_ENTITLEMENTS, "com.apple.security.files.user-selected.read-only", True),
         "com.apple.security.files.user-selected.read-only is not a reviewed entitlement"),
        ("user-selected files off", set_entitlement(MAC_APP_ENTITLEMENTS, USER_SELECTED_READ_WRITE, False), "read-write is False"),
        ("user-selected files on iOS", set_entitlement(IOS_APP_ENTITLEMENTS, USER_SELECTED_READ_WRITE, True),
         f"{IOS_APP_ENTITLEMENTS}: {USER_SELECTED_READ_WRITE} is not a reviewed entitlement"),
        ("a missing entitlement", write(SHARE_ENTITLEMENTS, plistlib.dumps({}).decode()), "application-groups is missing"),
        ("an entitlements file is gone", remove(MAC_APP_ENTITLEMENTS), f"{MAC_APP_ENTITLEMENTS} is missing"),
        ("an entitlements file is not a plist", write(IOS_APP_ENTITLEMENTS, "<plist"), "not a valid property list"),
        ("an unknown entitlements file", write("Config/Other.entitlements", ""), "Config/Other.entitlements is not a reviewed"),
        # Info.plist files.
        ("an extra key in the app's Info.plist", write(IOS_APP_INFO, plistlib.dumps({**IOS_APP_INFO_FIXTURE, "X": "y"}).decode()),
         "must hold exactly the reviewed background modes"),
        ("another background mode", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "UIBackgroundModes": ["remote-notification", "processing", "audio"]}).decode()),
         "must hold exactly the reviewed background modes"),
        ("no processing background mode", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "UIBackgroundModes": ["remote-notification"]}).decode()),
         "must hold exactly the reviewed background modes"),
        ("no permitted task identifiers", write(IOS_APP_INFO, plistlib.dumps(
            {key: value for key, value in IOS_APP_INFO_FIXTURE.items() if key != "BGTaskSchedulerPermittedIdentifiers"}).decode()),
         "must hold exactly the reviewed background modes"),
        ("a task identifier under the continued wildcard", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "BGTaskSchedulerPermittedIdentifiers": [
                "space.pklnx.Dokumentum.continued.*", "space.pklnx.Dokumentum.continued.background"]}).decode()),
         "overlaps the wildcard space.pklnx.Dokumentum.continued.*"),
        ("a wildcard over every task", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "BGTaskSchedulerPermittedIdentifiers": [
                "space.pklnx.Dokumentum.*", "space.pklnx.Dokumentum.backgroundProcessing"]}).decode()),
         "space.pklnx.Dokumentum.backgroundProcessing overlaps the wildcard space.pklnx.Dokumentum.*"),
        ("a task identifier listed twice", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "BGTaskSchedulerPermittedIdentifiers": [
                "space.pklnx.Dokumentum.backgroundProcessing", "space.pklnx.Dokumentum.backgroundProcessing"]}).decode()),
         "is listed twice"),
        ("a task identifier of another app", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, "BGTaskSchedulerPermittedIdentifiers": ["com.example.task"]}).decode()),
         "is not under space.pklnx.Dokumentum."),
        ("another extension point", write(SHARE_INFO, plistlib.dumps({"NSExtension": {
            **SHARE_INFO_CONTENT["NSExtension"], "NSExtensionPointIdentifier": "x"}}).decode()),
         "must hold exactly the reviewed keys"),
        ("an activation rule that offers everything", write(SHARE_INFO, plistlib.dumps({"NSExtension": {
            **SHARE_INFO_CONTENT["NSExtension"],
            "NSExtensionAttributes": {"NSExtensionActivationRule": "TRUEPREDICATE"}}}).decode()),
         "must hold exactly the reviewed keys"),
        ("a background mode in the extension", write(SHARE_INFO, plistlib.dumps(
            {**SHARE_INFO_CONTENT, "UIBackgroundModes": ["remote-notification"]}).decode()),
         "must hold exactly the reviewed keys"),
        # Forms Xcode accepts that a plain parser overlooks.
        ("capability with a space before the condition", in_xcconfig("ENABLE_OUTGOING_NETWORK_CONNECTIONS [sdk=*] = YES"),
         "sets ENABLE_OUTGOING_NETWORK_CONNECTIONS[sdk=*] = YES"),
        ("capability with a space on a target", in_target('"ENABLE_OUTGOING_NETWORK_CONNECTIONS [sdk=*]"'), "which injects"),
        ("identity with a space before the condition", in_xcconfig("CODE_SIGN_IDENTITY [sdk=macosx*] = -"), "next to a team"),
        ("entitlements with a space before the condition", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS [sdk=macosx*] = Config/x.plist"),
         "target Dokumentum: CODE_SIGN_ENTITLEMENTS resolves to 'Config/x.plist' on macosx"),
        ("unsigned file with a spaced extra key", edit(UNSIGNED_XCCONFIG, "// A comment", "ENABLE_OUTGOING_NETWORK_CONNECTIONS [sdk=*] = YES"),
         "must hold exactly"),
        ("target base configuration by anchor", edit(PROJECT, "A9 = {isa = XCBuildConfiguration;",
                                                     "A9 = {isa = XCBuildConfiguration; baseConfigurationReferenceAnchor = A6;"),
         "target Dokumentum, configuration Debug: baseConfigurationReferenceAnchor names its own"),
        ("target base configuration by path", edit(PROJECT, "A9 = {isa = XCBuildConfiguration;",
                                                   "A9 = {isa = XCBuildConfiguration; baseConfigurationReferenceRelativePath = x.xcconfig;"),
         "baseConfigurationReferenceRelativePath names its own"),
        ("project base configuration by path", edit(PROJECT, "baseConfigurationReference = B2;",
                                                    "baseConfigurationReference = B2; baseConfigurationReferenceRelativePath = x.xcconfig;"),
         "project configuration Debug: baseConfigurationReferenceRelativePath names another"),
        ("xcconfig with # include", in_xcconfig('# include "Unsigned.xcconfig"'), "the only include allowed"),
        ("xcconfig with #  include?", in_xcconfig('#  include? "Unsigned.xcconfig"'), "the only include allowed"),
        ("unsigned file with # include", edit(UNSIGNED_XCCONFIG, "// A comment", '# include "Sneaky.xcconfig"'), "includes another file"),
        ("entitlements for one SDK version pattern", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx27*] = Config/x.plist"),
         "DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx27*] uses a condition"),
        ("entitlements for one exact SDK", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx27.0] = Config/x.plist"),
         "uses a condition"),
        ("identity for one SDK version", in_xcconfig("CODE_SIGN_IDENTITY[sdk=macosx27*] = Apple Development"), "uses a condition"),
        ("a pattern for versioned names only", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx*.*] = Config/x.plist"),
         "[sdk=macosx*.*] uses a condition"),
        ("the same on the key itself", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS[sdk=*.*] = Config/x.plist"), "[sdk=*.*] uses a condition"),
        ("a pattern with a question mark", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS[sdk=macosx?*] = Config/x.plist"),
         "[sdk=macosx?*] uses a condition"),
        ("the same with a space", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS [sdk=macosx*.*] = Config/x.plist"), "[sdk=macosx*.*] uses a condition"),
        ("a condition for every SDK", in_xcconfig_last("MY_SETTING[sdk=*] = x"), "[sdk=*] uses a condition"),
        ("two conditions in one bracket", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS[arch=arm64,sdk=macosx*.*] = Config/x.plist"), "uses a condition"),
        ("a condition on the architecture", in_xcconfig_last("CODE_SIGN_ENTITLEMENTS[arch=arm64] = Config/x.plist"), "uses a condition"),
        ("a condition on the configuration", in_xcconfig_last("MY_SETTING[config=Debug] = x"), "uses a condition"),
        ("iphone* is fine", in_xcconfig_last("MY_SETTING[sdk=iphone*] = x"), None),
        ("iphoneos* is fine", in_xcconfig_last("MY_SETTING[sdk=iphoneos*] = x"), None),
        ("iphonesimulator* is fine", in_xcconfig_last("MY_SETTING[sdk=iphonesimulator*] = x"), None),
        ("macosx* is fine", in_xcconfig_last("MY_SETTING[sdk=macosx*] = x"), None),
        # What Xcode writes keeps passing.
        ("$(inherited) in the xcconfig is fine", in_xcconfig_last("OTHER_SWIFT_FLAGS = $(inherited) -DSHARE"), None),
        ("$(inherited) on a target is fine", edit(PROJECT, "A9 = {isa = XCBuildConfiguration; buildSettings = {",
                                                  'A9 = {isa = XCBuildConfiguration; buildSettings = {\n\t\t\tOTHER_SWIFT_FLAGS = "$(inherited) -DSHARE";'),
         None),
        ("$(inherited) in a list on a target is fine", edit(PROJECT, "A9 = {isa = XCBuildConfiguration; buildSettings = {",
                                                            'A9 = {isa = XCBuildConfiguration; buildSettings = {\n\t\t\tOTHER_LDFLAGS = ("$(inherited)", "-ObjC", );'),
         None),
        ("Xcode's forms together are fine", lambda root: (
            edit(PROJECT, "dstSubfolderSpec = 13;", "dstSubfolder = PlugIns;")(root),
            edit(PROJECT, 'dstPath = "";', "")(root),
            edit(PROJECT, "platformFilters = (ios, );", "platformFilter = ios;")(root)), None),
        ("xcconfig OTHER_CODE_SIGN_FLAGS", in_xcconfig("OTHER_CODE_SIGN_FLAGS = --options runtime"), "sets OTHER_CODE_SIGN_FLAGS"),
        ("xcconfig OTHER_CODE_SIGN_FLAGS with a condition", in_xcconfig("OTHER_CODE_SIGN_FLAGS[sdk=macosx*] = --options runtime"),
         "sets OTHER_CODE_SIGN_FLAGS"),
        ("target OTHER_CODE_SIGN_FLAGS", in_target("OTHER_CODE_SIGN_FLAGS"), "sets OTHER_CODE_SIGN_FLAGS"),
        ("project OTHER_CODE_SIGN_FLAGS", in_project("OTHER_CODE_SIGN_FLAGS"), "sets OTHER_CODE_SIGN_FLAGS"),
        ("a committed Local.xcconfig", committed_local, f"{LOCAL_XCCONFIG} is committed"),
        ("a personal Local.xcconfig is fine", write(LOCAL_XCCONFIG, "// personal\n"), None),
        # The extension.
        ("DokumentumCore linked in the extension's phase only", edit(PROJECT, "C6 = {isa = PBXBuildFile; productRef = D2;};",
                                                                     "C6 = {isa = PBXBuildFile; productRef = D0;};"),
         "its build phases must link exactly the package products ['DokumentumKit'], found ['DokumentumCore']"),
        ("DokumentumCore linked in the extension's phase too", edit(PROJECT, "files = (C6, );",
                                                                    "files = (C6, C7, );};\n\t\tC7 = {isa = PBXBuildFile; productRef = D0;"),
         "found ['DokumentumCore', 'DokumentumKit']"),
        ("Kit not linked in the extension's phase", edit(PROJECT, "files = (C6, );", "files = ();"),
         "its build phases must link exactly the package products ['DokumentumKit'], found []"),
        # The app's package products (review B-N1 on pklnx/dokumentum-legacy#189).
        ("the app links a new product", edit(PROJECT, "packageProductDependencies = (D0, D3, );",
                                             "packageProductDependencies = (D0, D3, D4, );};\n\t\tD4 = {isa = "
                                             "XCSwiftPackageProductDependency; productName = DokumentumKitPrefs;"),
         "target Dokumentum: must link exactly the package products ['DokumentumCore', 'DokumentumKit'], found "
         "['DokumentumCore', 'DokumentumKit', 'DokumentumKitPrefs']"),
        ("the app links the test support", edit(PROJECT, "packageProductDependencies = (D0, D3, );",
                                                "packageProductDependencies = (D0, D3, D5, );};\n\t\tD5 = {isa = "
                                                "XCSwiftPackageProductDependency; productName = DokumentumTestSupport;"),
         "found ['DokumentumCore', 'DokumentumKit', 'DokumentumTestSupport']"),
        ("the app without Core", edit(PROJECT, "packageProductDependencies = (D0, D3, );", "packageProductDependencies = (D3, );"),
         "target Dokumentum: must link exactly the package products ['DokumentumCore', 'DokumentumKit'], found ['DokumentumKit']"),
        ("a new product only in the app's phase", edit(PROJECT, "files = (F1, F2, );",
                                                       "files = (F1, F2, F3, );};\n\t\tF3 = {isa = PBXBuildFile; productRef = D4;};"
                                                       "\n\t\tD4 = {isa = XCSwiftPackageProductDependency; productName = DokumentumKitPrefs;"),
         "target Dokumentum: its build phases must link exactly the package products ['DokumentumCore', 'DokumentumKit'], found "
         "['DokumentumCore', 'DokumentumKit', 'DokumentumKitPrefs']"),
        ("embedded into another folder", edit(PROJECT, "dstSubfolderSpec = 13;", "dstSubfolderSpec = 10;"), "must copy DokumentumShare into PlugIns"),
        ("embedded without a destination", edit(PROJECT, "dstSubfolderSpec = 13;", ""), "must copy DokumentumShare into PlugIns"),
        ("embedded into a subfolder", edit(PROJECT, 'dstPath = "";', "dstPath = x;"), "must copy DokumentumShare into PlugIns"),
        ("the newer form of the destination is fine", edit(PROJECT, "dstSubfolderSpec = 13;", "dstSubfolder = PlugIns;"), None),
        ("the newer form with another folder", edit(PROJECT, "dstSubfolderSpec = 13;", "dstSubfolder = Frameworks;"),
         "must copy DokumentumShare into PlugIns"),
        ("the extension's Info.plist is gone", remove(SHARE_INFO), f"{SHARE_INFO} is missing"),
        # The unsigned path.
        ("unsigned file missing", remove(UNSIGNED_XCCONFIG), f"{UNSIGNED_XCCONFIG} is missing"),
        ("unsigned file with an extra key", edit(UNSIGNED_XCCONFIG, "// A comment", "CODE_SIGNING_ALLOWED = NO"), "must hold exactly"),
        ("unsigned file without a key", edit(UNSIGNED_XCCONFIG, "DEVELOPMENT_TEAM[sdk=macosx*] =\n", ""), "must hold exactly"),
        ("unsigned entitlements for every SDK", edit(UNSIGNED_XCCONFIG, "CODE_SIGN_ENTITLEMENTS[sdk=macosx*] =", "CODE_SIGN_ENTITLEMENTS ="),
         "must hold exactly"),
        ("unsigned with another identity", edit(UNSIGNED_XCCONFIG, "IDENTITY[sdk=macosx*] = -", "IDENTITY[sdk=macosx*] = Apple Development"),
         "must hold exactly"),
        ("unsigned with an include", edit(UNSIGNED_XCCONFIG, "// A comment", '#include "Project.xcconfig"'), "includes another file"),
        ("scheme missing", remove(SCHEME), "only sees shared schemes"),
        ("scheme without a plan", edit(SCHEME, '<TestPlanReference reference="container:TestPlans/UISmoke.xctestplan"/>', ""),
         "does not reference TestPlans/UISmoke.xctestplan"),
        ("scheme without a default plan", edit(SCHEME, ' default="YES"', ""), "default test plan"),
        ("scheme with a stale target", edit(SCHEME, 'BlueprintIdentifier="A1"', 'BlueprintIdentifier="FF"'),
         "does not exist"),
        ("test plan missing", remove("TestPlans/UISmoke.xctestplan"), "is missing"),
        ("test plan not JSON", edit("TestPlans/UISmoke.xctestplan", "testTargets", '"'), "not valid JSON"),
        ("test plan without a target", edit("TestPlans/Default.xctestplan", "DokumentumKitTests", "OtherTests"),
         "DokumentumKitTests is missing"),
        ("test plan with a stale target id", edit("TestPlans/Default.xctestplan", '"A7"', '"FF"'), "does not exist"),
        ("package without a folder reference", edit(PROJECT, "children = (A6, B0, B1, )", "children = (A6, B1, )"),
         "drops it silently"),
        ("package test target gone", lambda root: shutil.rmtree(root / "Packages/DokumentumKit/Tests"), "does not resolve"),
        ("ci script missing", remove(CI_SCRIPTS[0]), "is missing"),
        ("ci script not executable", not_executable(CI_SCRIPTS[1]), "not executable"),
        (".xcode-version empty", edit(XCODE_VERSION, "27.1\n", "\n"), XCODE_VERSION),
        (".xcode-version missing", remove(XCODE_VERSION), XCODE_VERSION),
    ]
    # Custom package target paths must not escape the privacy scan (pklnx/dokumentum-legacy#190).
    package = "Packages/DokumentumKit/Package.swift"
    for kind in ("target", "executableTarget", "testTarget", "systemLibrary", "binaryTarget", "plugin", "macro", "`target`"):
        cases.append((f"a custom {kind} path", write_deep(
            package, f'let t = Target.{kind}(name: "Extra", path: "Outside")\n'),
            f"{package}:1: target path: is not allowed"))
    cases += [
        ("B1: a version-specific manifest with a custom target path", then(
            write_deep(package, '.target(name: "Extra")\n'),
            write_deep("Packages/DokumentumKit/Package@swift-6.4.swift",
                       '.target(name: "Extra", path: "Outside")\n')),
         "Package@swift-6.4.swift:1: target path: is not allowed"),
        ("a version-specific manifest with default targets is fine", write_deep(
            "Packages/DokumentumKit/Package@swift-6.4.swift", '.target(name: "Extra")\n'), None),
        ("B2: a target path assigned through the package", write_deep(
            package, 'package.targets.append(.target(name: "Extra"))\npackage.targets.last!.path = "Outside"\n'),
         f"{package}:2: referencing .path is not allowed"),
        ("a target path assigned through a local variable", write_deep(
            package, 'let t = Target.target(name: "Extra")\nt.path = sourceFolder\n'),
         f"{package}:2: referencing .path is not allowed"),
        ("a backticked path assignment split across lines", write_deep(
            package, 't.\n`path` /* layout */\n= "Outside"\n'),
         f"{package}:1: referencing .path is not allowed"),
        ("a path assignment in a version-specific manifest", write_deep(
            "Packages/DokumentumKit/Package@swift-6.4.swift", 't.path = "Outside"\n'),
         "Package@swift-6.4.swift:1: referencing .path is not allowed"),
        ("B2: a target path written through a key path", write_deep(
            package, 'let t = Target.target(name: "Extra")\nt[keyPath: \\Target.path] = "Outside"\n'),
         f"{package}:2: referencing .path is not allowed"),
        ("B2: a target path passed inout", write_deep(
            package, 'func set(_ p: inout String?) { p = "Outside" }\n'
            'let t = Target.target(name: "Extra")\nset(&t.path)\n'),
         f"{package}:3: referencing .path is not allowed"),
        ("a target path written through a stored key path", write_deep(
            package, 'let kp: ReferenceWritableKeyPath<Target, String?> = \\.path\n'
            'package.targets.last![keyPath: kp] = "Outside"\n'),
         f"{package}:1: referencing .path is not allowed"),
        ("path comparisons are rejected too", write_deep(
            package, 'let same = t.path == "Outside"\n'),
         f"{package}:1: referencing .path is not allowed"),
        ("other properties, comments and strings are fine", write_deep(
            package, 't.publicHeadersPath = "include"\nlet x = t.pathSuffix\n'
            '// t.path = "Outside"\n/* t.path = "Outside" */\n'
            'let note = #"t.path = "Outside""#\n'), None),
        ("N1: a nested helper path argument is fine", write_deep(
            package, '.target(name: "Extra", dependencies: dependencies(path: "Support"))\n'), None),
        ("a custom target containing UserDefaults outside Sources", then(
            write_deep("Packages/Extra/Package.swift",
                       'let package = Package(name: "Extra", targets: [.target(name: "Extra", path: "Outside")])\n'),
            write_deep("Packages/Extra/Outside/Prefs.swift", "let d = UserDefaults.standard\n")),
         "Packages/Extra/Package.swift:1: target path: is not allowed"),
        ("a path after nested dependency calls, split across lines", write_deep(
            package, '.target(\nname: "Extra", dependencies: [.product(name: "Kit", package: "Kit")],\n'
            'path /* layout */\n: "Outside")\n'),
         f"{package}:3: target path: is not allowed"),
        ("an explicit default path is also rejected", write_deep(
            package, '.target(name: "Extra", path: "Sources/Extra")\n'), "target path: is not allowed"),
        ("a computed path is also rejected", write_deep(
            package, '.target(name: "Extra", path: sourceFolder)\n'), "target path: is not allowed"),
        ("a backticked path label", write_deep(
            package, '.target(name: "Extra", `path`: "Outside")\n'), "target path: is not allowed"),
        ("default targets and local package dependencies are fine", write_deep(
            package, 'let t = Target.target(name: "Extra", dependencies: [.target(name: "Kit")])\n'
            'let d = Package.Dependency.package(path: "../Kit")\n'), None),
        ("comments and strings naming target paths are fine", write_deep(
            package, '// .target(name: "Extra", path: "Outside")\n'
            '/* .target(name: "Extra", path: "Outside") */\n'
            'let note = #".target(name: "Extra", path: "Outside")"#\n'
            '.target(name: "Extra")\n'), None),
    ]
    # The words of the extension's rule: anywhere, for both, including what a lexer short of Swift's misreads.
    # Written out, not read from the constant, so that dropping a word from the constant fails here.
    for word in ("DokumentumCore", "SwiftData"):
        for form in ("import {}", "internal import {}", "@_spi(Foo) import {}", "import UIKit; import {}",
                     "import struct {}.X", "import `{}`", "#if canImport({})\n#endif", "let a = {}.self",
                     "// {}", "/* {} */", "/// {}", 'let a = "{}"', 'let a = """\n{}\n"""',
                     'let p = #"a"b/*c"#\nimport {}', 'let p = #"use "/*" here"#\nimport {}',
                     '"""\nx \\""" y\n"""\nimport {}', '##"""\n"""#\n"""##\nimport {}',
                     'let p = "\\(c ? "/*" : "")"\nimport {}', 'let p = "\\(b ?? "image/*")"\nimport {}',
                     "func g() {{ _ = #/a/*b/# }}\nimport {}"):
            source = form.format(word) + "\n"
            cases.append((f"the extension: {source!r}", write(f"{SHARE_FOLDER}/Store.swift", source), f"contains the word {word}"))
    for source in ("let importantValue = 1\n", "let SwiftDataX = 1\n", "let xSwiftData = 1\n", "let SwiftData_x = 1\n",
                   "let DokumentumCoreTests = 1\n", "let swiftData = 1\n", "// the store and the model stay out\n",
                   "import UIKit\nimport UniformTypeIdentifiers\n\nfinal class ShareViewController: UIViewController {\n"
                   "    override func viewDidAppear(_ animated: Bool) {\n        super.viewDidAppear(animated)\n"
                   "        extensionContext?.completeRequest(returningItems: nil)\n    }\n}\n"):
        cases.append((f"the extension, no such word: {source[:30]!r}", write(f"{SHARE_FOLDER}/Store.swift", source), None))
    cases += [
        ("the message names the line", write(f"{SHARE_FOLDER}/Store.swift", "import UIKit\n// SwiftData\n"),
         f"{SHARE_FOLDER}/Store.swift:2: contains the word SwiftData"),
        ("a Swift file in a subfolder", in_subfolder, "Sub/Store.swift:1: contains the word SwiftData"),
        ("a file that is not UTF-8", lambda root: (root / f"{SHARE_FOLDER}/Store.swift").write_bytes(b"// \xff\nimport SwiftData\n"),
         "Store.swift:2: contains the word SwiftData"),
        ("another kind of file is fine", write(f"{SHARE_FOLDER}/notes.txt", "SwiftData\n"), None),
    ]
    classifier, classifier_tests = sorted(MODEL_IMPORT_FILES)
    for form in ("import FoundationModels", "@preconcurrency import FoundationModels", "public import FoundationModels",
                 "@_exported public import FoundationModels", "  internal import FoundationModels",
                 "import struct FoundationModels.SystemLanguageModel", "@testable import FoundationModels",
                 "@_spi(Private) import FoundationModels"):
        cases.append((f"the model imported in the app: {form!r}", write_deep("Dokumentum/App/Model.swift", f"{form}\n"),
                      "Dokumentum/App/Model.swift:1: imports FoundationModels"))
    cases += [
        ("the model imported in a package", write_deep("Packages/DokumentumKit/Sources/DokumentumKit/A.swift",
                                                         "import Foundation\nimport FoundationModels\n"),
         "DokumentumKit/A.swift:2: imports FoundationModels"),
        ("the model imported in another test", write_deep("Packages/DokumentumCore/Tests/DokumentumCoreTests/A.swift",
                                                            "import FoundationModels\n"),
         "DokumentumCoreTests/A.swift:1: imports FoundationModels"),
        ("the classifier imports the model", write_deep(classifier, "import Foundation\nimport FoundationModels\n"), None),
        ("its tests import the model", write_deep(classifier_tests, "@testable import DokumentumCore\nimport FoundationModels\n"),
         None),
        ("a comment that names the framework is fine", write_deep("Dokumentum/App/Model.swift",
                                                                  "// FoundationModels is imported elsewhere\nimport FoundationModelsKit\n"),
         None),
        ("the server model in the classifier", write_deep(classifier, "let m = PrivateCloudComputeLanguageModel()\n"),
         "FoundationModelsClassifier.swift:1: contains PrivateCloudCompute"),
        ("the server model in its tests", write_deep(classifier_tests, "import FoundationModels\n\n_ = PrivateCloudComputeLanguageModel.self\n"),
         "FoundationModelsClassifierTests.swift:3: contains PrivateCloudCompute"),
        # CoreSpotlight only in the system adapter and its mapping test (pklnx/dokumentum-legacy#13, part 2).
        ("CoreSpotlight in the app", write_deep("Dokumentum/Features/Spotlight/A.swift", "import CoreSpotlight\n"),
         "Dokumentum/Features/Spotlight/A.swift:1: imports CoreSpotlight"),
        ("CoreSpotlight with an attribute", write_deep("Dokumentum/App/A.swift", "@preconcurrency import CoreSpotlight\n"),
         "Dokumentum/App/A.swift:1: imports CoreSpotlight"),
        ("CoreSpotlight in a package", write_deep("Packages/DokumentumCore/Sources/DokumentumCore/A.swift",
                                                  "import Foundation\nimport class CoreSpotlight.CSSearchableIndex\n"),
         "DokumentumCore/A.swift:2: imports CoreSpotlight"),
        ("CoreSpotlight in another test", write_deep("DokumentumTests/A.swift", "import CoreSpotlight\n"),
         "DokumentumTests/A.swift:1: imports CoreSpotlight"),
        ("the adapter imports CoreSpotlight", write_deep(sorted(SPOTLIGHT_IMPORT_FILES)[0], "import CoreSpotlight\n"),
         None),
        ("its mapping test imports CoreSpotlight", write_deep(sorted(SPOTLIGHT_IMPORT_FILES)[1], "import CoreSpotlight\n"),
         None),
        ("a comment naming CoreSpotlight is fine", write_deep("Dokumentum/App/A.swift", "// no CoreSpotlight here\n"), None),
        # No donation and no shortcut parameters (pklnx/dokumentum-legacy#13, part 3, D5).
        ("shortcut parameters registered", write_deep("Dokumentum/App/A.swift",
                                                      "DokumentumShortcuts.updateAppShortcutParameters()\n"),
         "Dokumentum/App/A.swift:1: registers shortcut parameters"),
        ("an intent donated", write_deep("Dokumentum/Features/Intents/A.swift",
                                         "import AppIntents\n\ntry await IntentDonationManager.shared.donate(intent: i)\n"),
         "Dokumentum/Features/Intents/A.swift:3: registers shortcut parameters"),
        ("an interaction donated", write_deep("DokumentumTests/A.swift", "interaction.donate (completion: nil)\n"),
         "DokumentumTests/A.swift:1: registers shortcut parameters"),
        ("a comment naming them is fine", write_deep("Dokumentum/App/A.swift",
                                                     "  /// never updateAppShortcutParameters() or donate(\n"), None),
        ("another word is fine", write_deep("Dokumentum/App/A.swift", "let donated = donateCount\n"), None),
        # Review N1 of pklnx/dokumentum-legacy#235: the three forms that compile and donate.
        ("a bare donate()", write_deep("Dokumentum/Features/Intents/A.swift",
                                       "func f() async throws { try await donate() }\n"),
         "Dokumentum/Features/Intents/A.swift:1: registers shortcut parameters"),
        ("donate with a space", write_deep("Dokumentum/Features/Intents/A.swift", "func f() { donate () }\n"),
         "Dokumentum/Features/Intents/A.swift:1: registers shortcut parameters"),
        ("callAsFunction(donate:)", write_deep("Dokumentum/Features/Intents/A.swift",
                                               "_ = try await intent.callAsFunction( donate: true)\n"),
         "Dokumentum/Features/Intents/A.swift:1: registers shortcut parameters"),
        ("a block comment naming them is fine", write_deep("Dokumentum/App/A.swift",
                                                           "/* never\n updateAppShortcutParameters() or donate()\n */ let a = 1\n"),
         None),
        ("a trailing comment naming them is fine", write_deep("Dokumentum/App/A.swift", "let a = 1 // not donate()\n"),
         None),
        ("a call after a block comment on its line", write_deep("Dokumentum/App/A.swift",
                                                                "/* a */\nlet b = 2 /* b */ ; donate()\n"),
         "Dokumentum/App/A.swift:2: registers shortcut parameters"),
        # Review D1 and D2 of pklnx/dokumentum-legacy#235: the share folder, and // or /* inside a string literal.
        ("a donation in the share extension", write_deep(f"{SHARE_FOLDER}/Share.swift", "func f() { donate() }\n"),
         f"{SHARE_FOLDER}/Share.swift:1: registers shortcut parameters"),
        ("a URL string before donate() on its line", write_deep("Dokumentum/App/A.swift",
                                                                 'let u = "https://example.com"; donate()\n'),
         "Dokumentum/App/A.swift:1: registers shortcut parameters"),
        ("donate() after a \"/*\" string", write_deep("Dokumentum/App/A.swift",
                                                     'static let glob = "*.pdf, /*"\ndonate()\nupdateAppShortcutParameters()\n/* a later comment */\n'),
         "Dokumentum/App/A.swift:2: registers shortcut parameters"),
        ("updateAppShortcutParameters() after a \"/*\" string", write_deep("Dokumentum/App/A.swift",
                                                                          'static let glob = "*.pdf, /*"\ndonate()\nupdateAppShortcutParameters()\n/* a later comment */\n'),
         "Dokumentum/App/A.swift:3: registers shortcut parameters"),
        ("an escaped quote does not end the string", write_deep("Dokumentum/App/A.swift",
                                                                'let s = "a \\" // b"; donate()\n'),
         "Dokumentum/App/A.swift:1: registers shortcut parameters"),
        ("a multi-line string with /* in it", write_deep("Dokumentum/App/A.swift",
                                                         'let s = """\n /* "\n """\ndonate()\n'),
         "Dokumentum/App/A.swift:4: registers shortcut parameters"),
        ("a raw string with // in it", write_deep("Dokumentum/App/A.swift", 'let s = #"a\\" // "#; donate()\n'),
         "Dokumentum/App/A.swift:1: registers shortcut parameters"),
        ("a call in an interpolation", write_deep("Dokumentum/App/A.swift", 'let s = "\\(donate())"\n'),
         "Dokumentum/App/A.swift:1: registers shortcut parameters"),
        ("the word in a string is fine", write_deep("Dokumentum/App/A.swift", 'let s = "never donate() here"\n'), None),
        ("a nested block comment is fine", write_deep("Dokumentum/App/A.swift", "/* a /* b */ donate() */ let c = 1\n"),
         None),
        # Stores are opened only where the live-path guard runs (pklnx/dokumentum-legacy#54, item 8).
        ("a raw Core Data open in a test", write_deep("Packages/DokumentumCore/Tests/DokumentumCoreTests/A.swift",
                                                     "let s = try coordinator.addPersistentStore(type: .sqlite, at: url)\n"),
         "DokumentumCoreTests/A.swift:1: opens or touches a store file directly"),
        ("a raw SwiftData container in a test", write_deep("Packages/DokumentumCore/Tests/DokumentumCoreTests/A.swift",
                                                           "let c = try ModelContainer(for: schema)\n"),
         "DokumentumCoreTests/A.swift:1: opens or touches a store file directly"),
        ("ModelContainer.init in the app", write_deep("Dokumentum/App/A.swift", "let c = try ModelContainer.init(for: schema)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a ModelConfiguration in the app", write_deep("Dokumentum/App/A.swift", "let c = ModelConfiguration(url: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        (".modelContainer(for:) on a scene", write_deep("Dokumentum/App/A.swift", "WindowGroup { }.modelContainer(for: X.self)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a persistent container", write_deep("Dokumentum/App/A.swift", "let c = NSPersistentContainer(name: \"x\")\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a CloudKit container", write_deep("Dokumentum/App/A.swift", "let c = NSPersistentCloudKitContainer (name: \"x\")\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store description", write_deep("Dokumentum/App/A.swift", "let d = NSPersistentStoreDescription(url: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("loadPersistentStores", write_deep("Dokumentum/App/A.swift", "c.loadPersistentStores { _, _ in }\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store's metadata read", write_deep("Dokumentum/App/A.swift",
                                               "let m = try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store's metadata write", write_deep("Dokumentum/App/A.swift",
                                                "try NSPersistentStoreCoordinator.setMetadata(m, forPersistentStoreOf: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("ModelContainer typed, then .init", write_deep("Dokumentum/App/A.swift", "let c: ModelContainer = try .init(for: schema)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("ModelContainer typed, then .init without try", write_deep("Dokumentum/App/A.swift",
                                                                    "var c: ModelContainer = .init(for: schema)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a metadata read split over two lines", write_deep("Dokumentum/App/A.swift",
                                                            "let x = 1\nlet m = try NSPersistentStoreCoordinator\n    .metadataForPersistentStore(type: .sqlite, at: u)\n"),
         "Dokumentum/App/A.swift:2: opens or touches a store file directly"),
        ("a metadata write split over two lines", write_deep("Dokumentum/App/A.swift",
                                                             "try NSPersistentStoreCoordinator\n    .setMetadata(m, forPersistentStoreOf: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("an NSPersistentStore", write_deep("Dokumentum/App/A.swift",
                                            "let s = NSPersistentStore(persistentStoreCoordinator: c, configurationName: nil, at: u, options: nil)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a ModelContainer type annotation alone is fine", write_deep("Dokumentum/App/A.swift",
                                                                      "let c: ModelContainer = container\nlet d: ModelContainer\n"), None),
        ("an NSPersistentStoreCoordinator is fine", write_deep("Dokumentum/App/A.swift",
                                                               "let c = NSPersistentStoreCoordinator(managedObjectModel: m)\nlet t: NSPersistentStore.Type = X.self\n"), None),
        ("a store migrated", write_deep("Dokumentum/App/A.swift", "try c.migratePersistentStore(s, to: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store replaced", write_deep("Dokumentum/App/A.swift", "try c.replacePersistentStore(at: u, with: v)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store destroyed", write_deep("Dokumentum/App/A.swift", "try c.destroyPersistentStore(at: u)\n"),
         "Dokumentum/App/A.swift:1: opens or touches a store file directly"),
        ("a store open in the share extension", write_deep(f"{SHARE_FOLDER}/A.swift", "let x = 1\ntry c.addPersistentStore(at: u)\n"),
         f"{SHARE_FOLDER}/A.swift:2: opens or touches a store file directly"),
        ("a store open in a comment is fine", write_deep("Dokumentum/App/A.swift",
                                                         "// never addPersistentStore( or ModelContainer(\n/// ModelConfiguration(\n"), None),
        ("a store open in a string is fine", write_deep("Dokumentum/App/A.swift",
                                                        'let s = "addPersistentStore(" + """\nModelContainer(\n"""\n'), None),
        ("a store open in a block comment is fine", write_deep("Dokumentum/App/A.swift",
                                                               "/* ModelContainer(\n loadPersistentStores */ let a = 1\n"), None),
        (".modelContainer(container) is fine", write_deep("Dokumentum/App/A.swift", "ContentView().modelContainer(container)\n"),
         None),
        ("SearchIndex.setMetadata is fine", write_deep("Dokumentum/App/A.swift", "index.setMetadata(fields, for: id)\n"), None),
        ("another word is fine", write_deep("Dokumentum/App/A.swift", "let a = MyModelContainer(x)\nlet b = addPersistentStores(1)\n"),
         None),
        ("a listed file may open a store", write_deep(sorted(STORE_OPEN_FILES)[0],
                                                      "let c = try ModelContainer(for: schema)\ntry p.addPersistentStore(at: u)\n"),
         None),
        ("every listed file may open a store", lambda root: [write_deep(name, "try p.addPersistentStore(at: u)\n")(root)
                                                          for name in sorted(STORE_OPEN_FILES)], None),
        # NSUserActivityTypes in both app plists, not in the extension's (pklnx/dokumentum-legacy#13, part 2, B2).
        ("no activity types on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {k: v for k, v in IOS_APP_INFO_FIXTURE.items() if k != USER_ACTIVITY_TYPES_KEY}).decode()),
         f"{IOS_APP_INFO}: {USER_ACTIVITY_TYPES_KEY} must be exactly"),
        ("no activity types on the Mac", write(MAC_APP_INFO, plistlib.dumps(dict(APP_STORE_INFO)).decode()),
         f"{MAC_APP_INFO}: {USER_ACTIVITY_TYPES_KEY} must be exactly"),
        ("another activity type on the Mac", write(MAC_APP_INFO, plistlib.dumps(
            {**MAC_APP_INFO_CONTENT, USER_ACTIVITY_TYPES_KEY: ["com.apple.corespotlightquery"]}).decode()),
         f"{MAC_APP_INFO}: {USER_ACTIVITY_TYPES_KEY} must be exactly"),
        ("a second activity type on iOS", write(IOS_APP_INFO, plistlib.dumps(
            {**IOS_APP_INFO_FIXTURE, USER_ACTIVITY_TYPES_KEY: SPOTLIGHT_ACTIVITY_TYPES + ["x"]}).decode()),
         f"{IOS_APP_INFO}: {USER_ACTIVITY_TYPES_KEY} must be exactly"),
        ("activity types in the extension", write(SHARE_INFO, plistlib.dumps(
            {**SHARE_INFO_CONTENT, USER_ACTIVITY_TYPES_KEY: SPOTLIGHT_ACTIVITY_TYPES}).decode()),
         f"{SHARE_INFO}: has {USER_ACTIVITY_TYPES_KEY}"),
        ("the server model in a comment", write_deep("Dokumentum/App/Model.swift", "/// not PrivateCloudCompute\n"),
         "Dokumentum/App/Model.swift:1: contains PrivateCloudCompute"),
        ("build output is not searched", write_deep("build/Gen/A.swift", "import FoundationModels\n"), None),
        ("hidden folders are not searched", write_deep(".build/checkouts/A.swift", "import FoundationModels\n"), None),
        ("a Debug-only file", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "#if DEBUG\n    import SwiftUI\n    #if os(iOS)\n    #endif\n#endif\n"), None),
        ("a Debug-only file after comments", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "// Lab\n\n#if DEBUG\n    let x = 1\n#endif\n\n"), None),
        ("a Debug-only file without the guard", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "import SwiftUI\n"), "must start with #if DEBUG"),
        ("a Debug-only file under another condition", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "#if DEBUG || RELEASE\n#endif\n"),
         "must start with #if DEBUG"),
        ("a Debug-only file with code after the block", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "#if DEBUG\n#endif\nlet x = 1\n"),
         "must end with the #endif"),
        ("a Debug-only file with a top-level #else", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "#if DEBUG\n    let x = 1\n#else\n    let x = 2\n#endif\n"),
         "Lab.swift:3: a top-level #else"),
        ("a Debug-only file with two blocks", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift", "#if DEBUG\n#endif\nlet x = 1\n#if DEBUG\n#endif\n"),
         "Lab.swift:2: a top-level #endif"),
        ("a Debug-only file in a subfolder", write_deep(f"{DEBUG_ONLY_FOLDERS[0]}/Lab.swift".replace("Lab.swift", "Sub/Lab.swift"), "let x = 1\n"),
         "Sub/Lab.swift: must start with #if DEBUG"),
        # Xcode reads a space inside the bracket as part of the pattern, so these conditions match no SDK.
        ("a space in a condition", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx *] = Config/x.plist"),
         "[sdk=macosx *] uses a condition"),
        ("a space after a pattern", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=macosx* ] = Config/x.plist"),
         "[sdk=macosx* ] uses a condition"),
        ("a space before a pattern", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk= macosx*] = Config/x.plist"),
         "[sdk= macosx*] uses a condition"),
        ("a tab in a condition", in_xcconfig_last("DOKUMENTUM_ENTITLEMENTS_Dokumentum[sdk=\tmacosx*] = Config/x.plist"), "uses a condition"),
        ("a space around the name", in_xcconfig_last("MY_SETTING[ sdk=macosx*] = x"), "[ sdk=macosx*] uses a condition"),
        ("a space in the unsigned file's condition", edit(UNSIGNED_XCCONFIG, "IDENTITY[sdk=macosx*] = -", "IDENTITY[sdk=macosx *] = -"),
         "must hold exactly"),
        # The app icon (#2, P3).
        ("the icon set next to the .icon", write_deep(f"{APP_ICON_SET}/Contents.json", "{}\n"), "would collide"),
        ("a missing layer file", remove(layer(front)), f"names {front}, which does not exist"),
        ("a PNG layer", then(edit(APP_ICON_JSON, front, "front.png"), write_bytes(layer("front.png"), png)),
         "front.png: has NUL bytes; every layer is SVG text"),
        ("a layer that is not SVG", write(layer(back), "<html><body/></html>\n"), "has the root element html"),
        ("a layer that is not XML", write(layer(back), "M10 5 L40 5\n"), "is not XML text"),
        ("an edited layer", edit(layer(fold), "#484aaa", "#ffffff"), "is not the layer that ICON_LAYERS pins"),
        ("a layer with another transform", edit(layer(back), 'transform="scale(10.24)"', 'transform="scale(10)"'),
         f"{back}: is not one group with exactly the attributes"),
        # The review of PR pklnx/dokumentum-legacy#233, cp1 to cp5: changes that a check of the drawing elements' tags alone let through.
        ("cp1: a nested group around the path", then(
            edit(layer(back), "<path ", '<g transform="translate(25 25) scale(0.5)"><path '),
            edit(layer(back), "</g></svg>", "</g></g></svg>")),
         f"{back}: its group holds ['g'], not exactly one path"),
        ("cp2: an opacity on the layer's group", edit(layer(front), 'scale(10.24)">', 'scale(10.24)" opacity="0.15">'),
         f"{front}: is not one group with exactly the attributes"),
        ("cp3: a layer with another viewBox", edit(layer(front), 'viewBox="0 0 1024 1024"', 'viewBox="0 0 2048 2048"'),
         f"{front}: its root has the attributes"),
        ("cp4: a style inside a layer", edit(layer(back), "</g>", "<style>path{fill:#00ff00 !important}</style></g>"),
         f"{back}: has a <style> element"),
        ("cp5: an extra line in a layer", edit(layer(lines), "</g>", '<line x1="0" y1="0" x2="100" y2="100" stroke="red"/></g>'),
         f"{lines}: has a <line> element"),
        ("two paths in a layer", edit(layer(fold), "</g>", '<path d="M0 0 H10 V10 Z" fill="#484aaa"/></g>'),
         f"{fold}: its group holds ['path', 'path'], not exactly one path"),
        ("an opacity on a layer's path", edit(layer(fold), 'fill="#484aaa"', 'fill="#484aaa" opacity="0.5"'),
         f"{fold}: its path has the attribute opacity"),
        ("a layer with text", edit(layer(fold), "</g>", "</g>text"), f"{fold}: has text"),
        ("a layer with a gradient fill", edit(layer(fold), 'fill="#484aaa"', 'fill="url(#g)"'),
         f"{fold}: the fill of its path is 'url(#g)'"),
        # The order and the effective values of icon.json (pklnx/dokumentum-legacy#427): a plain key next to its list makes Icon Composer
        # and actool ignore the list.
        ("the layers in the wrong order", then(edit(APP_ICON_JSON, front, "swap.svg"),
                                               edit(APP_ICON_JSON, back, front), edit(APP_ICON_JSON, "swap.svg", back)),
         "are not in the order"),
        ("a plain root fill next to the list", edit_icon(lambda d: d.update({"fill": icon_gradient("#7d80dc", "#484aaa")})),
         'the ground has both "fill" and "fill-specializations"'),
        ("a plain opacity next to the list (back)", edit_icon(lambda d: layer_entry(d, "back").update({"opacity": 0.55})),
         'layer back has both "opacity" and "opacity-specializations"'),
        ("a plain fill next to the list (front)", edit_icon(lambda d: layer_entry(d, "front").update({"fill": icon_solid("#ffffff")})),
         'layer front has both "fill" and "fill-specializations"'),
        ("a wrong default opacity", edit_icon(lambda d: layer_entry(d, "lines").update({"opacity": 0.5})),
         "layer lines opacity is"),
        ("a missing opacity", edit_icon(lambda d: layer_entry(d, "fold").pop("opacity")), "layer fold opacity is"),
        ("a wrong default ground", edit_icon(lambda d: d["fill-specializations"][0]["value"]["linear-gradient"].__setitem__(
            0, icon_colour("#7d80dd"))), "the ground fill is"),
        ("a wrong dark ground", edit_icon(lambda d: d["fill-specializations"][1]["value"]["linear-gradient"].__setitem__(
            1, icon_colour("#0f0f12"))), "the ground fill is"),
        ("a wrong dark back opacity", edit_icon(lambda d: layer_entry(d, "back")["opacity-specializations"][1].update(
            {"value": 1.0})), "layer back opacity is"),
        ("a missing tinted override", edit_icon(lambda d: layer_entry(d, "back")["opacity-specializations"].pop()),
         "layer back opacity is"),
        ("an override twice", edit_icon(lambda d: d["fill-specializations"].append(d["fill-specializations"][1])),
         "has dark twice"),
        ("a missing front gradient", edit_icon(lambda d: layer_entry(d, "front").pop("fill-specializations")),
         "layer front fill is"),
        # The brand files (pklnx/dokumentum-legacy#427).
        ("an owl file back", write_deep(brand("owl-mark.svg"), "<svg/>\n"), "owl-mark.svg: is not a brand file"),
        ("an altered brand file", edit(brand("dokumentum-mark-light.svg"), "#484aaa", "#ffffff"),
         "dokumentum-mark-light.svg: is not the file that BRAND_FILES pins"),
        ("a missing brand file", remove(brand("dokumentum-lockup-black.svg")), "dokumentum-lockup-black.svg is missing"),
        ("a brand file that is not SVG", write(brand("dokumentum-mark-white.svg"), "<html><body/></html>\n"),
         "has the root element html"),
        ("Finder's file in the brand folder", write(brand(".DS_Store"), "Finder\n"), None),
        ("the brand README without the commit", edit(brand(BRAND_README), ICON_SOURCE["commit"], "0" * 40),
         "does not name the release"),
        ("a missing brand README", remove(brand(BRAND_README)), "README.md is missing"),
        ("a stray file next to the layers", write(layer("old.svg"), "<svg/>\n"), "old.svg: is not a layer"),
        ("Finder's file next to the layers", write(layer(".DS_Store"), "Finder\n"), None),
        ("a layer outside Assets", edit(APP_ICON_JSON, front, "../icon.json"), "is not a file name"),
        ("an icon.json that does not parse", write(APP_ICON_JSON, "{\n"), "cannot be parsed"),
        ("an icon.json without groups", write(APP_ICON_JSON, "{}\n"), "cannot be parsed"),
        ("an icon.json without layers", write(APP_ICON_JSON, '{"groups": []}\n'), "has no layer"),
        ("a missing icon.json", remove(APP_ICON_JSON), f"{APP_ICON_JSON} is missing"),
        ("an app icon for the extension", in_xcconfig_last("DOKUMENTUM_APPICON_DokumentumShare = AppIcon"),
         "target DokumentumShare: ASSETCATALOG_COMPILER_APPICON_NAME resolves to 'AppIcon' on iphoneos"),
        # The accent's contrast (#2, P4); the figures are the plan's (probe 5).
        ("a dark tint of #a56eff", colour_set(APP_TINT, colour("6929C4"), colour("A56EFF", "dark")),
         "the tint, as text on #2c2c2e in dark mode is #a56eff, 4.16:1"),
        ("the rejected dark tint", colour_set(APP_TINT, colour("484AAA"), colour("7D80DC", "dark")),
         "the tint, as text on #2c2c2e in dark mode is #7d80dc, 3.98:1"),
        ("a dark fill of #be95ff", colour_set(APP_FILL, colour("8A3FFC"), colour("BE95FF", "dark")),
         "the fill, under the text #ffffff in dark mode is #be95ff, 2.35:1"),
        ("Purple 60 as the light tint", colour_set(APP_TINT, colour("8A3FFC"), colour("BE95FF", "dark")),
         "the tint, as text on #f2f2f7 in light mode is #8a3ffc, 4.48:1"),
        ("system blue as the extension's fill", colour_set(SHARE_FILL, colour("007AFF")),
         "the extension's fill, under the text #ffffff in light mode is #007aff, 4.02:1"),
        ("a ratio that rounds to the minimum", colour_set(APP_FILL, colour("767676"), colour("7C7480", "dark")),
         "the fill, under the text #ffffff in dark mode is #7c7480, 4.4998:1"),
        ("a ratio just at the minimum", colour_set(APP_FILL, colour("767676")), only_pins),
        ("a tint without a dark colour shows it in dark", colour_set(APP_TINT, colour("6929C4")),
         "#2c2c2e in dark mode is #6929c4, 1.80:1"),
        ("a light colour of its own", colour_set(APP_TINT, colour("BE95FF"), colour("6929C4", "light"),
                                                 colour("BE95FF", "dark")), only_pins),
        ("fractions and 8-bit integers", colour_set(APP_TINT, fractions, integers), only_pins),
        ("a Display P3 colour", colour_set(APP_FILL, colour("8A3FFC", space="display-p3")),
         "the colour space is display-p3"),
        ("a translucent fill", colour_set(APP_FILL, colour("8A3FFC", alpha="0.500")), "a colour is not opaque"),
        ("a high-contrast colour", colour_set(APP_TINT, colour("6929C4"), high_contrast), "only universal colours"),
        ("a colour set with only a dark colour", colour_set(APP_FILL, colour("8A3FFC", "dark")), "needs a universal"),
        ("a missing colour set", remove(f"{APP_FILL}/Contents.json"), "AccentFill.colorset/Contents.json is missing"),
        ("the brand's accent on the Mac", edit(XCCONFIG, "DOKUMENTUM_ACCENT_Dokumentum[sdk=macosx*] =\n", ""),
         "target Dokumentum: ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME resolves to 'AccentColor' on macosx"),
        ("no accent on iOS", edit(XCCONFIG, "DOKUMENTUM_ACCENT_Dokumentum = AccentColor\n", ""),
         "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME resolves to '' on iphoneos, expected 'AccentColor'"),
        # Text only (#2, probe 2).
        ("a binary file in the tree", write_bytes("docs/a.pdf", b"%PDF-1.7\n\0"), "docs/a.pdf: has a NUL byte"),
        ("a NUL byte after the first 8 KB", write_bytes("docs/a.txt", b"a" * BINARY_PROBE_BYTES + b"\0"), None),
        ("the fixture in git", in_git(), None),
        ("a tracked binary file", then(write_bytes("docs/a.bin", b"\0"), in_git()), "docs/a.bin: has a NUL byte"),
        ("an untracked binary file in a repository", then(write_bytes("docs/a.bin", b"\0"), in_git("docs/a.bin")),
         None),
        # The prominent and default buttons' fill (pklnx/dokumentum-legacy#458): white sits on the fill, never the tint.
        ("a prominent button without the fill", view(prominent), no_fill),
        ("a prominent button with the fill", view([*prominent, f"    {fill}"]), None),
        ("a prominent button with the fill four lines on",
         view([*prominent, "    .disabled(x)", "    .padding()", "    .frame(width: 1)", f"    {fill}"]), None),
        ("a prominent button with the fill after the window",
         view([*prominent, *["    .padding()"] * 7, f"    {fill}"]), no_fill),
        ("the fill before the style", view([prominent[0], f"    {fill}", prominent[1]]), no_fill),
        # A prominent button reaches both platforms: only a fill outside every `#if` counts (revision 1, 4.2). This case
        # passed before the Mac-only fill was told apart; now iOS would be left without the fill.
        ("the fill behind a directive line", view([*prominent, "#if os(macOS)", f"    {fill}", "#endif"]), no_fill),
        ("a prominent button with the fill only in #if os(iOS)",
         view([*prominent, "#if os(iOS)", f"    {fill}", "#endif"]), no_fill),
        ("a prominent button with the fill in both branches",
         view([*prominent, "#if os(macOS)", f"    {fill}", "#else", f"    {fill}", "#endif"]), no_fill),
        ("a prominent button with an unrelated directive before the fill",
         view([*prominent, "#if DEBUG", "    .padding()", "#endif", f"    {fill}"]), None),
        ("a prominent style in a comment", view(["// .buttonStyle(.borderedProminent)"]), None),
        ("a prominent style in a string", view(['Text(".buttonStyle(.borderedProminent)")']), None),
        ("a style object without the fill", view(["Button(\"x\") {}", "    .buttonStyle(BorderedProminentButtonStyle())"]),
         no_fill),
        ("a style object with the fill", view(["Button(\"x\") {}", "    .buttonStyle(BorderedProminentButtonStyle())",
                                             f"    {fill}"]), None),
        ("a prominent style over two lines", view(["Button(\"x\") {}", "    .buttonStyle(", "        .borderedProminent",
                                                 "    )"]), no_fill),
        ("a glass prominent style", view(["Button(\"x\") {}", "    .buttonStyle(.glassProminent)"]), no_fill),
        ("a bordered button", view(["Button(\"x\") {}", "    .buttonStyle(.bordered)", "    .tint(.primary)"]), None),
        ("a prominent button in the extension", share_view(prominent), None),
        ("a tint of .accentColor", view(["Button(\"x\") {}", "    .tint(.accentColor)"]),
         ".tint(.accentColor) is none of"),
        ("a tint of .purple on a prominent button", view([*prominent, "    .tint(.purple)"]), ".tint(.purple) is none of"),
        ("a ternary of the fills",
         view(["Button(\"x\") {}", "    .tint(x ? Color(.accentFill) : Color(.destructiveFill))"]), None),
        ("a ternary with .accentColor",
         view(["Button(\"x\") {}", "    .tint(x ? .accentColor : Color(.destructiveFill))"]),
         ".tint(.accentColor) is none of"),
        ("a ternary with a call in its condition",
         view(["Button(\"x\") {}", "    .tint(f(a: 1) ? Color(.accentFill) : Color(.destructiveFill))"]), None),
        ("a nested ternary",
         view(["Button(\"x\") {}", "    .tint(x ? Color(.destructiveFill) : (y ? Color(.accentFill) : .green))"]),
         ".tint(.green) is none of"),
        ("a ternary of the fill and the system red",
         view(["Button(\"x\") {}", "    .tint(x ? Color(.accentFill) : .red)"]), ".tint(.red) is none of"),
        ("a default button without the fill", view(default_button), no_default_fill),
        ("a default button with the fill", view([*default_button, f"    {fill}"]), None),
        ("a default button in #if os(iOS)", view(["#if os(iOS)", *default_button, "#endif"]), None),
        ("a default button in #if os(macOS)", view(["#if os(macOS)", *default_button, "#endif"]), no_default_fill),
        ("a default button in #if os(macOS) with the fill",
         view(["#if os(macOS)", *default_button, f"    {fill}", "#endif"]), None),
        ("a default button in the #else of #if os(macOS)",
         view(["#if os(macOS)", "#else", *default_button, "#endif"]), None),
        ("a default button in the #else of #if os(iOS)",
         view(["#if os(iOS)", "#else", *default_button, "#endif"]), no_default_fill),
        ("a default button in #if !os(macOS)", view(["#if !os(macOS)", *default_button, "#endif"]), no_default_fill),
        ("a default button in #if canImport(UIKit)",
         view(["#if canImport(UIKit)", *default_button, "#endif"]), no_default_fill),
        ("a default button in #if os( iOS ) with spaces", view(["#if os( iOS )", *default_button, "#endif"]), None),
        ("a default button after an #endif", view(["#if os(iOS)", "Text(\"a\")", "#endif", *default_button]),
         no_default_fill),
        ("a default button in #if os(iOS) nested in #if DEBUG",
         view(["#if DEBUG", "#if os(iOS)", *default_button, "#endif", "#endif"]), None),
        ("a default button in the #elseif os(macOS) of #if os(iOS)",
         view(["#if os(iOS)", "Text(\"a\")", "#elseif os(macOS)", *default_button, "#endif"]), no_default_fill),
        ("a default button in the #if os(iOS) of an #elseif chain",
         view(["#if os(iOS)", *default_button, "#elseif os(macOS)", "Text(\"a\")", "#endif"]), None),
        ("a default button in a #elseif DEBUG of #if os(iOS)",
         view(["#if os(iOS)", "Text(\"a\")", "#elseif DEBUG", *default_button, "#endif"]), no_default_fill),
        ("a default button in the #else of #if os(macOS) #elseif DEBUG",
         view(["#if os(macOS)", "#elseif DEBUG", "#else", *default_button, "#endif"]), no_default_fill),
        ("a confirmation item without the fill",
         view(["ToolbarItem(placement: .confirmationAction) {", "    Button(\"Save\", action: save)", "}"]),
         no_default_fill),
        ("a confirmation item with the fill on the Mac",
         view(["ToolbarItem(placement: .confirmationAction) {", "    Button(\"Save\", action: save)",
               "        .disabled(!ok)", "#if os(macOS)", f"        {fill}", "#endif", "}"]), None),
        ("a confirmation item in #if os(iOS)",
         view(["#if os(iOS)", "ToolbarItem(placement: .confirmationAction) {", "    Button(\"Save\", action: save)", "}",
               "#endif"]), None),
        ("a default button in a comment", view(["// .keyboardShortcut(.defaultAction)"]), None),
        # Where the fill of a default or confirmation button counts for the Mac (revision 1, 4.2): outside every `#if`,
        # in `#if os(macOS)`, in the `#else` of `#if os(iOS)`; in no other branch.
        ("a confirmation item with the fill only in #if os(iOS)",
         view([*confirmation, "#if os(iOS)", f"        {fill}", "#endif", "}"]), no_default_fill),
        ("a confirmation item with the fill only in #if !os(macOS)",
         view([*confirmation, "#if !os(macOS)", f"        {fill}", "#endif", "}"]), no_default_fill),
        ("a confirmation item with the fill only in #if canImport(UIKit)",
         view([*confirmation, "#if canImport(UIKit)", f"        {fill}", "#endif", "}"]), no_default_fill),
        ("a confirmation item with the fill only in #if DEBUG",
         view([*confirmation, "#if DEBUG", f"        {fill}", "#endif", "}"]), no_default_fill),
        ("a confirmation item with the fill in the #else of #if os(iOS)",
         view([*confirmation, "#if os(iOS)", "#else", f"        {fill}", "#endif", "}"]), None),
        ("a confirmation item with the fill in the #else of #if os(macOS)",
         view([*confirmation, "#if os(macOS)", "#else", f"        {fill}", "#endif", "}"]), no_default_fill),
        ("a confirmation item with the fill in #if os(macOS)",
         view([*confirmation, "#if os(macOS)", f"        {fill}", "#endif", "}"]), None),
        ("a confirmation item with the fill in the #elseif os(macOS)",
         view([*confirmation, "#if os(iOS)", "#elseif os(macOS)", f"        {fill}", "#endif", "}"]), None),
        ("a confirmation item with the fill in #if DEBUG inside #if os(macOS)",
         view([*confirmation, "#if os(macOS)", "#if DEBUG", f"        {fill}", "#endif", "#endif", "}"]),
         no_default_fill),
        ("a confirmation item with the fill outside every #if",
         view([*confirmation, f"        {fill}", "}"]), None),
        ("a default button with the fill only in #if os(iOS)",
         view([*default_button, "#if os(iOS)", f"    {fill}", "#endif"]), no_default_fill),
    ]
    # The other forms of the default shortcut (revision 1, 4.4): the same rule as `.keyboardShortcut(.defaultAction)`.
    default_forms = {
        "KeyboardShortcut.defaultAction": [".keyboardShortcut(KeyboardShortcut.defaultAction)"],
        ".defaultAction with spaces": [".keyboardShortcut( .defaultAction )"],
        ".return with empty modifiers": [".keyboardShortcut(.return, modifiers: [])"],
        "KeyEquivalent.return with empty modifiers": [".keyboardShortcut(KeyEquivalent.return, modifiers: [])"],
        "KeyboardShortcut(.return, modifiers: [])": [".keyboardShortcut(KeyboardShortcut(.return, modifiers: []))"],
        "a carriage return literal": ['.keyboardShortcut("\\r", modifiers: [])'],
        "a line feed literal": ['.keyboardShortcut("\\n", modifiers: [])'],
        "a call over several lines": [".keyboardShortcut(", "    .return,", "    modifiers: []", ")"],
        "a KeyboardShortcut over several lines": [".keyboardShortcut(", "    KeyboardShortcut(", "        .return, modifiers: []",
                                                  "    )", ")"],
    }
    for name, form in default_forms.items():
        cases += [
            (f"a default button as {name} without the fill", view(["Button(\"Done\", action: close)", *form]),
             no_default_fill),
            (f"a default button as {name} with the fill",
             view(["Button(\"Done\", action: close)", *form, f"    {fill}"]), None),
            (f"a default button as {name} in #if os(iOS)",
             view(["#if os(iOS)", "Button(\"Done\", action: close)", *form, "#endif"]), None),
            (f"a default button as {name} with the fill only in #if os(iOS)",
             view(["Button(\"Done\", action: close)", *form, "#if os(iOS)", f"    {fill}", "#endif"]),
             no_default_fill),
        ]
    # Not the default shortcut: Command-Return alone, another key or another modifier, and the forms not seen
    # (a `modifiers` value held in a variable, `.init(...)`), which look.md and checks.md name.
    other_shortcuts = {
        ".return alone (Command-Return)": ".keyboardShortcut(.return)",
        ".return with Command": ".keyboardShortcut(.return, modifiers: .command)",
        ".return with Shift": ".keyboardShortcut(.return, modifiers: [.shift])",
        "a letter without modifiers": '.keyboardShortcut("k", modifiers: [])',
        "Escape without modifiers": ".keyboardShortcut(.escape, modifiers: [])",
        ".cancelAction": ".keyboardShortcut(.cancelAction)",
        "modifiers in a variable (not seen)": ".keyboardShortcut(.return, modifiers: none)",
        ".init (not seen)": ".keyboardShortcut(.init(.return, modifiers: []))",
        "a comment": "// .keyboardShortcut(.return, modifiers: [])",
        "a string": 'Text(".keyboardShortcut(.return, modifiers: [])")',
    }
    cases += [(f"{name} is no default button", view(["Button(\"Done\", action: close)", f"    {line}"]), None)
              for name, line in other_shortcuts.items()]
    cases += [
        ("a white as a colour", view(["Circle().stroke(.white, lineWidth: 2)"]), "has 1 `.white` colour(s)"),
        ("Color.white", view(["Text(\"a\").foregroundStyle(Color.white)"]), "has 1 `.white` colour(s)"),
        (".whitespaces", view(["let a = CharacterSet.whitespaces"]), None),
        ("a white in a comment and a string", view(["// .white", 'Text(".white")']), None),
        ("the allowed white, once", write_deep("Dokumentum/Features/Scan/PhotoCleanupView.swift",
                                               "Circle().stroke(.white, lineWidth: 2)\n"), None),
        ("the allowed white, twice", write_deep("Dokumentum/Features/Scan/PhotoCleanupView.swift",
                                                "Circle().stroke(.white)\nCircle().stroke(.white)\n"),
         "has 2 `.white` colour(s)"),
        ("the allowed file without its white", write_deep("Dokumentum/Features/Scan/PhotoCleanupView.swift",
                                                          "Circle()\n"), "has 0 `.white` colour(s)"),
        ("a tint in the extension", share_view(["let a = Button().tint(.blue)"]), "a tint or a white in the extension"),
        ("a white in the extension", share_view(["let a = Color.white"]), "a tint or a white in the extension"),
        ("the extension's prominent OK with a comment about white", share_view([*prominent, "// .white, .tint(.blue)"]),
         None),
    ]
    # Swipe actions and red fills (pklnx/dokumentum-legacy#464): white sits on the fill, and the system red is 3.4 to 3.6:1 under it.
    destructive = 'Button(role: .destructive) { } label: { Text("x") }'
    plain = 'Button { } label: { Text("y") }'
    destructive_tint = ".tint(Color(.destructiveFill))"
    no_swipe_fill = "a swipe action without an explicit fill"
    no_destructive = "a destructive swipe action without Color(.destructiveFill)"
    no_block = "use a trailing closure"
    red_fill = "a red fill `"

    def swipe(opening, *body):
        return view([f"{opening} {{", *[f"    {line}" for line in body], "}"])

    cases += [
        ("a swipe action without a tint", view([f".swipeActions(edge: .trailing) {{ {destructive} }}"]), no_swipe_fill),
        ("a swipe action without a tint, over lines", swipe(".swipeActions(edge: .trailing)", destructive),
         no_swipe_fill),
        ("a bare swipe action without a tint", view([f".swipeActions {{ {destructive} }}"]), no_swipe_fill),
        ("a bare swipe action without a tint, over lines", swipe(".swipeActions", destructive), no_swipe_fill),
        ("a swipe action with empty parentheses without a tint", swipe(".swipeActions()", destructive), no_swipe_fill),
        ("a swipe action with the destructive fill",
         swipe(".swipeActions(edge: .trailing)", destructive, destructive_tint), None),
        ("a bare swipe action with the destructive fill", swipe(".swipeActions", destructive, destructive_tint), None),
        ("a swipe action tinted red", swipe(".swipeActions(edge: .trailing)", destructive, ".tint(.red)"),
         ".tint(.red) is none of"),
        ("a destructive swipe action with the accent's fill",
         swipe(".swipeActions", destructive, ".tint(Color(.accentFill))"), no_destructive),
        ("a plain swipe action with the accent's fill",
         swipe(".swipeActions", plain, ".tint(Color(.accentFill))"), None),
        ("a plain swipe action without a tint", swipe(".swipeActions", plain), no_swipe_fill),
        ("a swipe action with two buttons and one tint",
         swipe(".swipeActions", destructive, destructive_tint, plain), no_swipe_fill),
        ("a swipe action with Button { and Button( and one tint",
         swipe(".swipeActions", plain, ".tint(Color(.accentFill))", destructive), no_swipe_fill),
        ("a swipe action with two Button( and one tint",
         swipe(".swipeActions", destructive, destructive_tint, 'Button(role: .cancel) { } label: { Text("z") }'),
         no_swipe_fill),
        ("a swipe action with two buttons and two tints",
         swipe(".swipeActions", destructive, destructive_tint, plain, ".tint(Color(.accentFill))"), None),
        ("a swipe action in a comment and a string",
         view(["// .swipeActions { Button(role: .destructive) { } }", 'Text(".swipeActions { Button() {} }")']), None),
        ("a swipe action with a content closure and no tint",
         view([f".swipeActions(edge: .trailing, content: {{ {destructive} }})"]), no_swipe_fill),
        ("a swipe action with a content closure and the destructive fill",
         view([f".swipeActions(edge: .trailing, content: {{ {destructive} {destructive_tint} }})"]), None),
        ("a swipe action with a content closure over lines",
         view([".swipeActions(edge: .trailing, allowsFullSwipe: false, content: {", f"    {destructive}", "})"]),
         no_swipe_fill),
        ("a swipe action without a closure", view([".swipeActions(edge: .trailing)"]), no_block),
        ("a plain swipe action tinted .primary", swipe(".swipeActions", plain, ".tint(.primary)"),
         "a swipe action tinted .tint(.primary)"),
        ("a swipe action with a ternary of a fill and .primary",
         swipe(".swipeActions", plain, ".tint(x ? Color(.accentFill) : .primary)"),
         "a swipe action tinted .tint(.primary)"),
        ("a ButtonRole.destructive swipe action with the accent's fill",
         swipe(".swipeActions", 'Button(role: ButtonRole.destructive) { } label: { Text("x") }',
               ".tint(Color(.accentFill))"), no_destructive),
        ("a ButtonRole.destructive swipe action with the destructive fill",
         swipe(".swipeActions", 'Button(role: ButtonRole.destructive) { } label: { Text("x") }', destructive_tint),
         None),
        # The real shape of TrashRowActions: a helper builds the button, and a ternary holds both fills.
        ("the shape of the trash row's swipe action",
         swipe(".swipeActions(edge: .trailing, allowsFullSwipe: Self.allowsFullSwipe)", "button(trash, identifier: i)",
               "    .tint(document.isTrashed ? Color(.accentFill) : Color(.destructiveFill))"), None),
        ("Color.red", view(["Text(\"a\").background(Color.red)"]), red_fill),
        ("UIColor.red", view(["let a = UIColor.red"]), red_fill),
        ("NSColor.red", view(["let a = NSColor.red"]), red_fill),
        ("systemRed", view(["let a = UIColor.systemRed"]), red_fill),
        ("a red background", view(["Text(\"a\").background(.red)"]), red_fill),
        ("a red fill", view(["Circle().fill(.red)"]), red_fill),
        ("a red fill over lines", view(["Circle().fill(", "    .red)"]), red_fill),
        ("a red list row background", view(["Text(\"a\").listRowBackground(.red)"]), red_fill),
        ("a red list row separator", view(["Text(\"a\").listRowSeparatorTint(.red)"]), red_fill),
        ("a red glyph", view(["Image(systemName: \"x\").foregroundStyle(.red)"]), None),
        ("a red background style", view(["List { }.backgroundStyle(.red)"]), red_fill),
        ("a red shape in a background closure",
         view(["Text(\"a\").background {", "    Capsule().foregroundStyle(.red)", "}"]), red_fill),
        ("a red shape in a background closure, foregroundColor",
         view(["Text(\"a\").background { Capsule().foregroundColor(.red) }"]), red_fill),
        ("a red Color(.red) background", view(["Text(\"a\").background(Color(.red))"]),
         "a red fill `.background(Color(.red))`"),
        ("a red shape in a background closure with arguments",
         view(["Text(\"a\").background(alignment: .center) {", "    Capsule().foregroundStyle(.red)", "}"]),
         "a red fill `.background { ... .foregroundStyle(.red) }`"),
        ("a red shape as a background's view argument",
         view(["Text(\"a\").background(Capsule().foregroundStyle(.red))"]), red_fill),
        ("a red shape in a background's content closure",
         view(["Text(\"a\").background(alignment: .center, content: { Capsule().foregroundColor(.red) })"]),
         red_fill),
        ("a red fill's message is balanced", view(["Circle().fill(", "    .red)"]), "a red fill `.fill(.red)`"),
        ("a red shape after a background with arguments and no closure",
         view(["Text(\"a\").background(.thinMaterial)", "Image(systemName: \"x\").foregroundStyle(.red)"]), None),
        ("a red glyph outside a background closure",
         view(["Text(\"a\").background { Capsule() }", "Image(systemName: \"x\").foregroundStyle(.red)"]), None),
        ("red in a comment and a string",
         view(["// Color.red, .background(.red)", 'Text("systemRed .fill(.red)")']), None),
        ("a swipe action in the extension", share_view(["let a = x.swipeActions { }"]),
         "a swipe action, a destructive role"),
        ("a destructive role in the extension", share_view(["let a = Button(role: .destructive) { }"]),
         "a swipe action, a destructive role"),
        ("a red background in the extension", share_view(["let a = x.background(.red)"]),
         "a swipe action, a destructive role"),
        ("a red fill split over lines in the extension", share_view(["let a = Circle().fill(", "    .red)"]),
         "a swipe action, a destructive role"),
        ("a red shape in a background closure in the extension",
         share_view(["let a = x.background { Capsule().foregroundStyle(.red) }"]),
         "a swipe action, a destructive role"),
        ("a ButtonRole.destructive role in the extension",
         share_view(["let a = Button(role: ButtonRole.destructive) { }"]), "a swipe action, a destructive role"),
        ("a plain extension", share_view(["let a = Button(\"x\") { }"]), None),
        ("the system red as the destructive fill",
         colour_set(APP_DESTRUCTIVE, colour("FF3B30"), colour("FF453A", "dark")),
         "the destructive fill, under the text #ffffff in light mode is #ff3b30, 3.55:1"),
        ("the system red as the destructive fill in dark",
         colour_set(APP_DESTRUCTIVE, colour("D70015"), colour("FF453A", "dark")),
         "the destructive fill, under the text #ffffff in dark mode is #ff453a, 3.41:1"),
        ("a missing destructive fill", remove(f"{APP_DESTRUCTIVE}/Contents.json"),
         "DestructiveFill.colorset/Contents.json is missing"),
        # The date picker's tint (#67, part A of #45): contrast, pins, the colour's one file and the modifier on every picker.
        ("the brand tint as the date picker tint", colour_set(APP_DATE_TINT, colour("484AAA"), colour("9791F1", "dark")),
         "the date picker tint, as text on #3e3e42 in dark mode is #9791f1, 3.87:1"),
        ("the brand tint on the date picker's chevron", colour_set(APP_DATE_TINT, colour("484AAA"), colour("9791F1", "dark")),
         "the date picker tint, as text on #424245 in dark mode is #9791f1, 3.64:1"),
        ("the brand tint on today's disc", colour_set(APP_DATE_TINT, colour("484AAA"), colour("9791F1", "dark")),
         "the date picker tint, as text on #595967 in dark mode is #9791f1, 2.50:1"),
        ("a dark date picker tint of #aea9f4 on today's disc",
         colour_set(APP_DATE_TINT, colour("484AAA"), colour("AEA9F4", "dark")),
         "the date picker tint, as text on #595967 in dark mode is #aea9f4, 3.21:1"),
        ("a light date picker tint that is too light on today's disc",
         colour_set(APP_DATE_TINT, colour("8A8CD0"), colour("D4D2F9", "dark")),
         "the date picker tint, as text on #e5e5f5 in light mode is #8a8cd0"),
        ("a date picker tint without a dark colour", colour_set(APP_DATE_TINT, colour("484AAA")),
         "the date picker tint, as text on #3e3e42 in dark mode is #484aaa"),
        ("a missing date picker colour set", remove(f"{APP_DATE_TINT}/Contents.json"),
         "DatePickerTint.colorset/Contents.json is missing"),
        ("a date picker tint of #d4d2f9", colour_set(APP_DATE_TINT, colour("484AAA"), colour("D4D2F9", "dark")), None),
        ("a lighter date picker tint of #e5e4fc", colour_set(APP_DATE_TINT, colour("484AAA"), colour("E5E4FC", "dark")), None),
        # The brand accent is pinned exactly (#67): a value that still passes the contrast is a change too.
        ("a changed dark tint that still passes", colour_set(APP_TINT, colour("484AAA"), colour("A09BF3", "dark")),
         "AccentColor.colorset: the dark colour is #a09bf3, pinned to #9791f1"),
        ("the date picker's dark value as the brand tint", colour_set(APP_TINT, colour("484AAA"), colour("D4D2F9", "dark")),
         "AccentColor.colorset: the dark colour is #d4d2f9, pinned to #9791f1"),
        ("a changed light tint that still passes", colour_set(APP_TINT, colour("4A4CAC"), colour("9791F1", "dark")),
         "AccentColor.colorset: the light colour is #4a4cac, pinned to #484aaa"),
        ("a tint with one colour for both modes", colour_set(APP_TINT, colour("484AAA")),
         "AccentColor.colorset: the dark colour is #484aaa, pinned to #9791f1"),
        ("a changed fill in dark", colour_set(APP_FILL, colour("484AAA"), colour("464AA8", "dark")),
         "AccentFill.colorset: the dark colour is #464aa8, pinned to #484aaa"),
        ("a changed extension accent", colour_set(SHARE_FILL, colour("4A4CAC")),
         "DokumentumShare/Assets.xcassets/AccentColor.colorset: the light colour is #4a4cac, pinned to #484aaa"),
        ("a changed destructive fill (not pinned)", colour_set(APP_DESTRUCTIVE, colour("D60014")), None),
        # The colour's one file, and a modifier on every DatePicker.
        ("a missing date picker modifier file", remove(DATE_TINT_FILE), "DatePickerTint.swift is missing"),
        ("a modifier without the tint", write(DATE_TINT_FILE, FIXTURE_DATE_TINT_SWIFT.replace("content.tint(Color(.datePickerTint))", "content")),
         "needs exactly one `.tint(Color(.datePickerTint))`"),
        ("a modifier that tints on the Mac too", write(DATE_TINT_FILE, FIXTURE_DATE_TINT_SWIFT.replace("#if os(iOS)\n", "#if true\n")),
         "needs exactly one `.tint(Color(.datePickerTint))`, inside `#if os(iOS)`"),
        ("a modifier that tints twice", write(DATE_TINT_FILE, FIXTURE_DATE_TINT_SWIFT.replace(
            "content.tint(Color(.datePickerTint))", "content.tint(Color(.datePickerTint)).tint(Color(.datePickerTint))")),
         "needs exactly one `.tint(Color(.datePickerTint))`"),
        ("a modifier with another colour", write(DATE_TINT_FILE, FIXTURE_DATE_TINT_SWIFT.replace("Color(.datePickerTint)", "Color(.accentFill)")),
         "needs exactly one `.tint(Color(.datePickerTint))`"),
        ("a date picker without the modifier", view(picker), no_date_tint),
        ("a date picker with the modifier", view([*picker, "    .datePickerTint()"]), None),
        ("a date picker with other modifiers first", view([*picker, "    .disabled(x)", "    .padding()", "    .datePickerTint()"]), None),
        ("a date picker with the modifier on the sixth line",
         view([*picker, *["    .padding()"] * 5, "    .datePickerTint()"]), None),
        ("a date picker with the modifier after the window",
         view([*picker, *["    .padding()"] * 7, "    .datePickerTint()"]), no_date_tint),
        ("a date picker over several lines",
         view(["DatePicker(", "    \"Due\", selection: $d,", "    displayedComponents: .date", ")", "    .datePickerTint()"]), None),
        ("a date picker over several lines without the modifier",
         view(["DatePicker(", "    \"Due\", selection: $d,", "    displayedComponents: .date", ")", "    .padding()"]), no_date_tint),
        ("a date picker with a label closure and the modifier",
         view(["DatePicker(selection: $d) {", "    Text(verbatim: \"Date\")", "}", "    .datePickerTint()"]), None),
        ("a date picker with a label closure and a long label",
         view(["DatePicker(selection: $d) {", *["    Text(verbatim: \"x\")"] * 8, "}", "    .datePickerTint()"]), None),
        ("a date picker with a label closure without the modifier",
         view(["DatePicker(selection: $d) {", "    Text(verbatim: \"Date\")", "}", "    .padding()"]), no_date_tint),
        ("the next picker's modifier does not count",
         view([*picker, "VStack {}", *picker, "    .datePickerTint()"]), no_date_tint),
        ("two date pickers with the modifier",
         view([*picker, "    .datePickerTint()", *picker, "    .datePickerTint()"]), None),
        ("a DatePicker.init call without the modifier", view(["DatePicker.init(\"x\", selection: $d)"]), no_date_tint),
        ("a DatePicker.init call with the modifier", view(["DatePicker.init(\"x\", selection: $d)", "    .datePickerTint()"]), None),
        ("a DatePicker with generics without the modifier", view(["DatePicker<Text>(selection: $d) { Text(\"x\") }"]), no_date_tint),
        ("a DatePicker without a call", view(["typealias Picker = DatePicker"]), "not a call the check can read"),
        ("a DatePicker as a type of a stored property", view(["let make: DatePicker = x"]), "not a call the check can read"),
        ("a DatePicker in a comment", view(["// DatePicker(\"x\", selection: $d)"]), None),
        ("a DatePicker in a string", view(["Text(\"DatePicker(selection: $d)\")"]), None),
        ("a DatePickerStyle is no picker", view(["x.datePickerStyle(.compact)", "let s: DatePickerStyle? = nil"]), None),
        ("a date picker in the Sync lab without the modifier",
         write_deep("Dokumentum/Features/SyncLab/SyncLabView.swift",
                    "struct V: View {\n    var body: some View {\n        DatePicker(selection: $date) { Text(verbatim: \"Date\") }\n    }\n}\n"),
         no_date_tint),
        ("a date picker in the extension", share_view(["let a = DatePicker(selection: $d) { Text(\"x\") }"]),
         "a DatePicker in the extension"),
        ("the colour in a foreground style", view(["Text(\"x\")", "    .foregroundStyle(Color(.datePickerTint))"]), only_modifier),
        ("the colour as a tint on a button", view(["Button(\"x\") {}", "    .tint(Color(.datePickerTint))"]), only_modifier),
        ("the colour as Color.datePickerTint", view(["let c = Color.datePickerTint"]), only_modifier),
        ("the colour as UIColor.datePickerTint", view(["let c = UIColor.datePickerTint"]), only_modifier),
        ("the colour as ColorResource.datePickerTint", view(["let c = ColorResource.datePickerTint"]), only_modifier),
        ("the colour by name in Color", view(["Button(\"x\") {}", "    .foregroundStyle(Color(\"DatePickerTint\"))"]), only_modifier),
        ("the colour by name in UIColor", view(["let c = UIColor(named: \"datePickerTint\")"]), only_modifier),
        ("the colour by name in a multi-line string", view(["let c = \"\"\"", "DatePickerTint", "\"\"\""]), only_modifier),
        ("the colour by name in an interpolation", view(["let c = \"\\(Color(.datePickerTint))\""]), only_modifier),
        ("the modifier as a function reference", view(["let f = View.datePickerTint"]), only_modifier),
        ("the modifier called elsewhere", view(["Text(\"x\")", "    .datePickerTint()"]), None),
        ("the modifier called with spaces", view(["Text(\"x\")", "    .datePickerTint ( )"]), None),
        ("the colour in a comment", view(["// Color(.datePickerTint) is the date picker's"]), None),
        ("the colour in a block comment", view(["/* \"DatePickerTint\" */"]), None),
        ("the colour in the extension", share_view(["let c = Color(.datePickerTint)"]), only_modifier),
    ]
    # Every setting of the category fails in the xcconfig, on a target and on the project.
    for name in sorted(CAPABILITY_SETTINGS - {HARDENED_RUNTIME}):
        cases += [
            (f"xcconfig {name}", in_xcconfig(f"{name} = YES"), f"sets {name} = YES, which injects"),
            (f"target {name}", in_target(name), f"sets {name}, which injects"),
            (f"project {name}", in_project(name), f"sets {name}, which injects"),
        ]
    for description, mutate, expected in cases:
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            write_fixture(root)
            mutate(root)
            problems = check(root)
            if expected == "only the pins":
                assert all("pinned to" in problem for problem in problems), f"{description}: expected no problem but the pins, got {problems}"
            elif expected is None:
                assert not problems, f"{description}: expected no problem, got {problems}"
            else:
                assert any(expected in problem for problem in problems), \
                    f"{description}: expected {expected!r}, got {problems}"

    assert parse_plist('{a = "b \\" c"; d = (e, f, ); /* c */ g = {h = i;}; // end\n}') == \
        {"a": 'b " c', "d": ["e", "f"], "g": {"h": "i"}}
    assert parse_xcconfig("A[sdk=x*][arch=y] = 1\n// B = 2\n#include? \"C\"\nD =\nE = f // g\n") == \
        {"A": [("[sdk=x*][arch=y]", "1")], "D": [("", "")], "E": [("", "f")]}
    assert len(CAPABILITY_SETTINGS) == 25
    # `code_lines` with `keep_strings` blanks the comments only (the date picker's colour name in a string, #67).
    assert [line.rstrip() for line in code_lines('a("X") // "X"\nb = """\nY\n""" /* "Z" */', keep_strings=True)] == \
        ['a("X")', 'b = """', 'Y', '"""']
    assert [line.rstrip() for line in code_lines('a("X") // "X"')] == ["a(   )"]

    # The allow-list of a Mac button that cannot take the fill (pklnx/dokumentum-legacy#458): a listed button passes, a stale entry fails.
    def prominent_problems(files, allowed):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for name, text in files.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(text, encoding="utf-8")
            return check_prominent_fill(root, allowed)

    unfilled = {"Dokumentum/Features/V.swift": "Button(\"Done\", action: close)\n    .keyboardShortcut(.defaultAction)\n"}
    listed = [("Dokumentum/Features/V.swift", ".keyboardShortcut(.defaultAction)", "a reason")]
    assert prominent_problems(unfilled, []) != [], "an unlisted button without the fill passes"
    assert prominent_problems(unfilled, listed) == [], prominent_problems(unfilled, listed)
    assert any("matches no button" in problem for problem in prominent_problems({}, listed)), "a stale entry passes"
    assert any("matches no button" in problem for problem in prominent_problems(
        {"Dokumentum/Features/V.swift": unfilled["Dokumentum/Features/V.swift"] + "    .tint(Color(.accentFill))\n"},
        listed)), "an entry for a button that now has the fill passes"
    assert any("matches no button" in problem for problem in prominent_problems(
        {"Dokumentum/Features/W.swift": unfilled["Dokumentum/Features/V.swift"]}, listed)), "an entry of another file"
    assert UNFILLED_BUTTONS == [] or all(len(entry) == 3 for entry in UNFILLED_BUTTONS)
    post_clone_cases = self_test_post_clone()
    print(f"self-test passed ({len(cases) + 3 + post_clone_cases} cases)")


def main():
    problems = check(pathlib.Path.cwd())
    for problem in problems:
        print(f"error: {problem}")
    if not problems:
        print(f"{PROJECT}, {XCCONFIG}, the targets, the entitlements, the scheme, the test plans, the Xcode Cloud "
              "scripts, the model's imports, the app icon, the brand files, the accent's contrast, the prominent buttons' fill and the text-only files are fine")
    return 1 if problems else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
    else:
        sys.exit(main())
