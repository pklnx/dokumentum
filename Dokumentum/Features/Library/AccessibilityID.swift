import DokumentumKit
import Foundation

/// Accessibility identifiers for the views UI tests touch. UI tests query these, never the localized
/// text, so changing a label does not break them. `DokumentumUITests` repeats the ones it uses: a UI
/// test cannot see the app's code.
enum AccessibilityID {
    static let sidebar = "sidebar"
    static let sidebarInbox = "sidebar.inbox"
    static let sidebarAll = "sidebar.all"
    /// "Favorites" (pklnx/dokumentum-legacy#14, part 3).
    static let sidebarFavorites = "sidebar.favorites"
    /// "Deadlines" (pklnx/dokumentum-legacy#12, part 2a).
    static let sidebarDeadlines = "sidebar.deadlines"
    static let sidebarTrash = "sidebar.trash"

    static func sidebarRow(_ selection: LibrarySelection) -> String {
        switch selection {
        case .inbox: sidebarInbox
        case .all: sidebarAll
        case .favorites: sidebarFavorites
        case .upcoming: sidebarDeadlines
        case .trash: sidebarTrash
        case .tag(let id): "sidebar.tag.\(id.uuidString)"
        case .correspondent(let id): "sidebar.correspondent.\(id.uuidString)"
        case .documentType(let id): "sidebar.documentType.\(id.uuidString)"
        case .savedView(let id): "sidebar.savedView.\(id.uuidString)"
        }
    }

    /// Saved views (pklnx/dokumentum-legacy#15, part 4): the list's "Save View…", the alerts' name field and Save, a view row's menu items,
    /// the delete alert's Delete, and the notice of a view that lists nothing because it cannot be used.
    static let saveView = "search.saveView"
    static let savedViewName = "savedView.name"
    static let savedViewNameSave = "savedView.name.save"
    static let savedViewRename = "savedView.rename"
    static let savedViewMoveUp = "savedView.moveUp"
    static let savedViewMoveDown = "savedView.moveDown"
    static let savedViewDelete = "savedView.delete"
    static let savedViewSwipeDelete = "savedView.swipe.delete"
    static let savedViewDeleteConfirm = "savedView.delete.confirm"
    static let savedViewNotice = "savedView.notice"

    /// The chevron that expands or collapses a tag's nested tags.
    static func tagDisclosure(_ id: UUID) -> String { "sidebar.tagDisclosure.\(id.uuidString)" }

    static let documentList = "documentList"
    static let documentListEmpty = "documentList.empty"
    static func documentRow(_ id: UUID) -> String { "documentList.row.\(id.uuidString)" }

    /// The detail column in each of its states.
    static let detailPDF = "documentDetail.pdf"
    static let detailStillDownloading = "documentDetail.stillDownloading"
    static let detailUnreadable = "documentDetail.unreadable"
    static let detailNoSelection = "documentDetail.noSelection"
    static let detailLoading = "documentDetail.loading"

    /// The detail's processing status line in each state, and its "Try again" (pklnx/dokumentum-legacy#6, P2).
    static let detailProcessingPending = "documentDetail.processing.pending"
    static let detailProcessingRunning = "documentDetail.processing.running"
    static let detailProcessingFailed = "documentDetail.processing.failed"
    static let detailProcessingRetry = "documentDetail.processing.retry"
    /// The line while suggestions are made for the document (#1, part 3).
    static let detailProcessingClassify = "documentDetail.processing.classify"

    /// The detail's deadline bar (pklnx/dokumentum-legacy#12, part 2a): the line, named by the deadline's status, and its two buttons.
    static func detailDeadline(_ status: DeadlineStatus) -> String {
        switch status {
        case .overdue: "documentDetail.deadline.overdue"
        case .today: "documentDetail.deadline.today"
        case .upcoming: "documentDetail.deadline.upcoming"
        case .done: "documentDetail.deadline.done"
        }
    }
    static let detailDeadlineMarkDone = "documentDetail.deadline.markDone"
    static let detailDeadlineEdit = "documentDetail.deadline.edit"
    /// The same bar's due-date suggestion (pklnx/dokumentum-legacy#12, part 2b): the line, named by the suggested day (`yyyy-MM-dd`), so a UI
    /// test checks the day without reading localized text, and its two buttons.
    static func detailDeadlineSuggestion(_ day: DeadlineDay) -> String {
        "documentDetail.deadlineSuggestion.\(day.storedValue)"
    }
    static let detailDeadlineSuggestionAdd = "documentDetail.deadlineSuggestion.add"
    static let detailDeadlineSuggestionDismiss = "documentDetail.deadlineSuggestion.dismiss"

