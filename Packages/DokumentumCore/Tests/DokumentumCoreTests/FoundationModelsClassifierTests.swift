import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import FoundationModels
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

// The Foundation Models classifier (#1, part 2). The only test file that imports the framework
// (`scripts/check-project.py`, review N6): it constructs the framework's errors for the mapping. Only
// `theModelClassifiesASyntheticBill` runs the model, and only where it is available.

/// The error mapping (review N5), the availability, the schema and the options, without the model.
struct FoundationModelsClassifierTests {
    // MARK: Errors

    @Test func declinesOfTheModel() {
        let cases: [(any Error, ClassificationFailure)] = [
            (
                LanguageModelError.refusal(.init(explanation: "No.", debugDescription: "refusal")),
                .declined(.refusal)
            ),
            (
                LanguageModelError.guardrailViolation(.init(debugDescription: "guardrail")),
                .declined(.guardrailViolation)
            ),
            (
                LanguageModelError.unsupportedLanguageOrLocale(
                    .init(languageCode: Locale.LanguageCode("tlh"), debugDescription: "language")),
                .declined(.unsupportedLanguage)
            ),
        ]
        for (error, expected) in cases {
            #expect(FoundationModelsClassifier.mapped(error) as? ClassificationFailure == expected)
        }
    }

    @Test func aRateLimitKeepsItsResetDate() {
        let reset = Date(timeIntervalSinceReferenceDate: 830_000_000)
        let limited = LanguageModelError.rateLimited(.init(resetDate: reset, debugDescription: "rate"))
        #expect(FoundationModelsClassifier.mapped(limited) as? ClassificationFailure == .rateLimited(until: reset))
        let withoutDate = LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "rate"))
        #expect(FoundationModelsClassifier.mapped(withoutDate) as? ClassificationFailure == .rateLimited(until: nil))
    }

    @Test func assetsThatAreUnavailableAreNotReady() {
        let error = SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "assets"))
        #expect(FoundationModelsClassifier.mapped(error) as? ClassificationFailure == .notReady)
    }

    @Test(arguments: [1018, 1019, 1026, 1028])
    func wrappedMissingAssetsAreNotReady(code: Int) {
        let assets = NSError(domain: FoundationModelsClassifier.missingAssetsDomain, code: code)
        let nested = NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: assets])
        let wrappers: [[String: Any]] = [
            [NSMultipleUnderlyingErrorsKey: [assets]],
            [NSUnderlyingErrorKey: assets],
            [NSMultipleUnderlyingErrorsKey: [nested]],
        ]
        for info in wrappers {
            let error = NSError(domain: "FoundationModels.LanguageModelError", code: -1, userInfo: info)
            #expect(FoundationModelsClassifier.mapped(error) as? ClassificationFailure == .notReady)
        }
    }

    @Test func otherBridgedErrorsStayUnchanged() {
        let domain = FoundationModelsClassifier.missingAssetsDomain
        var errors = [
            NSError(domain: "FoundationModels.LanguageModelError", code: -1),
            NSError(domain: "FoundationModels.LanguageModelError", code: 1019),
        ]
        for code in 1001...1050 where ![1018, 1019, 1026, 1028].contains(code) {
            errors.append(Self.wrappedAssets(code))
        }
        for code in [1018, 1019, 1026, 1028] {
            errors += [
                NSError(domain: domain, code: code),
                NSError(
                    domain: "Other", code: -1,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: domain, code: code)]),
                NSError(
                    domain: "FoundationModels.LanguageModelError", code: -1,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: "Other", code: code)]),
            ]
        }
        for error in errors {
            #expect(FoundationModelsClassifier.mapped(error) as NSError === error, "\(error)")
        }
    }

    /// An available classifier can lose its assets during a request: wait without spending attempts, then retry.
    @Test(arguments: [1018, 1019, 1026, 1028])
    func wrappedMissingAssetsWaitWithoutUsingAttempts(code: Int) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insertClassify()
        let counter = store.failures(deviceA)
        let classifier = StubClassifier { call in
            if call == 1 { throw FoundationModelsClassifier.mapped(Self.wrappedAssets(code)) }
            return ClassificationSuggestion()
        }
        let queue = store.classifyingQueue(classifier: classifier, classificationFailures: counter, clock: clock)

        #expect(classifier.availability == .available)
        let waiting = await queue.run()
        #expect(waiting.waiting == 1)
        #expect(waiting.failures == 0)
        #expect(waiting.nextRetry == processingStart.addingTimeInterval(ClassificationLimits.notReadyRetry))
        #expect(counter.count(for: id) == 0)
        #expect(try store.row(id).stateRaw == "classify")
        #expect(await queue.run().waiting == 1)
        #expect(classifier.count == 1)

        clock.advance(by: ClassificationLimits.notReadyRetry)
        #expect(await queue.run().classified == 1)
        #expect(classifier.count == 2)
        #expect(counter.count(for: id) == 0)
        #expect(try store.row(id).stateRaw == "done")
    }

    private static func wrappedAssets(_ code: Int) -> NSError {
        NSError(
            domain: "FoundationModels.LanguageModelError", code: -1,
            userInfo: [
                NSMultipleUnderlyingErrorsKey: [
                    NSError(domain: FoundationModelsClassifier.missingAssetsDomain, code: code)
                ]
            ])
    }

    /// Every other error stays as it is: a failed attempt (a cancellation's answer is dropped by the step).
    @Test func otherErrorsAreFailedAttempts() {
        let errors: [any Error] = [
            LanguageModelError.contextSizeExceeded(
                .init(contextSize: 8192, tokenCount: 12237, debugDescription: "context")),
            LanguageModelError.timeout(.init(debugDescription: "timeout")),
            LanguageModelError.unsupportedGenerationGuide(.init(schemaName: "Suggestion", debugDescription: "guide")),
            LanguageModelError.unsupportedTranscriptContent(.init(unsupportedContent: [], debugDescription: "content")),
            LanguageModelSession.Error.concurrentRequests,
            GeneratedContent.ParsingError(rawContent: "{", debugDescription: "parsing"),
            CancellationError(),
            ClassificationAnswer.Failure.notAnObject,
            TextBudget.Failure.noRoom,
            CocoaError(.fileReadUnknown),
        ]
        for error in errors {
            let mapped = FoundationModelsClassifier.mapped(error)
            #expect(!(mapped is ClassificationFailure), "\(error)")
            #expect(type(of: mapped) == type(of: error), "unchanged: \(error)")
        }
        #expect(FoundationModelsClassifier.mapped(CancellationError()) is CancellationError)
    }

    /// N5: the deprecated `LanguageModelSession.GenerationError` maps like its successors.
    @Test func theDeprecatedErrorsMapLikeTheirSuccessors() {
        for (name, error, expected) in DeprecatedErrorCases.all() {
            let mapped = FoundationModelsClassifier.mapped(error)
            if let expected {
                #expect(mapped as? ClassificationFailure == expected, "\(name)")
            } else {
                #expect(!(mapped is ClassificationFailure), "\(name)")
                #expect(type(of: mapped) == type(of: error), "unchanged: \(name)")
            }
        }
        #expect(DeprecatedErrorCases.all().count == 9, "every case of the deprecated error")
    }

    // MARK: Availability

    @Test func theAvailabilityAsTheStepReadsIt() {
        typealias Availability = SystemLanguageModel.Availability
        let cases: [(Availability, ClassifierAvailability)] = [
            (.available, .available),
            (.unavailable(.modelNotReady), .notReady),
            (.unavailable(.deviceNotEligible), .unavailable(.deviceNotEligible)),
            (.unavailable(.appleIntelligenceNotEnabled), .unavailable(.appleIntelligenceNotEnabled)),
        ]
        for (availability, expected) in cases {
            #expect(FoundationModelsClassifier.availability(availability) == expected)
        }
    }

    // MARK: Schema and options

    @Test func theOptionsAreGreedyWithALimitedAnswer() {
        #expect(
            FoundationModelsClassifier.options == GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 300))
    }

    @Test func theSchemaHasEveryFieldOptionalAndTagsOnlyFromTheList() throws {
        let schema = try Self.json(FoundationModelsClassifier.schema(tags: ["Strom", "Steuer"]))
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["title", "correspondent", "documentType", "tags", "issueDate"])
        #expect((schema["required"] as? [String])?.isEmpty == true, "every field optional")
        #expect(schema["x-order"] as? [String] == ["title", "correspondent", "documentType", "tags", "issueDate"])
        let title = try #require(properties["title"] as? [String: Any])
        #expect(title["type"] as? String == "string")
        #expect(title["description"] as? String == ClassificationPrompt.titleDescription)
        let tags = try #require(properties["tags"] as? [String: Any])
        #expect(tags["type"] as? String == "array")
        #expect(tags["maxItems"] as? Int == 3)
        #expect(tags["minItems"] as? Int == 0)
        let items = try #require(tags["items"] as? [String: Any])
        #expect(items["enum"] as? [String] == ["Strom", "Steuer"])
        #expect(tags["description"] as? String == ClassificationPrompt.tagsDescription)
    }

    @Test func theDateIsThreeIntegersInTheirRanges() throws {
        let schema = try Self.json(FoundationModelsClassifier.schema(tags: []))
        let date = try #require((schema["$defs"] as? [String: Any])?["IssueDate"] as? [String: Any])
        let properties = try #require(date["properties"] as? [String: [String: Any]])
        #expect(Set(date["required"] as? [String] ?? []) == ["day", "month", "year"])
        for (name, range) in [("day", 1...31), ("month", 1...12), ("year", 1900...2100)] {
            #expect(properties[name]?["type"] as? String == "integer", "\(name)")
            #expect(properties[name]?["minimum"] as? Int == range.lowerBound, "\(name)")
            #expect(properties[name]?["maximum"] as? Int == range.upperBound, "\(name)")
        }
    }

    @Test func withoutTagsTheSchemaHasNoTagField() throws {
        let schema = try Self.json(FoundationModelsClassifier.schema(tags: []))
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["title", "correspondent", "documentType", "issueDate"])
    }

    @Test func theTagChoicesAreCapped() throws {
        let known = KnownMetadata(tags: (1...200).map { "Tag \($0)" })
        let schema = try Self.json(FoundationModelsClassifier.schema(tags: ClassificationPrompt.tagChoices(known)))
        let tags = try #require((schema["properties"] as? [String: Any])?["tags"] as? [String: Any])
        #expect((tags["items"] as? [String: Any])?["enum"] as? [String] == (1...150).map { "Tag \($0)" })
    }

    private static func json(_ schema: GenerationSchema) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(schema)) as? [String: Any])
    }
}

