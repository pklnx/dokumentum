# UI tests: accessibility and evidence

Accessibility identifiers and audits, and evidence screenshots. Until the split of `index.md` (pklnx/dokumentum-legacy#292) this was part of "Library UI".
The other topics: [index.md](./index.md).

**Accessibility.** Tests query identifiers (`AccessibilityID`), never localized text. Every sidebar row has
the count as its VoiceOver value ("3 documents"; Deadlines: "2 overdue or due soon"): on the Mac the rows are tagged labels, not
`NavigationLink`s, because a link exposes no value there. Such a label is a button to VoiceOver, so it has an
accessibility action that selects the row, as a click does. Document rows read as one sentence; their thumbnail is
decorative and hidden from VoiceOver
(`LibraryDocument.accessibilityLabel`). On the Mac they are tagged rows too, not links, for the same reason
the audit gave ("Unknown role" on a link's row, pklnx/dokumentum-legacy#82): a button to VoiceOver through its select action, which
selects the document. They have no button trait: the action alone makes the row a button, and without the action
the row has "Unknown role" with or without the trait (review of pklnx/dokumentum-legacy#88, pklnx/dokumentum-legacy#89).
The Mac document list is named by its navigation title ("Inbox"). The Mac placeholders ("No document selected",
"Inbox empty", "Still downloading" and the others) are `PlaceholderView`, not `ContentUnavailableView`: the
system view's title is secondary (3.11:1 on white in light mode) and it gives VoiceOver its symbol and title as
one element. `PlaceholderView` keeps the system view's positions, fonts and weights, draws the title and the
description in the primary colour (pklnx/dokumentum-legacy#82, maintainer decision P1; pklnx/dokumentum-legacy#89, maintainer decision of 2026-11-11), hides
the symbol from VoiceOver, puts the identifier on the title and `<identifier>.description` on the description
(pklnx/dokumentum-legacy#82, P2; pklnx/dokumentum-legacy#89). The iPhone keeps `ContentUnavailableView`, whose title is already primary.

The audit cannot guard the placeholders' contrast. In light it reports "Contrast failed" on the regular-weight
15 pt description whatever its colour: `.primary`, `.secondary`, black and `labelColor` all fail, the medium and
semibold weights pass (measured in the plan of pklnx/dokumentum-legacy#89; `.primary` again in its PR, while in dark it passes). The UI tests therefore measure the text
contrast of the placeholders' titles and descriptions from each element's own screenshot
(`UITestApp.assertTextContrast`, on the element's own pixels since pklnx/dokumentum-legacy#276: the background is the most common pixel,
the content every pixel at 1.3:1 or more against it, and content connected to the frame's edge is dropped — the
desktop behind the window's rounded corner, the list around a capsule or a selected row, a clipped neighbour. The
text is the farthest pixel of what is kept; its ratio must reach 4.5:1 (pklnx/dokumentum-legacy#193), at least 10 kept pixels must reach
it, and at least half of the kept components of 4 px or more must hold a pixel that reaches it, so one dark icon
inside a label does not carry faint text; with no kept component of 4 px or more the rule has no voter and passes
(the ratio and the pixel count still apply). Dropped content is judged too (pklnx/dokumentum-legacy#287): the pixels in dropped components
no larger than a tenth of the frame (text joined to the edge, as opposed to a surround) are set against the kept
pixels, and a dropped share above 0.5 fails (exactly 0.5 passes), so faint text joined to the edge cannot hide behind
a dark inner icon. Only faint components count (pklnx/dokumentum-legacy#356): a dropped component with 10 or more pixels at 4.5:1 or more
is strong text that joined the edge, as the Mac's one-line note in dark, whose glyph halos join the first glyph at
the edge, and it is not counted (the floor of 10 is the one for kept text; the smallest strong dropped component
measured had 16). Faint text joined to the edge has no pixel at 4.5:1 and counts as before. Measured on the iPhone
(full `UISmoke`, iPhone 18 Pro, iOS 27.0, light, 2026-11-21), the largest
share is 0.37 in English and 0.30 in German, both on `archiveImport.progress`, then 0.22 and 0.17 on
`archiveExport.progress`. Those figures were the progress bar's fill: x 0 to 224, the bottom 10 to 12 rows, in
the app's accent at 7.7 to 8.0:1. It is strong, so the new rule exempts it; the track is 1.27:1 and is not content,
and the label is 21:1 and clear of the edge. After pklnx/dokumentum-legacy#356 the same three elements measure 0.00 there
(`ArchiveExportSmokeTests` and
`ArchiveImportSmokeTests`, iPhone 18 Pro, iOS 27.0, light, serial, 2026-11-21, call sites unchanged, band 0): their
dropped components, 2241 to 2684 px, hold 10 or more pixels at 4.5:1 and are no longer counted. The iPhone's dark
bar is measured too (iPhone 18 Pro, iOS 27.0, English, 2026-11-21): the fill is 5.7 to 5.9:1, the track is 1.5:1
and joins the fill into one component larger than a tenth of the frame, so the bar counts as bulk and is never
counted; the share is 0.00 before and after pklnx/dokumentum-legacy#356. The restore swipe action's
0.88 (English) and 0.89 (German) is the list around its capsule, which is dropped in pieces, so that call site
turns the check off and pins the fill instead; the Mac's selection check turns it off too. A frame with nothing
clear of its edge fails.

What remains: text touching the frame's edge is dropped with it, and passes where the dropped share stays at or
under 0.5; faint text joined into a component larger than a tenth of the frame counts as bulk and is never counted;
an inner icon or thumbnail can supply the farthest pixel, so the printed ratio is an upper bound there; and where
the surround, not the element's fill, is the most common pixel, the background is misread, which a call site that
knows its fill pins; and a dropped component that mixes strong and faint pixels counts as strong (it has 10 pixels
at 4.5:1), so faint text joined to strong text at the edge is not counted. `TextContrastTests` holds these cases on
synthetic bitmaps, the band and the guard included).

The Mac's progress frames and the band (pklnx/dokumentum-legacy#356). A `ProgressView` is one AX progress indicator with no text child,
so the screenshot of `archiveExport.progress` and `archiveImport.progress` (480 and 520 px wide, 35 px high at 1×)
holds the label and the bar. The bar's fill starts at the frame's edge and never reaches 4.5:1 (#007aff is 4.02:1 on
white and 3.65 to 3.75:1 on the dark sheet), so it was dropped as faint small content: 844 px for the export and 916
for the import, in every setting, and in dark the track's edge rows add 370 to 400 px (1.28 to 1.36:1, across the
1.3 content threshold). The label measured 14.94:1 in light and 10.9 to 11.2:1 in dark in every run, so only the
dropped share failed. Measured on `main` after pklnx/dokumentum-legacy#357 (one run per cell, unsigned build, dropped share, F fails above
0.5), and 0.00 in every cell after pklnx/dokumentum-legacy#356:

| Element (test) | en light | en dark | de light | de dark |
|---|---|---|---|---|
| `archiveExport.progress` | 0.53 F | 0.66 F | 0.45 | 0.60 F |
| `archiveImport.progress` (check) | 0.68 F | 0.78 F | 0.65 F | 0.70 F |
| `archiveImport.progress` (import) | 0.67 F | 0.74 F | 0.63 F | 0.68 F |
| `archiveExport.running` (two windows) | 0.23 | 0.63 F | 0.00 | 0.33 |

The bar adds an almost fixed dropped count, so the share depends on the kept text: German export text is longer and
passed in light, "Checking archive…" is short and was the worst. Neither change is enough alone: the strong-component
rule alone fixes `running` (0.63 to 0.00) and leaves all 11 progress frames failing (0.53 to 0.76), the band alone
fixes the progress frames (0.00 to 0.29) and leaves `running` at 0.63.

`assertTextContrast(excludingBottom:)` is the band: points cut from the foot of the screenshot before measuring,
scaled by the screenshot's width over the frame's width. The three progress calls pass `UITestApp.progressBarBand`,
17 pt on the Mac and 0 on the iPhone, whose calls are unchanged. On the Mac the label ends at row 14, rows 15 to 20 are
empty and the bar is rows 21 to 28, so a band of 14 to 19 pt works (below 14 the bar's top row stays, from 20 on the
descender row is cut); 17 leaves 3 pt of margin on one side and 2 on the other. A band as tall as the frame or taller
fails with a message. When the band is above 0, a guard fails the check if the last row left holds content (1.3:1
or more), which catches a band that slices the label or leaves the bar; at band 0 the guard is off, because a frame
as tall as its text has content in its last row. The band is a fixed cut, not a colour filter: the accent is user-set
and links share it, and a fixed band fails loudly when the layout changes. Before measuring, the three calls wait
until the progress's value is a number (not "above 0": a run can start at "0 of n"); the export reads 0.2222… in hold
mode. The indeterminate layout was not measured. If it differs, the guard or the ratio check fails loudly, never
silently; if it also reports a number, the wait does nothing, and that loud failure is the real protection.

`LibrarySmokeTests` measures
"Still downloading" and
"This PDF cannot be shown", `SampleDocumentsSmokeTests` "No documents", `ScanSmokeTests` "Inbox empty" and "No
document selected" before the cleanup sheet covers them (pklnx/dokumentum-legacy#256), and `EditingSmokeTests` a note's Markdown link in
the info panel, whose contrast the audit accepts on the Mac (pklnx/dokumentum-legacy#258). The descriptions'
`documentDetail.*.description` identifiers start with an app prefix, so an audit added later in one of these
states would fail in light on that false positive instead of only listing it.

`LibrarySmokeTests` runs `performAccessibilityAudit(for: .all)` (`UITestApp.auditAccessibility`): an issue on
an element with one of the app's identifiers fails the test, the others are listed in an `audit-…` text
attachment of the run. The accepted issues are one list per device in `UITestApp.acceptedAuditIssues`, and the
lists below enumerate them; two iPhone entries are named only here: the settings sheet's "Done" (`settings.done`,
the same system toolbar button as the cleanup sheet's Cancel and Save, for Dynamic Type and contrast;
`LibrarySmokeTests` measures its contrast in every run, 19.66:1 in light (#000000 on #f7f7fc) and 11.35:1 in
dark (#ffffff on #3a3a3c), pklnx/dokumentum-legacy#139) and "Text clipped" on the settings' availability note
(`settings.suggestions.availability`: it wraps in full at AccessibilityXXXL, checked on screenshots; the audit
reports the same on the app's wrapping texts without an identifier, pklnx/dokumentum-legacy#139). Each matches the
exact identifier, audit type and description; any other issue on the same element still fails. An accepted
issue is listed in the attachment as `ACCEPTED (<reason>)`, and one the audit did not report in that run as
`ACCEPTED, not reported`, without failing, because the audit is not fully stable.
- `sidebar.syncOff`, contrast, "Contrast failed": text on the `.bar` material. The lowest measured contrast is
  7.34:1 in light (pklnx/dokumentum-legacy#74) and 10.35:1 in dark (pklnx/dokumentum-legacy#82), on window PNGs. The bar is translucent, so the values depend
  on what lies behind the window. The audit fails text over the material whatever its contrast; the background
  stays (pklnx/dokumentum-legacy#74, maintainer decision 4).
- `import.menu`, action, "Action is missing": the AppKit toolbar menu button that a SwiftUI `Menu` becomes.
  None of the 13 SwiftUI variants tried passes (pklnx/dokumentum-legacy#82). VoiceOver opening the menu: not verified, pklnx/dokumentum-legacy#3 Done-when.
- `cleanup.filter`, action, "Action is missing": the cleanup sheet's Filter menu, also a SwiftUI `Menu`; a
  pop-up `Picker` in its place is reported the same (pklnx/dokumentum-legacy#112). `ScanSmokeTests` audits the sheet on both devices;
  its corner handles are steppers and its page an image for VoiceOver, so they have known roles. The menu's
  VoiceOver name is its label's title, "Filter": the iPhone's element has it as its label, the Mac's AppKit menu
  button as its title (its label is empty, which is why the audit lists the issue with an empty label);
  `ScanSmokeTests` asserts both. The visible title gives that name already; the menu's `.accessibilityLabel`
  keeps it when the label is only a symbol, whose own name is read otherwise ("Bearbeiten" for
  `slider.horizontal.3`, measured on both devices, pklnx/dokumentum-legacy#136).
- `documentList.empty` and `documentDetail.noSelection`, contrast, "Contrast failed": the "Inbox empty" and "No
  document selected" placeholders behind the cleanup sheet (pklnx/dokumentum-legacy#256). The audit measures the occluding sheet's pixels
  where the hidden titles lie (their frames straddle the sheet's material and the synthetic photo's dark desk), so
  light failed them and dark passed at pklnx/dokumentum-legacy#256's window frame, as on the release runners (pklnx/dokumentum-legacy#173), and the verdict
  depends on the persisted frame (below); the audit reports the two covered
  placeholders one after the other, so pklnx/dokumentum-legacy#256's issue text showed only the first. `documentList.empty` is the
  identifier of all four list placeholders, and the cleanup audit is the only one that can see one;
  `documentDetail.noSelection` unoccluded passes the audit (`LibrarySmokeTests` and `SearchSmokeTests` audit it).
  `ScanSmokeTests` measures both titles' contrast in every run, before the sheet opens.
- `documentList.empty`, contrast, "Contrast nearly passed" (pklnx/dokumentum-legacy#383): the same covered placeholder, and again the audit
  measures the sheet's and photo's pixels, not the title (the element's own screenshot is a gradient). At the saved
  window frame, for example 1100×853, the audit reports it so in light and in dark, where pklnx/dokumentum-legacy#256's frame (1112×917)
  gave "failed" in light; the saved frame changes between runs (1100×720 and 1100×853 seen), and at 1100×720 the
  audit reported neither verdict; which pixels lie under the hidden title, and so the verdict and the appearance,
  depend on that frame. The two entries together accept every contrast verdict on `documentList.empty`.
  The title measured 14.94:1 in light (#272727 on #ffffff) and 10.74:1 in dark (#dfdede on #2c2929) before the sheet
  opened, and `ScanSmokeTests` measures it in every run. The cleanup audit is still the only Mac audit that can see a
  list placeholder. `documentDetail.noSelection` was not reported as "nearly passed" in either appearance: in light as
  "failed" (accepted above), in dark not at all.
- `settings.suggestions.availability`, contrast, "Contrast failed": the settings' availability note (pklnx/dokumentum-legacy#139),
  primary text in callout medium on the grouped form, its symbol hidden from VoiceOver. In light the audit fails it
  for "getting ready" and passes the same element for "turned off"; measured 14.13:1 in light (#262626 on #f7f7f7)
  and 10.14:1 in dark on its own screenshot. `LibrarySmokeTests` measures it in every run (`assertTextContrast`).
- `settings.reminders.footnote`, contrast, "Contrast failed": the "Reminders" section's footnote on what a reminder
  shows (pklnx/dokumentum-legacy#224), primary text in callout medium in the grouped form's footer, as the other sections' footnotes. The
  audit failed it in both runs of the section's own Settings tab (the maintainer decision on PR pklnx/dokumentum-legacy#231) and passed it
  in the one form before the tabs; measured 10.48:1 in dark (#dfdfdf on #2c2c2c) on its own screenshot, twice.
  `LibrarySmokeTests` measures it in every run (`assertTextContrast`).

On the iPhone (pklnx/dokumentum-legacy#136):
- `cleanup.cancel` and `cleanup.save`, contrast, "Contrast failed": the sheet's system toolbar buttons, a glass
  capsule with no tint, font or background of ours. Measured on the element's screenshot: 20.65:1 in light
  (#000000 on #fdfdfd) and 11.18:1 in dark (#ffffff on #3b3b3d). `ScanSmokeTests` measures both buttons in every
  run (`assertTextContrast`), which asserts the measured ratio as well as the pixel count (pklnx/dokumentum-legacy#193), so a real loss
  of contrast still fails. The capsule's own colour is not pinned: it is the system's glass, varying with the
  appearance and with the bar's content behind (#fdfdfd and #f8f7fc in light, #3b3b3d and #3a3a3c in dark), so a
  pin would break on the next OS render change. No crop is needed: what lies around the capsule inside the
  button's frame is connected to the frame's edge and is not measured (pklnx/dokumentum-legacy#276), so it cannot carry the pixel count
  the way the black list did for the restore swipe action (pklnx/dokumentum-legacy#192); the colour the app can change on these buttons
  is the label's, which fails both the ratio and the count.
- `cleanup.cancel` and `cleanup.save`, Dynamic Type, "Dynamic Type font sizes are partially unsupported": the same
  system buttons; navigation bar buttons cap their text size and offer the large content viewer instead.
- `cleanup.corner.*` (four), contrast, "Contrast nearly passed": the corner handles, an accent dot with a white
  ring over the photo and no text; what lies behind them depends on the photo.
- The cleanup bar's labels (pklnx/dokumentum-legacy#153) are not accepted, except one: `BarLabelStyle` gives each title an identifier of its own
  (`cleanup.rotate.label`, `.filter.label`, `.edges.label`, `.remove.label`) because the audit reports a label as an
  element apart from its button, and judges it only with an app identifier. Before, it listed "Drehen" and "Seite
  entfernen" as "Contrast nearly passed" and "Ganze Seite" and "Seite entfernen" as "Text clipped" without failing. The
  style draws symbol and title in the accent (7.41:1 in light, 6.19:1 in dark) and "Remove Page" in a darker red, the
  asset `BarDestructive` (the system red, #ff383c, fails: 3.57:1 in light): #d70015 in light (5.38:1) and #ff6961 in
  dark (6.03:1 on #1c1c1e; #d70015 there would be 3.16:1). It lets the title wrap to as many lines as it needs.
  `ScanSmokeTests` measures the four titles with `assertTextContrast` on the iPhone in every run and audits the sheet.
  The audit reported `cleanup.rotate.label` "Contrast nearly passed" in every light run (4 of 4) and in no dark run
  (0 of 5), although the title measures 7.41:1, so that one identifier is accepted for that one issue
  (`UITestApp.acceptedAuditIssues`); `assertTextContrast` is the gate. The filter, edges and remove titles were never
  reported and are not accepted.
- The style reads `isEnabled` and draws a disabled bar in the secondary colour, because its explicit colour would
  otherwise hide the disabled state. The disabled look is exempt from 4.5:1 on purpose (WCAG 2, 1.4.3, leaves inactive
  controls out); the check is only that it differs from the enabled look and is dimmer. `testCleanupBarLabelsDimWhenDisabled`
  removes both pages, which disables the whole bar, and requires each title's measured text colour to differ from its
  enabled colour and its ratio to be lower than the enabled one (strictly, no offset: the margins can be small, 0.09 at
  the smallest, dark remove, 5.94 against 6.03); without the `isEnabled` handling it fails.
- At AccessibilityXXXL the titles hyphenate mid-word ("Dre-hen", "Seite ent-fer-nen") and the symbols do not line up.
  It is readable and the test passes there; a follow-up if it needs polish.

On the iPhone, with the matching rules (pklnx/dokumentum-legacy#200; `EditingSmokeTests` audits the rule sheet and the settings after a run):
- `matching.cancel` and `matching.save`, contrast "Contrast failed" and Dynamic Type "partially unsupported": the rule
  sheet's system toolbar buttons, as the cleanup sheet's. Measured on the element's screenshot in every run: 19.70:1
  in light (#000000 on #f8f7fc) and 11.18:1 in dark (#ffffff on #3b3b3d), both buttons in each.
- `matching.error`, "Text clipped": the line under the pattern field, laid out as the availability note.

With the notes (pklnx/dokumentum-legacy#243; `EditingSmokeTests` audits the notes editor on the iPhone and the info panel with a note on the
Mac; on the iPhone an audit of the whole Info sheet reports its older controls one by one, the title field "Text
clipped", "Add Deadline" and "Done" Dynamic Type, which is a follow-up):
- `notesEditor.cancel` and `notesEditor.save`, contrast "Contrast failed" and Dynamic Type "partially unsupported": the
  editor's system toolbar buttons, as the rule sheet's; `EditingSmokeTests` measures both in every run: 20.65:1 in
  light (#000000 on #fdfdfd) and 11.18:1 in dark (#ffffff on #3b3b3d).
- `notesEditor.hint`, "Text clipped": the Markdown line under the editor, footnote text that wraps; it shows in full
  on the `notes-editor` screenshot.
- `documentInfo.correspondent` and `documentInfo.documentType` (the Mac), "Action is missing": the info panel's menu
  pickers, drawn by AppKit as pop-up buttons, as `settings.reminders.lead.3`; reported whenever an audit sees the panel
  open, which the notes step's audit is the first to do. VoiceOver opening them is not verified.
- `documentInfo.serialNumber.menu` (the Mac), "Action is missing": the info panel's archive serial number menu (pklnx/dokumentum-legacy#14,
  part 3), a SwiftUI `Menu` whose AppKit menu button the audit reports as it does `import.menu` and `cleanup.filter`;
  `EditingSmokeTests`' `serial-number` audit sees it. VoiceOver opening it is not verified.
- `documentInfo.notes` (the Mac), contrast, "Contrast failed": the rendered note in the info panel (pklnx/dokumentum-legacy#258), whose
  Markdown links in the accent blue measure about 4.69:1 in dark (#419cff on #322f2e), above WCAG's 4.5:1, which the
  audit nevertheless fails there, as on earlier elements (pklnx/dokumentum-legacy#89, pklnx/dokumentum-legacy#123); `EditingSmokeTests` measures the link itself in
  every run, in both appearances. The acceptance covers the whole notes text, plain text included, of which only the
  links are measured: the plain text is the unstyled system primary (13.28:1 in dark) and no measurement guard is
  possible on this element — on the section, the plain text's own pixels would carry the pass. The notes audit is today
  the only macOS audit that sees a notes section (the panel is closed before every later audit, and no other test opens
  the info panel of a document with a note; the one sample with a note, the car insurance, never has its panel opened).
- On the Mac the notes editor is a sheet and is not audited: an audit of a sheet covers the window it dims, and the
  detail's due-date bar behind it failed "Contrast failed" only because of the dimming.
- `settings.matching.result` and `settings.matching.apply`, Dynamic Type "partially unsupported": the result line was
  reported as a verbatim text, as localized texts and in a stack alike, and in one run the system's own Form button
  above it instead. Both use text styles that follow Dynamic Type.
- `settings.suggestions.privacy`, "Text clipped": reported first once the "Matching" section made the settings form
  longer than the screen, while the statement shows in full on the run's screenshot.
- `settings.reminders.lead.3` (the Mac), "Action is missing": the "Reminders" lead-time picker, SwiftUI's own `Picker`
  in a grouped `Form`, drawn by AppKit as a pop-up button; VoiceOver opening it is not verified.
- `settings.reminders.status.authorized`, Dynamic Type "unsupported" and "Text clipped" (pklnx/dokumentum-legacy#12, part 3;
  `LibrarySmokeTests` audits the "Reminders" section, which UI tests show only allowed): the status line was reported
  as the row's own text, in a stack with its button, and laid out as the availability note (a hidden symbol and the
  text in a stack) alike; it is primary callout medium text, a style that follows Dynamic Type, and wraps in full on
  the screenshot `18-settings-reminders`. Not looked at in a large size: `LibrarySmokeTests` at AccessibilityXL stops
  earlier, at the Scanned receipt row.
- `archiveExport.start`, Dynamic Type "unsupported", "Text clipped" and, in dark, "Contrast failed" (pklnx/dokumentum-legacy#17, part 2,
  pklnx/dokumentum-legacy#270): the settings' "Export Archive", a plain Form button with the default text style, like
  `settings.matching.apply`. Reported only while the "Backup" section is the last thing in the form (it cannot scroll
  higher); the same button passes after a result with lists below it, and it grows and wraps on
  `ArchiveExportSmokeTests`' AccessibilityXXXL screenshots. For the contrast the audit's element screenshot showed only
  the black below the form, not the button; `ArchiveExportSmokeTests` measures the button before every audit. The export's
  iPhone audits are scoped to `archiveExport.*` (`auditAccessibility(scope:)`): at the end of the settings the audit
  also reported "Contrast failed" on the "Reminders" rows, measured under the translucent navigation bar, which
  `LibrarySmokeTests` audits in their own position. The running progress is measured, not audited: its audit could not
  finish in two runs of three ("Failed to get matching snapshot").
  - `archiveExport.withoutPDF`, "Contrast nearly passed" (pklnx/dokumentum-legacy#283), is accepted: the result's "Without PDF" heading is
    the system's own section header, on which the app sets no colour, and measures 3.29:1 in light (#85858b on
    #f2f2f7, iOS 27.0), below 4.5:1 (5.94:1 in dark for the same style). With the contrast check back, the audit
    reported it at rest in one run of five (English, light). The test measures the heading in every run against a
    floor of 3:1. The maintainer keeps the system's colour for section headings (2026-11-17).
- The backup import (pklnx/dokumentum-legacy#268, part 2, pklnx/dokumentum-legacy#283) adds no accepted issue. `ArchiveImportSmokeTests` measures the contrast of
  the texts of every state a test reaches on both devices, and audits the iPhone's summary and result where sections follow the import's
  rows, scoped to `archiveImport.*`, **without the audit's contrast check** (`auditAccessibility(excluding:)`) and
  after the window has come to rest (`waitUntilWindowSettles`). Why:
  - Contrast: in light the audit reported plain primary text on a white row ("Tax", "Stadtwerke Musterstadt"), the
    system's section headings and the accent's buttons "Contrast failed" or "Contrast nearly passed" in one run and
    not in the next, on screens at rest that showed each element in full (seven runs of 2026-11-17; none in dark).
    With the check back in the audit and one such row accepted, the next run reported another plain row (21:1), so
    accepting identifiers does not hold; the check stays out of these audits (maintainer, 2026-11-17).
  - Instead, on the iPhone the test measures "Import Archive", the summary's "Import" and "Cancel", a row of an
    existing record and the note below them at 4.5:1, and every list's heading. The headings are the system's own
    section headers (the app sets no colour on them) and measure 3.29:1 in light (#85858b on #f2f2f7, iOS 27.0);
    their floor in the test is 3:1, so only a heading fainter than the system's fails. The failed end (`failed`), the
    cancelled end with lists (`cancelledLists`, headings and a row of the damaged list) and the unresolved line
    (`unresolved`) are reached by modes of their own and measured (the damaged row of both ends by `assertLists`,
    on the iPhone); the import's Cancel while it runs and a row of an existing document type are measured too (the
    type's row exists on the Mac as well, its contrast is measured on the iPhone).
  - The short states (a plain summary, the blocked gate, a refusal, the cancellation, a result without lists) are not
    audited: there the "Backup" section is the last thing in the settings, and the audit reported Dynamic Type
    "unsupported" and "Text clipped" on whichever row stood there (`archiveImport.start`, `.cancel`, `.result`,
    `.refused`), in English and not in German, as pklnx/dokumentum-legacy#270 found for "Export Archive".
  - The summary is audited as it appears, before any scrolling: scrolled so that the warning showed in full, the
    audit reported the Dynamic Type of the summary's "Import" and "Cancel" (plain Form buttons) "partially
    unsupported", in two runs. At AccessibilityXXXL the settings are several screens long (the Spotlight switch row
    alone is 341 pt high, its privacy text 481 pt), and the first run of pklnx/dokumentum-legacy#302 (German) stopped in `startImport`
    after 40 slow swipes.
    Cause and fix (pklnx/dokumentum-legacy#306): a swipe from the middle of the form starts on the compact time picker of the reminders
    ("At 9:00 AM") at that size, and the form does not scroll. `reveal` now drags along the left margin, two thirds
    of the window's height at a time, with 70 tries instead of 40, when `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE` (the
    test reads it without the prefix) begins with `Accessibility`; the other sizes keep the swipe. `ArchiveImportSmokeTests` ran at AccessibilityXXXL
    in English, light, iPhone 18 Pro, iOS 27.0, 2026-11-20: the whole suite passed except one test that read the
    export row's state while the form had not created it (fixed; it passed on its own run). At that size a test
    takes 1 to 14 minutes (`testImportListsWhatItDid` 14: every list's heading and row is revealed), so the run is
    for an occasional look, not for every PR.
    Outcome of the look: nothing of the import is cut off. "Import Archive", the summary's counts, the warning, the
    result's line, every list's heading and row, the failed and the cancelled end's line, the refusals and the
    progress all wrap to as many lines as they need and show in full (screenshots `import-1-settings`,
    `import-3-summary-warning`, `import-5a-progress`, `import-6` to `6e`, `import-8-refused-*`, `import-9-failed`,
    `import-9b-cancelled-lists`, each with the suffix `-accessibilityxxxl-en`). The damaged rows under the failed
    and the cancelled end are revealed and their contrast measured by `assertLists`, but no screenshot shows them in
    full;
    a long heading such as "Damaged, not imported (1)" takes two lines. The audits of the summary and
    the result found nothing under `archiveImport.*`; what they list from elsewhere in the settings (Dynamic Type
    unsupported, Text clipped with no identifier, the accepted entries) is the settings' own and out of the import's
    scope.
  - `ArchiveExportSmokeTests` now waits for the window to rest before each audit and scrolls back to "Export
    Archive" before it audits its lists; its audits keep every check, contrast included. With the import's row and
    text in the section, its audits had reported "Contrast nearly passed" on "Export Archive" right after Cancel,
    "Dynamic Type unsupported" on the last list's row at the screen's foot, and "Contrast failed" on the "Without
    PDF" heading, each in some runs only.
  - At AccessibilityXXXL (pklnx/dokumentum-legacy#280) the long result lies between the button and the lists, and the lazy form creates only
    what is near the visible part: after revealing a list's row "Export Archive" was no longer in the tree
    (`archiveExport.start did not appear`), and from the button the list's row was not. `testExportListsTheDocumentsWithoutPDFOrText`
    now scrolls up to the button before it scrolls to it (a drag along the left margin at that size, as pklnx/dokumentum-legacy#306), brings the
    list's row into view for its two contrast measurements when it is not there, and scrolls back to the button for the
    audit. It passed at AccessibilityXXXL (English, light, iPhone 18 Pro, iOS 27.0, 2026-11-21) and at the default size.
- The iPhone's settings audits in `LibrarySmokeTests` (pklnx/dokumentum-legacy#285): the audit scrolls the settings sheet itself, to its end,
  whatever position the test left it in. Since pklnx/dokumentum-legacy#279 that end is the "Backup" section, so the "Reminders" footnote stood
  with its first line under the translucent navigation bar, and on main the audit failed the test on
  `settings.reminders.footnote` ("Text clipped" in German, 131072; "Contrast failed" is the same kind of issue on the
  bar's material). That was seen in German, in light; in English the audit reported the contrast on
  `settings.reminders.status.authorized`, the status line, which then stands under the bar. The test's own position
  before the audit (`18-settings-reminders`) shows the footnote in full. So `settings.reminders.footnote` is accepted on
  the iPhone for "Text clipped" and "Contrast failed", `settings.reminders.status.authorized` for "Contrast failed",
  and only while the element's top lies above the navigation bar's bottom edge
  (`AcceptedAuditIssue.onlyUnderNavigationBar`): the same issue on an element in full view still fails. "Under the
  bar" reaches 24 pt below its bottom edge (`AcceptedAuditIssue.underBarMargin`, pklnx/dokumentum-legacy#287): in English the audit leaves
  the footnote 18.33 pt below the sheet's bar (frame top 150.33, bar bottom 132), in full view, with crisp black text
  from its first line and a flat background from the bar's edge, so it is not the bar's scroll-edge effect; the audit
  reported its contrast in some English runs and not in others (2 of 3 in the review's runs; 0 of 3, 8 of 8 and 0 of
  3 in the fix runs), so the issue is accepted there and the full-view measurement before the audit is the check. In
  German the footnote's top is 127.33, above the edge. The bar is the front one (the hittable bar that starts lowest,
  the sheet's own, not the maximum over all bars), an element with an empty frame is never under it, and the audit's
  attachment lists every bar's frame and, for an element accepted by position, its own. The test also
  measures contrast with `assertTextContrast`, at its own position before the audit: both Reminders elements and the
  "Spotlight" footnote (the audit lists a footnote of too little contrast there under an element with no identifier,
  which does not fail it), and, on the iPhone as on the Mac, `settings.suggestions.availability` and
  `settings.suggestions.privacy`.
  The "Reminders" footnote is also checked for truncation on the iPhone (`assertRemindersSettings`), because the
  audit does not report it: with `.lineLimit(1)` on the footnote (shown as "A reminder shows the document's title,
  its…") the audit listed no issue for it, in English and in German, and the position check above accepted nothing, as
  there was nothing to accept. The test compares the footnote's frame height with the lines its label needs at its
  width (a lower bound, regular callout font, no word wrap); a footnote cut to one line stands at 19 pt for 86 pt in
  English (103 pt in German) and fails. The same check is not made on the Mac, and the other footnotes are not checked
  for truncation.
  On the iPhone the three settings audits (availability, reminders, Spotlight) count only `settings.*` and
  `matching.*` (`settingsAuditScope`, the `scope` of pklnx/dokumentum-legacy#279's `ArchiveExportSmokeTests`): at the end of the sheet the
  audit also reports the "Backup" section ("Dynamic Type unsupported" on "Import Archive", "Contrast nearly passed" on
  "Export Archive", each in some runs only, as pklnx/dokumentum-legacy#283), which the archive tests audit themselves. In scope the audit
  keeps every check on elements with an identifier; an issue it reports under an empty identifier is listed in the
  attachment and does not fail, so contrast is checked only where `assertTextContrast` names the element. When the
  audit fails an element, its issue is attached as `audit-<name>-FAIL` (the test stops at it, before the listing is
  attached).
  The scope filter is `UITestApp.auditCoverage(ofIdentifier:scope:)`, pinned by `TextContrastTests` (pklnx/dokumentum-legacy#280): with the filter
  off, two audit runs still passed, because the issues it hides are not reported in every run, so only a unit test
  of the filter can fail without it.
- Not in CI (pklnx/dokumentum-legacy#285): the pull request check (the pre-merge gate, pklnx/dokumentum-legacy#394) runs only the `Default` plan and compiles
  `UISmoke` without running it; `UISmoke` runs locally, at the release gate (`release.md`). So no PR run executes
  `LibrarySmokeTests`; the failure showed on the first local run of `UISmoke` after pklnx/dokumentum-legacy#279.
- The prominent and default buttons are the accent's fill under a white label (pklnx/dokumentum-legacy#458; `look.md`): `UITestApp.assertFilledButton`
  measures the label on the button's own pixels and pins the background to `#484aaa` (`TextContrast.isClose`), and logs
  and attaches the measured background (`fill-figure-*`). It covers "Take Over" and "Try Again" on both devices and,
  on the Mac, archive export's "Done", archive import's confirm and "Done", and the Save of the notes, matching rule
  and cleanup sheets. Without the fill the Mac tests fail in every run (white on the system accent, 4.02:1 on blue);
  the iPhone's fail in dark only (`xcrun simctl ui <device> appearance dark`), where the tint is `#9791f1`.
- The swipe actions are white on their fill (pklnx/dokumentum-legacy#464; `look.md`): `TrashSmokeTests.testMoveToTrashAndRestore` opens the
  "Move to Trash" and the restore swipe actions and `LibrarySmokeTests.testSavedViewDeleteSwipeIsTheDestructiveFill`
  the saved view's "Delete" one (iPhone). `UITestApp.assertSwipeActionFill` measures the action with
  `assertTextContrast` (dropped-share check off) and pins the background to the fill (`UITestApp.destructiveFill`
  `#d70015`, `UITestApp.accentFill` `#484aaa`). What it measures depends on the row (iOS 27): on the document row the
  icon on the fill (Move to Trash 5.38:1, Restore 7.41:1; 1 component); the title below the capsule is the system's
  grey caption on the list, accepted as system-drawn and not measured. On the saved view's sidebar row the icon and
  the word "Delete" are both in the fill (5.38:1), and the test asks for at least 5 components: the icon is 1 and each
  letter adds at least one (7 in English, "Delete"; 10 in German, "Löschen", whose dots are two more), so any title of
  four letters or more passes and the icon alone fails. On the system red they fail in light and dark (3.57:1 on
  `#ff383c`, 3.43:1 on `#ff4245`).
- **The date picker's tint (#67, part A of #45; `look.md`, "Date picker tint").** The iPhone's compact date picker
  draws its text, its popover's chevron and today's number in the tint only while the popover is open.
  `EditingSmokeTests.testDatePickerTintIsReadableWhileOpen` (iPhone only) opens the electricity bill's date picker
  and, after "Add Deadline", the due-date picker, and measures them in the picker's tint (`DatePickerTint`, dark
  `#d4d2f9`, light `#484aaa`; `UITestApp.datePickerTint` reads the appearance from the device and fails when it is
  unspecified). Run it in dark and in light (`xcrun simctl ui <device> appearance`, see below).
  - **Gated at 4.5:1, and pinned to the tint** (`TextContrast.isClose`): the open capsule's text (`documentInfo.date`,
    `assertTextContrast`) and the chevron on both pickers. They sit at fixed places, so the ratio does not depend on
    the day. The chevron is the trailing 17 pt of the screenshot of the button `DatePicker.Show`
    (`UITestApp.assertDatePickerChevron`, `TextContrast.trailingStrip`; the button's own text, the month, is white).
    The pin on the strip catches a crop that reaches the white month title: the text is then `#ffffff`, not the tint
    (the ratio alone would still pass; counter-proof in `TextContrastTests`).
  - **Pinned, not gated:** today's number on the due-date picker (`UITestApp.measureDatePickerToday`). It sits on a
    disc over glass that follows what lies under the popover, so its ratio depends on the cell today falls in, which
    moves with the day (`look.md`: measured on one cell only). The test finds the button (label prefix "Heute" or
    "Today"; the picker opens on the deadline's month, run day plus 14 days, so today is in it or the month before,
    stepped back with `DatePicker.PreviousMonth` or forward with `DatePicker.NextMonth`, at most 36 steps, each
    waiting for the value of `DatePicker.Show` to change), pins its text to the tint, which shows the modifier reaches
    the popover in every cell, and attaches the ratio, the disc and the text as `date-today-due-date-picker-today`,
    so a run shows the figure without failing on it. The measuring half is `UITestApp.measureTextContrast`, which
    judges nothing. The measure-only call still fails on an empty measurement (`TextContrast.guardFailure`): a missing
    button, a screenshot that cannot be measured, nothing clear of the frame's edge, or fewer than 10 kept pixels
    (`TextContrastTests`: a frame that holds only the disc, a rim joined to the edge, a stray pixel), so the pin cannot
    pass on nothing. The ratio would be gated only with a measured table of every cell of the grid (35 cells, the disc
    calibrated on the measured cell); there is none.
  - **System identifiers and texts the test depends on**, which the app does not control: the buttons
    `DatePicker.Show`, `DatePicker.PreviousMonth` and `DatePicker.NextMonth` of the compact picker's popover, the
    area `PopoverDismissRegion` (a button) that closes it, and the label prefix "Heute" (German) or "Today"
    (English) of today's day button. A change of any of them in a later iOS fails the test loudly, which is accepted.
  - Measured figures with the shipped tint and the counter-proofs are in `look.md` and on the PR of #67.
- On the iPhone `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE=dark` does not change the appearance: the screens stay as the
  simulator has them, and the variable only renames the attachments (`-dark-`). Set the simulator's with
  `xcrun simctl ui <device> appearance dark` while it is booted, before the run, and set it back to light afterwards. Run the tests with `-parallel-testing-enabled NO`: parallel clones leave the source device shut down, so a reset in the trap does nothing (boot it, set light, shut it down).
- None of these was looked at in AccessibilityXXXL: `EditingSmokeTests` at that size stops earlier, at revealing
  Musterbank AG's sidebar row (`revealSidebarRow`), before the matching steps (pklnx/dokumentum-legacy#200, not verified).

**The refused-store screen (pklnx/dokumentum-legacy#54, PR B).** `StoreRefusedSmokeTests` launches with `-UITestLocalStore StoreRefused
-UITestRefusedStore <tooNew|incompatible|unreadable>` (Debug builds; `UITestApp.Store.refused(reason:)`): a store file in
the app's temporary directory that the real downgrade guard refuses, written after the folder was emptied (`UITestRefusedStore`,
called by `DokumentumApp.openStore`). Each reason shows `storeRefused.title` and none of the library (`documentList`,
`sidebar`, `import.menu`, `dokumentum.root`); `storeRefused.tryAgain` exists for `unreadable` only, and tapping it shows
`storeRefused.stillUnreadable` (the fixture stays junk); the app is still in the foreground, which also guards the iPhone's
background exit (`RefusedLaunchExit`) against firing in a foreground launch. On the Mac, ⌘, shows the same screen in the
Settings window, and File › Import Documents…, Export Archive… and Import Archive…, Go › Inbox and Debug › Add Sample
Documents are disabled. On the iPhone `testTheScreenShowsAllItsTextAtAccessibilityXXXL` launches each reason at
AccessibilityXXXL (or `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE`) and requires the title and the body to have the height
their lines need (the screen scrolls; a cut text falls short) and "Try Again" to work. The tests measure no contrast and
run no audit.

**The take-over bar (pklnx/dokumentum-legacy#54 item 11, part 2).** `FallbackTakeoverSmokeTests` launches with `-UITestLocalStore Takeover
-UITestFallbackArchive <mode>` (Debug builds; `UITestApp.Store.fallback(mode:)`): `UITestFallbackArchive`, called by
`DokumentumApp.openStore` right after `UITestRefusedStore`, writes a second fallback with three documents (one in the
Trash) at that temporary folder's `Dokumentum-local.store` and nowhere else; the main archive there starts empty, and
the inspection and the take-over are the real ones. `-UITestFallbackMainSamples YES` (with those two
arguments; a `-key value` pair, only `YES` acts) writes the sample documents into the main archive's file in the same
folder before the store opens (`UITestFallbackArchive.writeMainSamples`, the catalog's fixed instance ids, behind
`refuseLiveStorePath`), so lists such as Deadlines have rows next to the take-over offer; the fallback's three
documents stay on offer (other ids). `DeadlineReminderNoticeSmokeTests` uses it, with `-UITestNotifications
notDetermined`, for the Deadlines notice and the bar together at AccessibilityXXXL (pklnx/dokumentum-legacy#437). `pending` takes over all three and "OK" leaves no bar; `hold`
holds before the third document ("Taking over 2 of 3", two documents in the list) until Cancel, ends cancelled with 2 taken over, and "OK"
offers the one left; `failed` fails after the first and "OK" offers two; `nothing` reads every PDF as other bytes, so
nothing is taken over and "OK" hides the bar; `blocked`, `noAccount` and `unavailable` override the availability
inputs as a syncing archive with the import gate blocked, no account, or iCloud unavailable (the store, the real gate
and the release are unchanged), and `busy` excludes the take-over as a busy backup import or export would, each with
its line and "Take Over" off. No launch with the fixture releases anything: its kind's `allowsRelease` is `false`, the
model asks for no release pass and Core's pass refuses too (`FallbackReleaseModelTests.aUITestLaunchNeverReleases`,
R7). The release itself is pinned by Core tests on temporary stores (`FallbackReleaseTests`) and checked on the
devices (#41, the take-over's device checks 1–3, with `-DebugSeedFallbackArchive` on a Debug build and the Sync
lab's line "Fallback"). That line's `exports this launch` counts the successful exports of the archive's store observed
since the launch started, the launch's own sync included, not since the take-over: information only, no device check
decides by it.
The texts are measured with `assertTextContrast`, the offer, the progress and the result are audited with the scope
`fallbackTakeover.` and every audit type, and the screenshots are `takeover-*`. Two issues are accepted on the iPhone (the second, "Contrast failed" on the same element, is the fill's capsule against the black window, 2.84:1, pklnx/dokumentum-legacy#458; it is accepted only at AccessibilityXXXL in dark, `AcceptedAuditIssue.condition`, #66, so the same issue at the default size or in light fails; the audit reads the size from its call, `auditAccessibility(contentSize:)`, and the appearance from the device, `XCUIDevice.shared.appearance`):
"Text clipped" on `fallbackTakeover.notice`, which the audit reports in German at the default size (three lines, frame
370 × 61.33 pt) although the text wraps inside the bar's own scroll view and shows in full; at AccessibilityXXXL it
reports nothing. That entry has no condition and stays as it is (maintainer, 2026-12-04). The notice's own element is
342 × 481 pt, of which 143.67 pt are visible in the bar's scroll view, so its screenshot cannot be measured;
`testTakeOverIsReachableAtAccessibilityXXXL` measures `fallbackTakeover.sentences`, the visible part, with
`assertTextContrast` (white on black, 21.00:1 in dark), which is what the accepted "Contrast failed" rests on. The bar's scroll view has no soft edge: it faded the last line to 1.78:1. On the Mac the window must lie within
the screen once the bar shows and the bar's button must be hittable (review B1 of pklnx/dokumentum-legacy#433: with fixed-size sentences the
bar raised the window's minimum height to about 2,700 pt, so the window ran past the screen or its content rose above
it; `FallbackTakeoverNoticeLayoutTests` pins the minimum size). On the iPhone
`testTakeOverIsReachableAtAccessibilityXXXL` launches `pending` at AccessibilityXXXL (or
`TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE`): "Take Over" is hittable and on the screen, the bar is at most half the
list column as the bar measured it (Debug builds give the column as the value of `fallbackTakeover.sentences`; the
figures go into a `takeover-bar-height-*` attachment), a document row can be reached after the take-over, and "OK" works; its screenshots end in `-xxxl`
(review B2). The whole suite also runs at AccessibilityXXXL (`TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE`), where
`testTheButtonIsOffWithItsReason` requires, in each off state, the reason to start on the screen, its frame to be as
tall as the lines its words need at its width (so a cut reason fails), and the bar within half the column (the delta
reviews of fix rounds 1 and 2). Its contrast is measured where the reason is in view in full. `testTheBarKeepsALineInLandscape` turns the iPhone to landscape at the default size, AccessibilityL and
AccessibilityXXXL, for the pending offer and `noAccount`: one full line of the first sentence (the notice, or the
reason) is in view with the button on the screen, and the bar keeps its rule (at most half a tall column; in a short
one the list keeps a row, or the text is one line); its screenshots end in `-landscape`, `-landscape-axl` and
`-landscape-xxxl` (review B's delta 2, D2). It skips itself in a run that fixes the text size. On the Mac a text's words are its value, not its label, so the test reads both. The bar's buttons
are bordered, and large on the iPhone: as plain buttons the audit failed them with "Hit area is too small".

**A row's separator and the band (#65).** A list row's frame includes the separator below it, when another row follows.
In dark it is `#404043` on the row's `#2c2c2e`, 1.3:1, 3 px high and 1014 px wide at 3x, so it counts as faint content
that touches the edge. On `archiveImport.usedDocumentTypes.<invoice>` it measured 3042 dropped px against 1963 kept, a
dropped share of 0.61, and failed `ArchiveImportSmokeTests.testImportListsWhatItDid` in dark although the text is
right (white on `#2c2c2e`, 13.94:1). Only the Invoice row has one; the last row of a section has none; in light the
separator is under the 1.3 threshold. The call site cuts it with `UITestApp.rowSeparatorBand` (2 pt on the iPhone,
6 px at 3x, rows 150 to 152 empty; valid is about 1 pt to 18 pt). Band 0 fails as before. No audit exception.

**The Trash tests' window (#65, Mac).** The window's saved frame is the shared defaults key
`NSWindow Frame library-AppWindow-1`, used by the real app too. A saved `478 90 1100 960` opened the window at 1100×917
with its top at y=150, so its foot (1067) lay under the Dock: the visible frame ends at 990 on a 1920×1080 screen with
a 90 pt Dock. Undo of the notice was at y 1033 to 1057 and not hittable, XCUITest clicked its centre point, the click
landed on the Dock, and the test waited 20 s for a notice that stayed. It failed 8 of 8 runs there and looked flaky
elsewhere because other windows change the saved frame. `TrashSmokeTests` launches with `windowInView: true`: on the
Mac that adds two launch arguments, `-NSWindow Frame library-AppWindow-1` (one argument, with its spaces) and, as an
argument of its own and unquoted, the value `<x y w h screen>` (argument domain, so it overrides the saved frame and
never writes it; no `defaults write`), with a 1100×720 window just under the menu bar of
the primary screen's visible frame (`ScreenFrames.windowFrameValue`); it grows downward to its minimum height and
still ends above the Dock. The argument is built only in `UITestApp.launch`, which only tests call. Other Mac tests
keep the saved frame: some accepted audit verdicts depend on it (above). `UITestApp.assertOnVisibleScreen` fails the
test with the element, window and visible frames when the element is not hittable or lies outside the visible screen,
before Undo is clicked. Counter-proofs: a launch without the argument fails at the guard (element at y 1033, window
top 150, hittable false), as does a frame whose top is at y=300. `TextContrastTests` pins the conversion and the
containment on synthetic frames.

**Evidence screenshots.** Only of the app's window: `UITestApp.attachWindowScreenshot` takes
`app.windows.firstMatch.screenshot()`. Never `XCUIScreen.main` and never `screencapture`: on the Mac they show
the whole desktop with other apps' windows. The xcresult's automatic screen recording shows the desktop too,
and test plan options did not turn it off, so every `UISmoke` run gets a new temporary `-resultBundlePath`,
the PNGs are exported from it, and the bundle is deleted right away, whether the run passed or failed:

```sh
R=$(mktemp -d)/run.xcresult
TEST_RUNNER_DOKUMENTUM_UI_LANGUAGE=de XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig xcodebuild -scheme Dokumentum \
  -testPlan UISmoke -destination 'platform=macOS' -derivedDataPath build -resultBundlePath "$R" test
xcrun xcresulttool export attachments --path "$R" --output-path <evidence folder>
rm -rf "$R"   # keep only the window PNGs; delete any video the export wrote
```

- `TEST_RUNNER_DOKUMENTUM_UI_LANGUAGE=de|en`: the language of the run (the screenshot names end with it).
  Unset, the app follows the Mac's language, so a test never takes an unset language for English. It either accepts
  every language's text when unset (a table keyed by language, `UITestApp.acceptedTexts`, which fails loudly for a run
  language that is not in the table; the `FileMenu` titles and "9 documents exported" work this way), or runs its
  exact check only when the language is known (`EditingSmokeTests.checkSerialNumber`).
- `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE=XXXL`: the Dynamic Type size on the iPhone (a `UIContentSizeCategory`
  name without its prefix, such as `XXXL` or `AccessibilityXXXL`).
- `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE=light|dark`: the Mac app alone in light or dark mode; the system's
  appearance setting stays as it is (pklnx/dokumentum-legacy#82). Light through the launch argument `-NSRequiresAquaSystemAppearance
  YES`, dark through the app's own `-UITestAppearance dark` (Debug builds; `-AppleInterfaceStyle Dark` as a
  launch argument left the app light). The screenshot names then end with `-light-<language>` or
  `-dark-<language>`. Record the system's appearance with the run: a Mac set to "Auto" is light by day.
- On the Mac the screen must be unlocked during a run (`ioreg -n Root -d1 | grep IOConsoleLocked`, recorded
  before the run), and the test runner needs the screen-recording permission. Without it every window
  screenshot failed with "Failed to create screenshot. Image creation failed" (pklnx/dokumentum-legacy#67).
- A window screenshot can still show another window lying over the app's; whoever passes PNGs on opens each
  first. PNGs never go into the repository: a PR lists each with its SHA-256.