    /// The detail's toolbar button that shows the info panel.
    static let detailShowInfo = "documentDetail.showInfo"
    /// The detail's toolbar star: "Add to Favorites" or "Remove from Favorites" (pklnx/dokumentum-legacy#14, part 3).
    static let detailFavorite = "documentDetail.favorite"

    /// The info panel (plan of pklnx/dokumentum-legacy#3, part 3) and its controls.
    static let info = "documentInfo"
    static let infoTitle = "documentInfo.title"
    /// The line under the title field when its save failed.
    static let infoTitleNotSaved = "documentInfo.titleNotSaved"
    static let infoDate = "documentInfo.date"
    static let infoInbox = "documentInfo.inbox"
    /// The info panel's "Favorite" switch and "Archive Serial Number" row (pklnx/dokumentum-legacy#14, part 3): the number field, "Assign Next
    /// Number" without a number, the menu with "Assign Next Number" and "Remove Number" with one, the line of a refused
    /// number and the line of a number another document has too.
    static let infoFavorite = "documentInfo.favorite"
    static let infoSerialNumber = "documentInfo.serialNumber"
    static let infoSerialNumberAssign = "documentInfo.serialNumber.assign"
    static let infoSerialNumberMenu = "documentInfo.serialNumber.menu"
    static let infoSerialNumberMenuAssign = "documentInfo.serialNumber.menu.assign"
    static let infoSerialNumberRemove = "documentInfo.serialNumber.remove"
    static let infoSerialNumberRefused = "documentInfo.serialNumber.refused"
    static let infoSerialNumberCollision = "documentInfo.serialNumber.collision"
    static let infoCorrespondent = "documentInfo.correspondent"
    static let infoDocumentType = "documentInfo.documentType"
    static func infoTag(_ id: UUID) -> String { "documentInfo.tag.\(id.uuidString)" }
    static let infoNewTag = "documentInfo.newTag"
    static let infoNewName = "documentInfo.newName"
    /// The info panel's "Deadline" section (pklnx/dokumentum-legacy#12, part 2a).
    static let infoDeadlineAdd = "documentInfo.deadline.add"
    static let infoDeadlineDate = "documentInfo.deadline.date"
    static let infoDeadlineLabel = "documentInfo.deadline.label"
    static let infoDeadlineDone = "documentInfo.deadline.done"
    static let infoDeadlineRemove = "documentInfo.deadline.remove"
    /// The info panel's "Notes" section (pklnx/dokumentum-legacy#14, part 2): the rendered note and "Add Notes…" or "Edit Notes…".
    static let infoNotes = "documentInfo.notes"
    static let infoNotesEdit = "documentInfo.notes.edit"
    /// The notes editor.
    static let notesText = "notesEditor.text"
    static let notesHint = "notesEditor.hint"
    static let notesCounter = "notesEditor.counter"
    static let notesTooManyCharacters = "notesEditor.tooManyCharacters"
    static let notesTooLong = "notesEditor.tooLong"
    static let notesNotSaved = "notesEditor.notSaved"
    static let notesCancel = "notesEditor.cancel"
    static let notesSave = "notesEditor.save"
    static let notesDiscard = "notesEditor.discard"
    static let notesKeepEditing = "notesEditor.keepEditing"
    /// The iPhone sheet's "Done".
    static let infoDone = "documentInfo.done"

    /// The sidebar footer's "Sync off" line of a store that does not sync.
    static let syncOffLine = "sidebar.syncOff"
    /// The sidebar footer's line of a CloudKit store (pklnx/dokumentum-legacy#31), and its "iCloud Sync" detail: the view, its line, the
    /// CloudKit code of a problem, and the iPhone sheet's "Done".
    static let syncStatusLine = "sidebar.syncStatus"
    static let syncStatusDetail = "syncStatus.detail"
    static let syncStatusDetailLine = "syncStatus.detail.line"
    static let syncStatusDetailCode = "syncStatus.detail.code"
    static let syncStatusDone = "syncStatus.detail.done"