/// The real model (#1, part 2, T12): the synthetic bill of the plan's P-b through the classification step. Runs
/// where the model is available (the development Mac, also its iOS simulator on pklnx/dokumentum-legacy#138); skips wherever it is not
/// (the plan's probe P-m found the simulator without it). Its two model tests share the real-ML lane with the
/// Vision suites (`.realML`, pklnx/dokumentum-legacy#428), so the model daemon never serves two of this process's requests at once.
///
/// The simulator of a hosted CI runner (GitHub Actions macOS, 2026-11-12 to 2026-11-20) reports the model as available but lacks model assets: a request
/// can fail with `ModelManagerServices.ModelManagerError` 1026 (pklnx/dokumentum-legacy#170) or 1019 (pklnx/dokumentum-legacy#177). The framework throws that as an
/// `NSError` of the domain `FoundationModels.LanguageModelError`, code -1, with the `ModelManagerError` among its
/// underlying errors; it is not a `LanguageModelError` value, so `catch let error as LanguageModelError` does not
/// match it. The tests first ask the model one trivial question, and both that request and the classification are
/// cancelled with the reason when they fail for missing assets (`missingAssets(_:)`), at any point. Every other
/// error, and every wrong result, fails.
struct FoundationModelsRealModelTests {
    static let availability = SystemLanguageModel.default.availability
    static let skipReason = Comment(rawValue: "The on-device model is not available here: \(availability)")

