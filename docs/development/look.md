# Look

The app icon, the accent colour and the assets.
The other topics: [index.md](./index.md).

## Look

The app icon and the accent colour (step 8, #2: decisions P3 and P4, part 2b in pklnx/dokumentum-legacy#184; the owl icon of pklnx/dokumentum-legacy#232, replaced by
the design system's symbol in pklnx/dokumentum-legacy#427).

**The app icon** is `Dokumentum/AppIcon.icon`, an Icon Composer bundle of text only: `icon.json` and five SVG layers in
`Assets/`. It shows two sheets of paper with text lines and a bookmark, indigo, the mark in
[`docs/brand/`](../brand/README.md). The layers are listed top first: bookmark, lines, fold, front sheet, back sheet.
`icon.json` shares one design between iOS and macOS (`"squares": "shared"`) and sets no `glass`, `lighting`, `shadow`
or `translucency` key: Icon Composer's defaults supply the glass and the soft shadow.
- **The layers are the design system's own files**, flat, unmodified copies from `pklnx/design-system` release `v0.4.0`
  (commit `e5978b5d7738ea1680495e4995d765af9e219673`, folder `project/assets/Logos/products/`), the same files that
  `docs/brand/README.md` names under "Source and rights": brand assets of pklnx, all rights reserved, used only
  unmodified. A notice file inside the bundle would break its "only layers" rule, so the notice is that README and this
  paragraph. Each layer is a 1024 canvas with one `<g transform="scale(10.24)">` around one `path` with a plain colour
  (`#484aaa` for bookmark, lines and fold, `#ffffff` for the sheets); the opacities are in `icon.json`.
- **`icon.json` sets the ground and the overrides only in `-specializations` lists**: the root `fill-specializations`
  holds the default ground gradient `#7d80dc` → `#484aaa` and the dark `#2a2a2e` → `#0f0f11` and tinted `#3a3a3e` →
  `#1a1a1c` overrides; the back layer's `opacity-specializations` holds 0.55, dark 0.533, tinted 0.35; the front
  layer's `fill-specializations` holds the default gradient `#ffffff` → `#eef0ff` (the layer file stays flat), dark
  `#7d80dc` → `#484aaa` and tinted `#f2f2f7` → `#b9b9c2`; bookmark, lines and fold hold dark `#ffffff` and tinted
  `#1a1a1c` (lines and fold keep a plain `opacity`, 0.32 and 0.2), the back layer dark `#7d80dc` and tinted `#ffffff`.
  **A plain `fill` or `opacity` next to a list of the same name can make `ictool` and `actool` ignore the list** (the
  dark ground would be Icon Composer's derived one): `check-project.py` fails on both forms together and pins the
  effective values, defaults and overrides. The tinted ground shows in no rendition (the system tint replaces it); it
  is set and pinned.
- **A new mark** is the maintainer's decision. It comes from the design system first; then the layers, `docs/brand/`
  and the pins in `scripts/check-project.py` (`ICON_SOURCE`, `ICON_LAYERS`, `ICON_LAYER_ORDER`, `ICON_GROUND`,
  `ICON_VALUES`, `BRAND_FILES`) are replaced together. The script pins the layers and the brand files by sha256; each
  layer's root has exactly the `viewBox`, `width` and `height` of the 1024 canvas, one group with exactly that
  `transform` and one path whose attributes are only `d`, `fill` and `transform`, with no `style`, nested group or
  `line`; `docs/brand/` holds exactly the README and the pinned files, and the README names the release and commit.
  Look at the result with Icon Composer's `ictool` (iOS, Default, Dark, TintedLight, TintedDark), and compare the Dark
  render's ground with the pin (a pixel near the top centre is about `#292a2e`; the derived ground is about
  `#1e1f1f`).
- **actool builds the renditions** at build time; none is in the repository. iOS: `Assets.car` with three 1024 × 1024
  `Icon Image` renditions (Any, Dark, Tintable) and a `MultiSized Image`, plus `AppIcon60x60@2x.png`. Mac:
  `Contents/Resources/AppIcon.icns` and `Assets.car`. The iOS Info.plist gets `CFBundleIconName = AppIcon` under
  `CFBundleIcons` → `CFBundlePrimaryIcon`, the Mac's at the top level, next to `CFBundleIconFile = AppIcon`
  (`xcrun assetutil --info <app>/Assets.car` lists them).
- The app icon is the app's only: `ASSETCATALOG_COMPILER_APPICON_NAME` resolves to `AppIcon` for the app target and
  empty for the others (actool fails on the extension's catalog otherwise). An `AppIcon.appiconset` must not come back:
  it would collide with the `.icon`.

**The accent has two roles** (P4). WCAG contrast ratios:

| Role | Light | Dark | Used by |
|---|---|---|---|
| **Tint**, `AccentColor` | `#484aaa` (indigo): 7.41:1 on `#ffffff`, 6.64:1 on `#f2f2f7` | `#9791f1` (periwinkle): 7.64:1 on `#000000`, 6.19:1 on `#1c1c1e`, 5.07:1 on `#2c2c2e` | tinted text and glyphs and the system controls on the iPhone (`.tint`, `Color.accentColor`) |
| **Date picker tint**, `DatePickerTint` (#67, part A of #45) | `#484aaa`, the tint's own: 6.46:1 measured on the open capsule `#efeff0` | `#d4d2f9` (the brand hue at lightness 0.90): 7.29:1 measured on the open capsule `#3e3e42` | only the four compact date pickers on the iPhone, `.datePickerTint()` (`Dokumentum/Platform/DatePickerTint.swift`): the capsule's text while the popover is open, the popover's chevron and today's number; **not** the Mac, **not** any other control. See "Date picker tint" below |
| **Fill**, `AccentFill` | `#484aaa`, white on it 7.41:1 | the same | only where white sits on the colour, all `Color(.accentFill)`: the restore swipe action (`TrashViews.swift`), the cleanup sheet's corner handles, a dot with a white ring (`PhotoCleanupView.swift`), and the prominent and default buttons: the three `.borderedProminent` buttons everywhere (`StoreRefusedView.swift`, `FallbackTakeoverNotice.swift`), and on the Mac the default and confirmation buttons too (archive export and import "Done" and confirm, the notes, matching rule and cleanup sheets' Save) |
| **Destructive fill**, `DestructiveFill` (pklnx/dokumentum-legacy#464) | `#d70015`, white on it 5.38:1 | the same | only a destructive swipe action, where white sits on the colour: "Move to Trash" (`TrashViews.swift`) and the saved view's "Delete" (`SavedViewRows.swift`), both `Color(.destructiveFill)`; what is white inside the fill, 5.38:1 measured on the iPhone simulator (iOS 27) in light and dark, is the icon for Move to Trash and the icon and the word for the saved view's Delete (see "What a swipe action draws" below). The system red it replaces: white on `#ff383c` 3.57:1 in light and on `#ff4245` 3.43:1 in dark (measured); published before iOS 27: `#ff3b30` / `#ff453a`, 3.55 / 3.41. The fill as a shape against the window (WCAG 1.4.11, 3:1): `#d70015` on `#ffffff` 5.38, `#f2f2f7` 4.83, `#000000` 3.90, `#1c1c1e` 3.16, `#2c2c2e` 2.59; the label identifies the action, as for the restore fill (`#484aaa` on `#2c2c2e` 1.88). The same red as `BarDestructive` in light (`PhotoCleanupView.swift`), which is text there |
| **Extension**, `DokumentumShare/Assets.xcassets/AccentColor` | `#484aaa`, white on it 7.41:1 | the same | the share sheet's prominent OK button, its only accent use, so it carries the fill |

The accent follows the design system's palette (pklnx/dokumentum-legacy#427): one hue per product, so the indigo icon has indigo controls
(before: tint `#6929c4` and dark `#be95ff`, fill `#8a3ffc`). `#9791f1` is the palette's interactive colour on dark; the
icon's tile top `#7d80dc` was rejected as the dark tint (3.98:1 on `#2c2c2e`, and white on it 3.50:1).

- `check-project.py` computes these ratios from the colour sets and fails `lint` below 4.5:1 (see [checks.md](./checks.md), "Checks"). The UISmoke
  audit does not see a closed swipe action; `TrashSmokeTests` measures the open one on the iPhone. The division of
  labour: the helper measures the capsule's own pixels — the list around it inside the element's frame, whose black
  reaches 4.5:1 on any light colour (review of pklnx/dokumentum-legacy#192), touches the frame's edge and is dropped (pklnx/dokumentum-legacy#276) — and asserts
  the measured ratio as well as the pixel count (pklnx/dokumentum-legacy#193); the call site keeps the pin of the fill, the app's own
  colour, which the helper cannot know, and which also covers the case the helper misreads: a surround that is the
  most common pixel is taken for the background. The corner handles were the tint at first; under their white ring
  the then dark tint `#be95ff` gave 2.35:1 (the palette's `#9791f1` would give 2.75:1), which the iPhone's audit
  reported as "Contrast failed".
- **The `.borderedProminent` buttons** (`StoreRefusedView.swift`, `FallbackTakeoverNotice.swift`) filled with the tint
  under a white label, which in dark was 2.75:1 with `#9791f1` (2.35:1 with the old tint). Since pklnx/dokumentum-legacy#458 each takes
  `.tint(Color(.accentFill))` after the style: white on `#484aaa`, 7.41:1 in light and dark. The share extension's
  button takes the extension's accent, which is the fill, 7.41:1, and stays as it is.
- **The Mac's default and confirmation buttons** (`.keyboardShortcut(.defaultAction)` and `placement:
  .confirmationAction` in `ArchiveExportViews.swift`, `ArchiveImportViews.swift`, `NotesEditor.swift`,
  `MatchingRuleSheet.swift`, `PhotoCleanupView.swift`) are drawn in the system accent with a white label, which with
  the default blue is 4.02:1 in light and 3.65:1 in dark (other accents: purple 4.13 / 3.52, pink 3.65 / 3.52, red
  3.55 / 3.41, orange 2.20 / 2.06, yellow 1.51 / 1.41, green 2.22 / 2.02; Apple's published iPhone values, a
  reference only). They take the same `.tint(Color(.accentFill))`, inside `#if os(macOS)` where the button is shared
  with the iPhone, whose confirmation items are system glass and stay. So the Mac's prominent and default buttons are
  the fill, 7.41:1, whatever the user's accent (the maintainer's decision of 2026-12-01). The fill against a dark
  window is below 3:1 (`#484aaa` on `#1c1c1e` 2.30:1, on `#2c2c2e` 1.88:1); the label identifies the button, and the
  same fill is the restore action's and the handles' colour. Not covered: system controls the app cannot colour, such
  as alerts and confirmation dialogs (an iPhone alert's buttons are grey capsules under a white or black label; a Mac
  alert's default button follows the system accent). The compact date pickers on the iPhone are covered by "Date picker tint" below.
- **Date picker tint (#67, part A of #45).** The iPhone's compact date picker draws its text in the tint only while its
  popover is open; closed, the date is primary text (white on `#3e3e42`, 10.65:1 in dark, measured in the plan of #45).
  Open, the capsule takes the tint, and so do the popover's chevron beside the month title and today's number on its
  disc. The brand tint in dark, `#9791f1`, is 3.87:1 on the capsule `#3e3e42`, 3.64:1 on the chevron's glass `#424245`
  and 2.85:1 on today's disc (`#515064`, measured); the maintainer's decision of 2026-12-04 is at least 4.5:1 for the
  picker and the brand accent unchanged everywhere else. So the four date pickers (`DocumentInfoView.swift` twice,
  `ReminderSettingsSection.swift`, the Debug sync lab's) take `.datePickerTint()`, which tints them with the colour set
  `DatePickerTint`: light `#484aaa` (the brand tint's value), dark `#d4d2f9`, the brand hue with its lightness raised to
  0.90 (option A of Q4 of #45; `#aea9f4`, lightness 0.81, was rejected: today's number measured 3.50:1 with it). The
  brand's colour sets are pinned exactly and the picker's colour has one use (`checks.md`, "The date picker's tint").
  Figures, measured on the iPhone 18 Pro simulator (iOS 27.0, German, 2026-12-04) by
  `EditingSmokeTests.testDatePickerTintIsReadableWhileOpen` with the shipped tint:

  | Element | Dark `#d4d2f9` | Light `#484aaa` |
  |---|---|---|
  | capsule text, open (`documentInfo.date`), gated at 4.5:1 | 7.29:1 on `#3e3e42` | 6.46:1 on `#efeff0` (the text `#484aa9`) |
  | chevron, date picker, cropped, gated at 4.5:1 | 6.87:1 on `#424244` | 7.34:1 on `#fefefe` |
  | chevron, due-date picker, cropped, gated at 4.5:1 | 6.86:1 on `#424245` | 7.34:1 on `#fefefe` |
  | today's number, due-date picker, **not gated** | 4.80:1 on the disc `#585865` | 5.95:1 on the disc `#e5e5f5` |

  The chevron is the trailing 17 pt of the button `DatePicker.Show`'s screenshot, the button's own text being white.
  The popover is glass, so what lies behind a tint element is not one grey: these are the figures of the elements
  measured, not of the popover. **The residual: today's number.** It sits on a disc the system fills with the tint at
  a low alpha over the glass, and the glass follows what lies under the popover, so its ratio depends on the cell
  today falls in, which moves with the day. It was measured on one cell, 4 December 2026 (Friday, row 1): 4.80:1 here,
  4.72:1 computed on the lightest disc pixel `#595967` (the plan of #45). **Estimated** by a model, not measured, about
  4.3 to 5.2:1 over the other cells (about 4.3 and 4.5 in rows 3 and 4, column 1, whose glass is lighter over the
  form's text, and up to about 6.0 in rows 2 and 5); under the toggle's green the glass reaches about `#617868` and the
  ratio there was not estimated. So where today falls on lighter glass, its ratio can be below 4.5:1, and no test
  gates it: the test pins its colour to the tint, which shows the modifier reaches the popover, and attaches the
  ratio, the disc and the text (`date-today-*`). The arrows, the weekday and day numbers and the selected day (a white
  disc with black text) are system-drawn and not tint. The tint is close to white (1.46:1 against white text), so
  the colour cue is weak; that is the cost of Q4's option A.
  **On the Mac the compact picker is unchanged**: it is a text field in the primary colour whose selected segment
  takes the system accent, and the modifier does nothing there (`DatePickerTint.swift`, `#if os(iOS)`).
- **On the Mac the app keeps the user's system accent** (P4's fallback). The Mac's document list draws the selected row
  in a colour the system derives from the accent, with white text. Measured on pklnx/dokumentum-legacy#184 with the then tint (`#6929c4`, dark `#be95ff`) as the Mac accent, not re-measured with `#9791f1`:
  `#5418a9` in light (white on it 10.09:1) but `#9671d1` in dark, where white reaches only 3.76:1. So
  `DOKUMENTUM_ACCENT_Dokumentum[sdk=macosx*]` is empty, the Mac app has no `NSAccentColorName`, and the brand shows
  on the Mac in the icon and in `AccentFill`. With the system accent (Multicolor, blue) the selection measured
  `#0064e1` in light (5.37:1) and `#0059d1` in dark (6.27:1). The sidebar's selection on macOS 27 is grey whatever the
  accent: black on `#d8d7d6` in light (14.61:1), white on `#4a4745` in dark (9.22:1).
  `SelectionContrastSmokeTests` (macOS) measures both selections on the rows' own screenshots in every UISmoke run;
  run it with `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE=dark` in the environment of `xcodebuild` for dark.
- A new use of the accent picks its role by what sits on it: text or a glyph on a background is the tint, white text
  or a white glyph on the colour is the fill. A prominent or default button is white on the colour, so it is the fill:
  `check-project.py` fails `lint` for a `.buttonStyle(` with "prominent" or a default or confirmation button that
  reaches the Mac without `.tint(Color(.accentFill))` in its modifier chain, for any `.tint(` argument other than the
  fill, `Color(.destructiveFill)` or `.primary`, and for a new `.white` colour (`checks.md`). It is a text pattern: it
  does not see a custom style, a white made another way, a style passed in as a parameter, a `modifiers` value held in
  a variable (`.keyboardShortcut(.return, modifiers: none)`) or the `.init(...)` forms
  (`.keyboardShortcut(.init(.return, modifiers: []))`), so those are measured by hand. It does see the forms of the
  default shortcut `.keyboardShortcut(.defaultAction)`, `KeyboardShortcut.defaultAction`, `.return`,
  `KeyEquivalent.return`, `"\r"` and `"\n"` with `modifiers: []` (also inside `KeyboardShortcut(...)`, with line
  breaks); `.keyboardShortcut(.return)` alone is Command-Return and is not a default button. For the Mac's buttons the
  fill counts only outside every `#if`, inside `#if os(macOS)` or in the `#else` of `#if os(iOS)`; a fill in
  `#if os(iOS)`, `#if !os(macOS)`, `#if canImport(UIKit)`, `#if DEBUG` or any other condition does not count, since it
  may not reach the Mac. A prominent button reaches both platforms, so only a fill outside every `#if` counts for it; a
  fill in both branches of a conditional is not recognised there (put it after the conditional).
- **Destructive swipe actions and red fills (pklnx/dokumentum-legacy#464).** The system draws a destructive swipe action as white on its
  red, 3.57:1 in light and 3.43:1 in dark (measured; table above), so a destructive swipe action is
  `.tint(Color(.destructiveFill))`, 5.38:1, and `check-project.py` fails `lint` for a `.swipeActions` block (bare,
  with arguments, or with a `content:` closure) with fewer `.tint(` than `Button(` or `Button {`, or none, for a
  swipe action tint other than `Color(.accentFill)` or `Color(.destructiveFill)` (`.primary` is white in dark), for a
  destructive one (`role: .destructive` or `role: ButtonRole.destructive`) without `Color(.destructiveFill)`, for
  `Color.red`, `UIColor.red`, `NSColor.red`, `systemRed`, and `.red` or `Color(.red)` as the argument of `.background(`,
  `.fill(`, `.backgroundStyle(`, `.listRowBackground(` or `.listRowSeparatorTint(` (also split over lines), for a red
  `.foregroundStyle(.red)` or `.foregroundColor(.red)` inside a `.background` view (its trailing closure, or its
  arguments: `.background(alignment: .center) { }`, a `content:` closure, a view argument), for a swipe action, a
  destructive role or such a fill in the share extension, and for `DestructiveFill` below 4.5:1 under white. Not seen: a button built in a helper outside the block (its tint is
  counted, its role is not), a custom `ButtonStyle` that draws red, a destructive `.borderedProminent` button tinted
  `Color(.accentFill)` (whether the role or the tint decides its fill is not established; the tree has none: it would
  pass rule 1), a red from `Color(red:...)`, a swipe action built in a helper of another file. Out of scope: system
  alerts, dialogs and menus (red text, drawn by the system) and the red warning glyphs (`.foregroundStyle(.red)`,
  next to primary text). The Mac's "Empty Trash" alert button: drawn by the system as red text on a pale red capsule,
  not a red fill with a white label (`5-empty-trash-asks`, light only: dark needs the Mac's global appearance, which
  no session changes; pklnx/dokumentum-legacy#464). On the Mac a trackpad swipe cannot be driven by XCUITest; it runs the same line as the
  iPhone's and is covered by the check.
- **What a swipe action draws on iOS 27 (pklnx/dokumentum-legacy#464, measured on the iPhone simulator, light and dark).** The layout depends
  on the row, not only on the label. On the document row a `Label` (title and icon) in a swipe action is drawn as the
  icon alone in the capsule, white on the fill: 5.38:1 on `#d70015` (Move to Trash) and 7.41:1 on `#484aaa` (Restore,
  the glyph's figure, as pklnx/dokumentum-legacy#458 measured), one component each. The title is drawn by the system below the capsule, in
  grey on the list: `#8a8a8e` on `#ffffff`, 3.44:1 in light, and `#8d8d93` on `#000000`, 6.36:1 in dark (pixel
  samples of the fix-round-2 screenshots, both actions, German). That caption is accepted as system-drawn, like the
  system's alerts and menus (maintainer, 2026-12-02): no public API tried moves it into the fill with the icon kept
  (`.labelStyle(.titleAndIcon)`, `.iconOnly`, a custom `LabelStyle`, `.foregroundStyle` on the title, the label or the
  button, `Button("…", systemImage:, role:)`, no destructive role, `.environment(\.colorScheme, .dark)`), and
  `.labelStyle(.titleOnly)`, which puts the word white in the fill, drops the icon. So both keep their icon
  (`TrashViews.swift`; the context menu is unchanged). On the saved view's sidebar row the system draws the icon and
  the word "Delete" side by side, both white in the fill, 5.38:1 (7 components in English, 10 in German, "Löschen"),
  from the same plain `Label` (`SavedViewRows.swift`). `UITestApp.assertSwipeActionFill` measures what is in the
  capsule and pins its background to the fill; for the saved view it also asks for at least 5 components (the icon is
  1), so the icon alone fails there (`ui-tests.md`).
  `UITestApp.assertFilledButton` measures the buttons in the UI tests and pins their background to the fill.

**Text only.** The repository holds no binary file: `check-project.py` fails `lint` when a tracked file has a NUL byte
in its first 8 KB, with no exceptions. The icon is SVG for this reason; screenshots and renders go on the PR or the
issue, never into the repository.