    /// The list toolbar's "+" menu, its "Scan…" (pklnx/dokumentum-legacy#5, part 2), "Files…" and "Photos…" items, and the import
    /// notice's OK button (pklnx/dokumentum-legacy#4, parts 2 and 3).
    static let importMenu = "import.menu"
    static let importScan = "import.scan"
    /// The "Saving scan…" indicator while a scan is encoded and imported.
    static let importSavingScan = "import.savingScan"
    /// The "Saving photos…" indicator while the cleaned photos are imported (pklnx/dokumentum-legacy#5, part 3).
    static let importSavingPhotos = "import.savingPhotos"
    static let importFiles = "import.files"
    static let importPhotos = "import.photos"
    static let importNoticeOK = "import.notice.ok"

    /// The photo cleanup sheet (pklnx/dokumentum-legacy#5, part 3): the sheet, its large page, the corner handles (named by where they
    /// show), the thumbnails by position, and its buttons.
    static let cleanup = "cleanup"
    static let cleanupPage = "cleanup.page"
    static func cleanupCorner(_ corner: QuadCorner) -> String {
        switch corner {
        case .topLeft: "cleanup.corner.topLeft"
        case .topRight: "cleanup.corner.topRight"
        case .bottomRight: "cleanup.corner.bottomRight"
        case .bottomLeft: "cleanup.corner.bottomLeft"
        }
    }
    static func cleanupThumbnail(_ position: Int) -> String { "cleanup.thumbnail.\(position)" }
    static let cleanupCancel = "cleanup.cancel"
    static let cleanupSave = "cleanup.save"
    static let cleanupRotate = "cleanup.rotate"
    static let cleanupFilter = "cleanup.filter"
    static let cleanupEdges = "cleanup.edges"
    static let cleanupRemove = "cleanup.remove"
    /// The titles of the bottom bar's labels, elements of their own for the audit (pklnx/dokumentum-legacy#153).
    static let cleanupRotateLabel = "cleanup.rotate.label"
    static let cleanupFilterLabel = "cleanup.filter.label"
    static let cleanupEdgesLabel = "cleanup.edges.label"
    static let cleanupRemoveLabel = "cleanup.remove.label"

    /// The search (pklnx/dokumentum-legacy#7, part 3): the empty result, the "Indexing texts…" line, the chips and suggestions, and the scope
    /// switch's two segments.
    static let searchEmpty = "search.empty"
    static let searchIndexing = "search.indexing"
    static func searchToken(_ token: SearchToken) -> String {
        switch token {
        case .tag(let id): "search.token.tag.\(id.uuidString)"
        case .correspondent(let id): "search.token.correspondent.\(id.uuidString)"
        case .documentType(let id): "search.token.documentType.\(id.uuidString)"
        case .inbox: "search.token.inbox"
        case .favorites: "search.token.favorites"
        }
    }
    static func searchScope(_ scope: SearchScope) -> String {
        switch scope {
        case .selection: "search.scope.selection"
        case .all: "search.scope.all"
        }
    }

    /// The settings (#1, part 3): the view, the iPhone sidebar's button that opens it and the sheet's "Done", and the
    /// "Suggestions" section's switch, availability note and privacy statement.
    static let settings = "settings"
    static let settingsOpen = "settings.open"
    static let settingsDone = "settings.done"
    static let settingsSuggestionsSwitch = "settings.suggestions.switch"
    static let settingsSuggestionsAvailability = "settings.suggestions.availability"
    static let settingsSuggestionsPrivacy = "settings.suggestions.privacy"

    /// The settings' "Matching" section (pklnx/dokumentum-legacy#10, part 2): "Apply Matching Rules to All Documents…", its confirmation's
    /// Apply and Cancel, the progress line with its Cancel, and the last run's result.
    static let settingsMatchingApply = "settings.matching.apply"
    static let settingsMatchingConfirm = "settings.matching.confirm"
    static let settingsMatchingConfirmCancel = "settings.matching.confirmCancel"
    static let settingsMatchingProgress = "settings.matching.progress"
    static let settingsMatchingCancel = "settings.matching.cancel"
    static let settingsMatchingResult = "settings.matching.result"