    static let missingAssetsDomain = FoundationModelsClassifier.missingAssetsDomain
    static let missingAssetsCodes = FoundationModelsClassifier.missingAssetsCodes

    static func missingAssets(_ error: any Error) -> Bool {
        FoundationModelsClassifier.missingAssets(error)
    }

    /// The preflight throws raw errors; classification maps missing assets to `notReady` (pklnx/dokumentum-legacy#172).
    static func unavailableAssets(_ error: any Error) -> Bool {
        missingAssets(error) || error as? ClassificationFailure == .notReady
    }

    /// Runs `body`; cancels the test (a skip with the reason) when it fails because the model has no assets here.
    /// Every other error is thrown on, so it fails the test.
    static func cancellingWithoutAssets<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error where unavailableAssets(error) {
            try cancelWithoutAssets(error)
        }
    }

    static func cancelWithoutAssets(_ error: any Error) throws -> Never {
        try Test.cancel("The on-device model is available but lacks assets here (ModelManagerError): \(error)")
    }

    /// Cancels the test when the model reports itself available but cannot answer a trivial question for lack of
    /// assets. Any other failure of that request fails the test.
    static func requireAnsweringModel() async throws {
        _ = try await cancellingWithoutAssets {
            try await LanguageModelSession().respond(to: "Answer with the word yes.")
        }
    }

    /// The preflight throws raw errors; classification maps missing assets to `notReady` (pklnx/dokumentum-legacy#172).
    ///
    /// The 4-minute net (was 2): the lane can queue one model test behind the other and behind the Vision
    /// cases' work, and a case's total — its queue wait plus its own run — measured 91–94 s under the full iOS
    /// plan of a gate-faithful cycle (pklnx/dokumentum-legacy#428's runs), past half of the old net. The net is the hang bound, not a
    /// check; the request itself still takes seconds (26–47 s under load, 8–11 s idle).
    @Test(.realML, .enabled(if: availability == .available, skipReason), .timeLimit(.minutes(4)))
    func theModelClassifiesASyntheticBill() async throws {
        try await Self.requireAnsweringModel()
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insertClassify(text: syntheticBill)
        try store.insertMetadata(.correspondent, "Stadtwerke Düsseldorf AG")
        try store.insertMetadata(.correspondent, "Hausverwaltung Berger")
        try store.insertMetadata(.documentType, "Rechnung")
        try store.insertMetadata(.tag, "Strom")
        try store.insertMetadata(.tag, "Versicherung")
        let failures = store.failures(deviceA)
        let classifier = ErrorRecordingClassifier(NoRoomRetryingClassifier(FoundationModelsClassifier()))
        let queue = ProcessingQueue(
            container: store.container, deviceID: deviceA, failures: failures, stage: textStage(),
            classifier: classifier, calendar: testCalendar,
            watchdogSleep: ManualDebounce().sleep, now: clock.function)

        let report = await queue.run()

        // A request without assets waits in the queue and cancels the test.
        if let error = classifier.errors.first(where: Self.unavailableAssets) { try Self.cancelWithoutAssets(error) }
        #expect(report.classified == 1, "\(report)")
        let row = try store.classified(id)
        #expect(row.stateRaw == "done")
        // The correspondent is grounded in the text and matched to the existing record, not created again.
        #expect(row.correspondent == "Stadtwerke Düsseldorf AG")
        #expect(try store.correspondents() == ["Hausverwaltung Berger", "Stadtwerke Düsseldorf AG"])
        let date = testCalendar.dateComponents([.year, .month, .day], from: row.documentDate)
        #expect(date.year == 2026 && date.month == 1 && date.day == 14, "\(date)")
        #expect(row.title != "Scan 2027-04-20", "a title was suggested")
        #expect(Set(row.tags).isSubset(of: ["Strom", "Versicherung"]))
    }

    /// T8: a text of the pklnx/dokumentum-legacy#6 cap (500,000 bytes, about 190,000 tokens; the context holds 8,192, P-c, P-d) is cut to
    /// the budget, so the request does not exceed the context. One real ML test at a time across suites
    /// (`.realML`, pklnx/dokumentum-legacy#428), and the one transient error of a late context-size answer (`noRoom`) is retried by
    /// `NoRoomRetryingClassifier` alone. The 4-minute net is the other model test's (measured 94 s of a case's
    /// total under the full iOS plan, pklnx/dokumentum-legacy#428's runs).
    @Test(.realML, .enabled(if: availability == .available, skipReason), .timeLimit(.minutes(4)))
    func aTextOfTheCapIsCutToTheBudget() async throws {
        try await Self.requireAnsweringModel()
        let text = String(repeating: syntheticBill + "\n", count: 500_000 / (syntheticBill.utf8.count + 1))
        #expect(text.utf8.count > 490_000)
        let suggestion = try await Self.cancellingWithoutAssets {
            try await NoRoomRetryingClassifier(FoundationModelsClassifier()).classify(
                text: text, known: KnownMetadata(correspondents: ["Stadtwerke Düsseldorf AG"]))
        }
        #expect(SuggestionRules.check(suggestion, text: text, now: Date()).issueDate != nil, "\(suggestion)")
    }

    /// pklnx/dokumentum-legacy#170, pklnx/dokumentum-legacy#177: the check matches the missing-asset codes in the shape the runner's simulator throws them, also
    /// nested deeper, and nothing else: not another code or domain, not the framework's own errors. Runs everywhere,
    /// without the model.
    @Test func onlyTheMissingAssetCodesMeanMissingAssets() {
        func error(_ domain: String, _ code: Int, under: [NSError] = []) -> NSError {
            NSError(domain: domain, code: code, userInfo: under.isEmpty ? [:] : [NSMultipleUnderlyingErrorsKey: under])
        }
        let assets = error(Self.missingAssetsDomain, 1026)
        let wrapper = "FoundationModels.LanguageModelError"
        #expect(Self.missingAssetsCodes == [1018, 1019, 1026, 1028])
        for code in [1018, 1019, 1026, 1028] {
            #expect(
                Self.missingAssets(error(wrapper, -1, under: [error(Self.missingAssetsDomain, code)])),
                "as on the runner (pklnx/dokumentum-legacy#170, pklnx/dokumentum-legacy#177): \(code)")
        }
        #expect(Self.missingAssets(assets))
        #expect(Self.missingAssets(error(wrapper, -1, under: [error("Other", 1, under: [assets])])), "nested")
        #expect(
            Self.missingAssets(
                NSError(domain: wrapper, code: -1, userInfo: [NSUnderlyingErrorKey: assets])), "single underlying")
        var others: [any Error] = [
            error(wrapper, -1),
            error(wrapper, 1019),
            error(wrapper, -1, under: [error("com.apple.UnifiedAssetFramework", 1026)]),
            error(wrapper, -1, under: [error("com.apple.UnifiedAssetFramework", 1019)]),
        ]
        for code in [1017, 1020, 1025, 1027, 1029, 1030, 1031] {
            others.append(error(wrapper, -1, under: [error(Self.missingAssetsDomain, code)]))
        }
        others += [
            LanguageModelError.guardrailViolation(.init(debugDescription: "guardrail")),
            LanguageModelError.timeout(.init(debugDescription: "timeout")),
            SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "assets")),
            CancellationError(),
        ]
        for other in others {
            #expect(!Self.missingAssets(other), "\(other)")
            #expect(!Self.unavailableAssets(other), "\(other)")
        }
        #expect(Self.unavailableAssets(ClassificationFailure.notReady))
        #expect(!Self.unavailableAssets(ClassificationFailure.declined(.guardrailViolation)))
        #expect(!Self.unavailableAssets(ClassificationFailure.rateLimited(until: nil)))
    }
}

/// The real classifier for the queue, recording each error its requests throw: the queue keeps them to itself.
final class ErrorRecordingClassifier: DocumentClassifying {
    private let base: any DocumentClassifying
    private let recorded = Mutex<[any Error]>([])

    init(_ base: any DocumentClassifying) {
        self.base = base
    }

    var errors: [any Error] { recorded.withLock { $0 } }
    var availability: ClassifierAvailability { base.availability }

    func availabilityChanges() -> AsyncStream<ClassifierAvailability> {
        base.availabilityChanges()
    }

    func classify(text: String, known: KnownMetadata) async throws -> ClassificationSuggestion {
        do {
            return try await base.classify(text: text, known: known)
        } catch {
            recorded.withLock { $0.append(error) }
            throw error
        }
    }
}

/// The deprecated errors, constructed in a deprecated declaration (no warnings) and read through a protocol.
protocol DeprecatedErrorCasesProviding {
    static func cases() -> [(String, any Error, ClassificationFailure?)]
}

enum DeprecatedErrorCases: DeprecatedErrorCasesProviding {
    @available(iOS, deprecated: 27.0)
    @available(macOS, deprecated: 27.0)
    static func cases() -> [(String, any Error, ClassificationFailure?)] {
        typealias Old = LanguageModelSession.GenerationError
        let context = Old.Context(debugDescription: "old")
        return [
            ("refusal", Old.refusal(.init(transcriptEntries: []), context), .declined(.refusal)),
            ("guardrailViolation", Old.guardrailViolation(context), .declined(.guardrailViolation)),
            ("unsupportedLanguageOrLocale", Old.unsupportedLanguageOrLocale(context), .declined(.unsupportedLanguage)),
            ("rateLimited", Old.rateLimited(context), .rateLimited(until: nil)),
            ("assetsUnavailable", Old.assetsUnavailable(context), .notReady),
            ("exceededContextWindowSize", Old.exceededContextWindowSize(context), nil),
            ("decodingFailure", Old.decodingFailure(context), nil),
            ("unsupportedGuide", Old.unsupportedGuide(context), nil),
            ("concurrentRequests", Old.concurrentRequests(context), nil),
        ]
    }
}