    /// The settings' "Reminders" section (pklnx/dokumentum-legacy#12, part 3): the switch; the lead-time picker and the time picker, each named
    /// by its value (`settings.reminders.lead.3`, `settings.reminders.time.0900`), so a UI test reads the value without
    /// localized text; the status line named by the status (`authorized`, `notDetermined`, `denied`), "Allow
    /// Notifications", the button to the system's settings, and the footnote.
    static let settingsRemindersSwitch = "settings.reminders.switch"
    static func settingsRemindersLead(_ days: Int) -> String { "settings.reminders.lead.\(days)" }
    static func settingsRemindersTime(_ minuteOfDay: Int) -> String {
        let hour = minuteOfDay / 60
        let minute = minuteOfDay % 60
        return "settings.reminders.time.\(hour < 10 ? "0" : "")\(hour)\(minute < 10 ? "0" : "")\(minute)"
    }
    static func settingsRemindersStatus(_ status: ReminderAuthorizationStatus) -> String {
        "settings.reminders.status.\(ReminderSettingsText.statusIdentifier(status))"
    }
    static let settingsRemindersAllow = "settings.reminders.allow"
    static let settingsRemindersOpenSettings = "settings.reminders.openSettings"
    static let settingsRemindersFootnote = "settings.reminders.footnote"
    /// The settings' "Spotlight" section (pklnx/dokumentum-legacy#13, part 2): the switch, the note on a device that cannot index, and the
    /// footnote.
    static let settingsSpotlightSwitch = "settings.spotlight.switch"
    static let settingsSpotlightUnavailable = "settings.spotlight.unavailable"
    static let settingsSpotlightFootnote = "settings.spotlight.footnote"
    /// The Deadlines list's notice and its "Allow Notifications" (pklnx/dokumentum-legacy#12, part 3).
    static let deadlinesReminderNotice = "documentList.reminderNotice"
    /// The notice's bounded scroll view: its frame is the visible sentence (the text's own is the whole sentence).
    static let deadlinesReminderSentences = "documentList.reminderNotice.sentences"
    static let deadlinesReminderAllow = "documentList.reminderNotice.allow"
    /// The take-over bar of the second fallback (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3, N4): the notice, "Take Over", the line
    /// that says why it is off, the progress line, Cancel, the result and "OK".
    static let fallbackTakeoverNotice = "fallbackTakeover.notice"
    static let fallbackTakeoverTakeOver = "fallbackTakeover.takeOver"
    static let fallbackTakeoverAvailability = "fallbackTakeover.availability"
    static let fallbackTakeoverProgress = "fallbackTakeover.progress"
    static let fallbackTakeoverCancel = "fallbackTakeover.cancel"
    static let fallbackTakeoverResult = "fallbackTakeover.result"
    static let fallbackTakeoverOK = "fallbackTakeover.ok"
    /// The bar's scroll view of sentences (review B2 of pklnx/dokumentum-legacy#433): its height is measured by the XXXL smoke test.
    static let fallbackTakeoverSentences = "fallbackTakeover.sentences"

    /// The rule sheet (pklnx/dokumentum-legacy#10, part 2): the sidebar rows' "Edit Matching…", the sheet, its mode picker and each mode,
    /// the pattern field, the explanation, the line under the field, Save and Cancel, and the states of a record with
    /// copies and of a gone one.
    static let matchingEdit = "matching.edit"
    static let matchingSheet = "matching.sheet"
    static let matchingMode = "matching.mode"
    static func matchingMode(_ mode: MatchMode) -> String {
        switch mode {
        case .none: "matching.mode.none"
        case .any: "matching.mode.any"
        case .all: "matching.mode.all"
        case .exact: "matching.mode.exact"
        case .regex: "matching.mode.regex"
        case .unknown: "matching.mode.unknown"
        }
    }
    static let matchingPattern = "matching.pattern"
    static let matchingExplanation = "matching.explanation"
    static let matchingError = "matching.error"
    static let matchingSave = "matching.save"
    static let matchingCancel = "matching.cancel"
    static let matchingCopies = "matching.copies"
    static let matchingGone = "matching.gone"