extension DeprecatedErrorCasesProviding {
    /// Through the protocol: a direct call of the deprecated function would warn.
    static func all() -> [(String, any Error, ClassificationFailure?)] { cases() }
}

/// The plan's synthetic two-page bill (P-b): 1,498 bytes (UTF-8). The sender is a real public utility, Stadtwerke
/// Düsseldorf AG, with the head-office address, phone number and website of its own imprint (swd-ag.de, "Impressum",
/// read 2026-12-03): no personal data. Everything about the customer is invented: the addressee and the delivery point,
/// "Musterstraße 88, 40210 Düsseldorf", are obviously fictional (a made-up street with a real Düsseldorf postcode;
/// pklnx/dokumentum-legacy#474, pklnx/dokumentum-legacy#479), and so are the customer, contract, meter and invoice numbers, the management name and the figures.
/// The model's answer turns on small details: with "Musterstraße 1" or a Musterstadt postcode in the recipient block
/// it named no correspondent (iOS simulator, 2026-12-02), and neither with a Musterstadt sender nor with a nationwide
/// supplier named without an address (pklnx/dokumentum-legacy#479). With this sender and this recipient both model tests passed 10 of 10,
/// none skipped (`-test-iterations 10`, iPhone 18 Pro simulator, iOS 27.0 (24A434), 2026-12-03, pklnx/dokumentum-legacy#479).
let syntheticBill = """
    Stadtwerke Düsseldorf AG
    Höherweg 100 · 40233 Düsseldorf
    Kundenservice: 0211 821 821 · www.swd-ag.de

    Herrn
    Max Beispiel
    Musterstraße 88
    40210 Düsseldorf

    Jahresabrechnung Strom 2025
    Rechnungsnummer: 4711-2025-0815
    Rechnungsdatum: 14.01.2026
    Kundennummer: 1002003004
    Vertragskonto: 200300400500
    Zählernummer: 1ESY1160123456

    Sehr geehrter Herr Beispiel,

    mit diesem Schreiben erhalten Sie Ihre Jahresabrechnung für den Abrechnungszeitraum 01.01.2025 bis \
    31.12.2025 für die Lieferstelle Musterstraße 88, 40210 Düsseldorf.

    Ihr Verbrauch im Abrechnungszeitraum: 2.184 kWh (Vorjahr: 2.311 kWh)

    Zusammenfassung
    Arbeitspreis 2.184 kWh × 32,41 ct/kWh         707,83 €
    Grundpreis 365 Tage × 0,4467 €/Tag              163,05 €
    Nettobetrag                                     870,88 €
    Umsatzsteuer 19 %                               165,47 €
    Rechnungsbetrag brutto                        1.036,35 €
    Geleistete Abschlagszahlungen (12 × 90,00 €)  1.080,00 €
    Guthaben                                         43,65 €

    Das Guthaben in Höhe von 43,65 € überweisen wir Ihnen in den nächsten Tagen auf Ihr Konto.

    Ihr neuer monatlicher Abschlag ab Februar 2026 beträgt 88,00 €.
    \u{0C}
    Seite 2 von 2

    Erläuterungen zu Ihrer Abrechnung
    Zählerstand am 01.01.2025: 31.204 kWh (abgelesen)
    Zählerstand am 31.12.2025: 33.388 kWh (abgelesen)

    Mit freundlichen Grüßen
    Ihre Stadtwerke Düsseldorf

    Stadtwerke Düsseldorf AG · Sitz Düsseldorf · Geschäftsführung: Erika Mustermann
    """