    /// The backup export (pklnx/dokumentum-legacy#17, part 2): the iPhone's settings button (`start`) and the Mac's sheet (`sheet`), the
    /// progress line with its Cancel, the result, each listed document by its `instanceID` (`withoutPDF.<id>`,
    /// `withoutText.<id>`) under its list's heading, the cancellation's and the failure's lines, the Mac's "Show in
    /// Finder" and "Done". `running` is the note in the sheet of a window that did not start the running export.
    static let archiveExportStart = "archiveExport.start"
    static let archiveExportSheet = "archiveExport.sheet"
    static let archiveExportProgress = "archiveExport.progress"
    static let archiveExportCancel = "archiveExport.cancel"
    static let archiveExportResult = "archiveExport.result"
    static let archiveExportWithoutPDF = "archiveExport.withoutPDF"
    static let archiveExportWithoutText = "archiveExport.withoutText"
    static func archiveExportWithoutPDF(_ instanceID: UUID) -> String {
        "archiveExport.withoutPDF.\(instanceID.uuidString)"
    }
    static func archiveExportWithoutText(_ instanceID: UUID) -> String {
        "archiveExport.withoutText.\(instanceID.uuidString)"
    }
    static let archiveExportCancelled = "archiveExport.cancelled"
    static let archiveExportFailed = "archiveExport.failed"
    static let archiveExportShowInFinder = "archiveExport.showInFinder"
    static let archiveExportDone = "archiveExport.done"
    static let archiveExportRunning = "archiveExport.running"

    /// The backup import (pklnx/dokumentum-legacy#268, part 2): the iPhone's settings button (`start`) and the Mac's sheet (`sheet`), the
    /// progress of the check and the import with its Cancel, the summary with its warning, notes and "Import"
    /// (`confirm`), the result, each list's heading and each listed record by its `instanceID` (`<list>.<id>`), the
    /// cancellation's, a refusal's and the failure's lines, and the Mac's "Done".
    static let archiveImportStart = "archiveImport.start"
    static let archiveImportSheet = "archiveImport.sheet"
    static let archiveImportProgress = "archiveImport.progress"
    static let archiveImportCancel = "archiveImport.cancel"
    static let archiveImportSummary = "archiveImport.summary"
    static let archiveImportWarning = "archiveImport.warning"
    static let archiveImportUnresolved = "archiveImport.unresolved"
    static let archiveImportCloudNote = "archiveImport.cloudNote"
    static let archiveImportBlocked = "archiveImport.blocked"
    static let archiveImportConfirm = "archiveImport.confirm"
    static let archiveImportResult = "archiveImport.result"
    static let archiveImportPresent = "archiveImport.present"
    static let archiveImportPresentInTrash = "archiveImport.presentInTrash"
    static let archiveImportDamaged = "archiveImport.damaged"
    static let archiveImportConflicts = "archiveImport.conflicts"
    static let archiveImportDuplicates = "archiveImport.duplicates"
    static let archiveImportWithoutPDF = "archiveImport.withoutPDF"
    static let archiveImportWithoutText = "archiveImport.withoutText"
    static let archiveImportUsedTags = "archiveImport.usedTags"
    static let archiveImportUsedCorrespondents = "archiveImport.usedCorrespondents"
    static let archiveImportUsedDocumentTypes = "archiveImport.usedDocumentTypes"
    static let archiveImportUsedNote = "archiveImport.usedNote"
    static let archiveImportViews = "archiveImport.views"
    static func archiveImportRow(_ list: String, _ instanceID: UUID) -> String {
        "\(list).\(instanceID.uuidString)"
    }
    static let archiveImportCancelled = "archiveImport.cancelled"
    static let archiveImportRefused = "archiveImport.refused"
    static let archiveImportFailed = "archiveImport.failed"
    static let archiveImportDone = "archiveImport.done"

    /// The refused-store screen (pklnx/dokumentum-legacy#54, PR B): its title, body and buttons. It is not the library's root
    /// (`DokumentumApp.rootIdentifier`).
    static let storeRefusedTitle = "storeRefused.title"
    static let storeRefusedBody = "storeRefused.body"
    static let storeRefusedTryAgain = "storeRefused.tryAgain"
    static let storeRefusedStillUnreadable = "storeRefused.stillUnreadable"
    static let storeRefusedClose = "storeRefused.close"

    /// The iPhone sidebar's Debug menu and its "Add Sample Documents" (Debug builds).
    static let debugMenu = "debug.menu"
    static let debugAddSampleDocuments = "debug.addSampleDocuments"
}
