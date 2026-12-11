import ChangeoverBridge
import Foundation
import Testing
@testable import Changeover

/// #0250 — two editions of one film from one disc.
///
/// The Terminator 2 Extreme DVD holds the Special Edition as title 1 and the
/// theatrical cut as title 2, both tmdb-280. Through `changeoverctl` that was
/// impossible three ways: `select` had no `--edition`; #0172 refused the same
/// film on a second feature even though the two files would differ; and a
/// refused `select` had already moved the current title before it refused.
///
/// The pure rules are tested on `FeatureSelection` and `AgentSelectionPlan`;
/// the real case is then driven through `AgentActions.select` →
/// `startRipping` with a fake runner on the real two-feature capture, so every
/// assertion about a file name is about the name a job was actually given.
@MainActor
struct FeatureEditionTests {

    // MARK: - Pure: FeatureSelection

    private func twoFeatures() -> FeatureSelection {
        var selection = FeatureSelection()
        selection.setFeatures([1, 2])
        return selection
    }

    @Test func theSameFilmWithDifferentEditionsIsAccepted() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: 280, for: 2, discEdition: nil)
        #expect(selection.movieID(for: 1) == 280)
        #expect(selection.movieID(for: 2) == 280)
        #expect(selection.alreadyChosenElsewhere == nil)
        #expect(selection.effectiveEdition(for: 1, discEdition: nil) == "Special Edition")
        #expect(selection.effectiveEdition(for: 2, discEdition: nil) == nil)
    }

    @Test func theSameFilmWithTheSameEditionIsRefused() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: 280, for: 2, edition: "Special Edition", discEdition: nil)
        #expect(selection.movieID(for: 2) == nil, "refused, not moved")
        #expect(selection.movieID(for: 1) == 280)
        #expect(selection.alreadyChosenElsewhere?.heldBy == 1)
    }

    @Test func twoUntaggedCopiesOfOneFilmAreRefused() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, discEdition: nil)
        selection.choose(movieID: 280, for: 2, discEdition: nil)
        #expect(selection.movieID(for: 2) == nil, "both would be the plain file name")
    }

    @Test func editionsAreComparedFolded() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Collector's Edition", discEdition: nil)
        selection.choose(movieID: 280, for: 2, edition: "Collectors Edition", discEdition: nil)
        #expect(selection.movieID(for: 2) == nil)
    }

    /// An override equal to the disc's default is the same file as inheriting it.
    @Test func anOverrideEqualToTheDiscEditionCollides() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, discEdition: "Special Edition")
        selection.choose(movieID: 280, for: 2, edition: "Special Edition", discEdition: "Special Edition")
        #expect(selection.movieID(for: 2) == nil)
    }

    /// `""` is a statement ("the ordinary release"), not an absence, so it beats
    /// an edition the volume label seeded.
    @Test func anExplicitEmptyEditionBeatsTheDiscsDefault() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, discEdition: "Special Edition")
        selection.choose(movieID: 280, for: 2, edition: "", discEdition: "Special Edition")
        #expect(selection.movieID(for: 2) == 280)
        #expect(selection.effectiveEdition(for: 1, discEdition: "Special Edition") == "Special Edition")
        #expect(selection.effectiveEdition(for: 2, discEdition: "Special Edition") == nil)
    }

    @Test func twoDifferentFilmsStillNeverCollide() {
        var selection = twoFeatures()
        selection.choose(movieID: 1, for: 1, discEdition: nil)
        selection.choose(movieID: 2, for: 2, discEdition: nil)
        #expect(selection.alreadyChosenElsewhere == nil)
        #expect(selection.runnableFeatures == [1, 2])
    }

    @Test func settingAnEditionThatWouldCollideIsRefused() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: 280, for: 2, discEdition: nil)
        let refused = selection.setEdition("Special Edition", for: 2, discEdition: nil)
        #expect(!refused)
        #expect(selection.effectiveEdition(for: 2, discEdition: nil) == nil, "unchanged")
        let accepted = selection.setEdition("Theatrical Cut", for: 2, discEdition: nil)
        #expect(accepted)
        #expect(selection.effectiveEdition(for: 2, discEdition: nil) == "Theatrical Cut")
    }

    @Test func clearingTheFilmDropsItsEditionOverride() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: nil, for: 1)
        #expect(selection.editions[1] == nil)
    }

    @Test func aBonusFeatureAndAFreshScanDropTheOverride() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: 281, for: 2, discEdition: nil)
        selection.markAsBonusFeature(of: 2, label: "Making of", for: 1)
        #expect(selection.editions[1] == nil)

        var other = twoFeatures()
        other.choose(movieID: 280, for: 2, edition: "Special Edition", discEdition: nil)
        other.setFeatures([1, 3])
        #expect(other.editions.isEmpty)
    }

    @Test func aCutOfOneFilmSharesAFolderWithTheEarlierOne() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        selection.choose(movieID: 280, for: 2, discEdition: nil)
        #expect(!selection.sharesFolderWithEarlierFeature(1))
        #expect(selection.sharesFolderWithEarlierFeature(2))
    }

    // MARK: - Pure: AgentSelectionPlan

    private static let mounted = "11111111-1111-1111-1111-111111111111"

    private func decide(_ request: SelectionRequest, selection: FeatureSelection,
                        current: Int? = 1) -> AgentSelectionPlan.Decision {
        AgentSelectionPlan.decide(
            request: request, mountedInsertionID: Self.mounted,
            scannedTitleIndices: [1, 2, 3], isRunning: false, isConfigured: true,
            featureSelection: selection, discEdition: nil, currentTitleIndex: current)
    }

    private func refusal(_ decision: AgentSelectionPlan.Decision) -> (outcome: String, reason: String)? {
        if case .refuse(let outcome, let reason) = decision { return (outcome, reason) }
        return nil
    }

    @Test func editionWithExtrasOnlyIsRefused() {
        let decision = decide(
            SelectionRequest(movieID: 280, extras: [.init(titleIndex: 3)], extrasOnly: true,
                             edition: "Special Edition"),
            selection: FeatureSelection())
        #expect(refusal(decision)?.reason.contains("--extras-only") == true)
    }

    @Test func anEditionOnAMultiFeatureDiscNeedsAFeature() {
        let decision = decide(
            SelectionRequest(movieID: 280, edition: "Special Edition"),
            selection: twoFeatures(), current: nil)
        #expect(refusal(decision)?.reason.contains("--feature-title") == true)
    }

    @Test func aSecondCopyWithTheSameEditionIsRefusedBeforeAnythingMoves() {
        var selection = twoFeatures()
        selection.choose(movieID: 280, for: 1, edition: "Special Edition", discEdition: nil)
        let decision = decide(
            SelectionRequest(movieID: 280, featureTitle: 2, edition: "Special Edition"),
            selection: selection)
        let refused = refusal(decision)
        #expect(refused?.reason.contains("same edition") == true)
        #expect(refused?.reason.contains("--edition") == true, "says what would fix it")
    }

    @Test func anUnknownSkipIsRefusedByThePlan() {
        let decision = decide(
            SelectionRequest(movieID: 280, featureTitle: 2, skipFeatures: [9]),
            selection: twoFeatures())
        #expect(refusal(decision)?.reason.contains("not features") == true)
    }

    @Test func anExtraThatIsTheCurrentFeatureIsRefusedByThePlan() {
        let decision = decide(
            SelectionRequest(extras: [.init(titleIndex: 1)]),
            selection: twoFeatures(), current: 1)
        #expect(refusal(decision)?.reason.contains("already the feature") == true)
    }

    // MARK: - Library narrowing

    private func present(_ files: String...) -> LibraryCheck {
        .done(tmdbID: "280", .present([
            LibraryEntry(folderName: "F", folderPath: "/F",
                         files: files.map { LibraryFile(name: $0, sizeBytes: 1) })
        ]))
    }

    @Test func aFolderHoldingOnlyOneCutLeavesTheOtherAbsent() {
        let onlySpecial = present("T2 (1991) {edition-Special Edition}.mp4")
        #expect(LibraryMatch.narrowed(onlySpecial, toEdition: "Special Edition") == onlySpecial)
        #expect(LibraryMatch.narrowed(onlySpecial, toEdition: nil) == .done(tmdbID: "280", .absent))

        let onlyPlain = present("T2 (1991).mp4")
        #expect(LibraryMatch.narrowed(onlyPlain, toEdition: nil) == onlyPlain)
        #expect(LibraryMatch.narrowed(onlyPlain, toEdition: "Special Edition") == .done(tmdbID: "280", .absent))
        #expect(LibraryMatch.narrowed(.idle, toEdition: nil) == .idle)
    }

    // MARK: - The real case, through the production path

    private static let disc = DiscInsertion(
        mountURL: URL(fileURLWithPath: "/Volumes/TERMINATOR_2_EXTREME_DISC1"),
        deviceNode: "disk6", discID: "disc-t2")

    private static func doubleFeatureScan() throws -> ScanState {
        let text = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/discs/uncle-buck-great-outdoors/scan.json"),
            encoding: .utf8)
        let output = HandBrakeScanParser.parse(text, volumeName: "TERMINATOR_2_EXTREME_DISC1", driveName: "joe")
        return .scanned(DiscScanner.Result(
            disc: output.disc, mainFeatureIndex: output.mainFeatureIndex, warnings: []))
    }

    private static func terminator() throws -> TMDBMovie {
        try JSONDecoder().decode(TMDBMovie.self, from: Data(
            #"{"id": 280, "title": "Terminator 2: Judgment Day", "release_date": "1991-07-03", "poster_path": null}"#.utf8))
    }

    private static let special = "Terminator 2- Judgment Day (1991) {edition-Special Edition}.mp4"
    private static let plain = "Terminator 2- Judgment Day (1991).mp4"

    @MainActor
    final class Ledger {
        var fileNames: [String] = []
        var extras: [[Int]] = []
    }

    private func makeFlow(_ given: Ledger? = nil) throws -> (JobController, RipFlowController, AppSettings) {
        let ledger = given ?? Ledger()
        let jobs = JobController(
            runner: { context, _ in
                context.phase(.encoding)
                ledger.fileNames.append(context.metadata.fileName)
                context.phase(.organizing)
                return .succeeded(destination: URL(fileURLWithPath: "/tmp/\(context.metadata.fileName)"))
            },
            ejector: PipelineTestSupport.fakeEject)
        jobs.insertedDisc = Self.disc
        jobs.menuState = .unavailable(.noMenus)
        jobs.scanState = try Self.doubleFeatureScan()
        let flow = RipFlowController()
        flow.autoStartSleeper = { _ in }
        let settings = AppSettings()
        settings.plexMediaRoot = NSTemporaryDirectory()
        settings.tmdbAPIKey = "test-key-unused"
        flow.reconcile(jobs: jobs, apiKey: "", settings: settings)
        let film = try Self.terminator()
        for feature in flow.featureSelection.features {
            try #require(flow.featureSearch(feature)).results = [film]
        }
        return (jobs, flow, settings)
    }

    /// The three commands from the issue, as `AgentActions.select` receives them.
    private func nameBothCuts(_ jobs: JobController, _ flow: RipFlowController,
                              _ settings: AppSettings) async -> [ActionResult] {
        let first = await AgentActions.select(
            SelectionRequest(movieID: 280, featureTitle: 1, edition: "Special Edition"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        let second = await AgentActions.select(
            SelectionRequest(movieID: 280, featureTitle: 2),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        return [first, second]
    }

    private func settle(_ jobs: JobController) async throws {
        var spins = 0
        while jobs.isRunning && spins < 100_000 { await Task.yield(); spins += 1 }
        try #require(!jobs.isRunning, "the job never finished")
    }

    @Test func twoCutsOfOneFilmPlanTwoFilesInOneFolder() async throws {
        let ledger = Ledger()
        let (jobs, flow, settings) = try makeFlow(ledger)
        try #require(flow.featureSelection.features == [1, 2])

        let results = await nameBothCuts(jobs, flow, settings)
        for result in results { #expect(result.done, "refused: \(result.detail)") }

        let planned = flow.plannedFilms(jobs: jobs)
        #expect(planned.map(\.feature) == [1, 2])
        #expect(planned.map(\.metadata.fileName) == [Self.special, Self.plain])
        #expect(Set(planned.map(\.metadata.folderName)).count == 1)
        #expect(planned.first?.metadata.folderName == "Terminator 2- Judgment Day (1991) {tmdb-280}")

        #expect(flow.startRipping(jobs: jobs, settings: settings))
        flow.evaluateAutoStart(jobs: jobs, settings: settings)
        try await settle(jobs)
        flow.evaluateAutoStart(jobs: jobs, settings: settings)
        try await settle(jobs)
        #expect(ledger.fileNames == [Self.special, Self.plain], "both cuts were encoded, to two files")
    }

    @Test func theSameEditionOnBothFeaturesIsRefusedAndLeavesTheSelectionAlone() async throws {
        let (jobs, flow, settings) = try makeFlow()
        _ = await nameBothCuts(jobs, flow, settings)
        let clash = await AgentActions.select(
            SelectionRequest(movieID: 280, featureTitle: 1, edition: "Special Edition"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        // Feature 1 already holds it with that edition: re-naming itself is fine.
        #expect(clash.done)

        let collide = await AgentActions.select(
            SelectionRequest(movieID: 280, featureTitle: 2, edition: "Special Edition"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        #expect(!collide.done)
        #expect(collide.detail.contains("same edition"))
        #expect(flow.featureSelection.effectiveEdition(for: 2, discEdition: flow.edition) == nil)
        #expect(flow.plannedFilms(jobs: jobs).map(\.metadata.fileName) == [Self.special, Self.plain])
    }

    /// The issue's third defect, for every kind of refusal: the current title,
    /// the choices, the extras and the Start gate are exactly as they were.
    @Test func aRefusedSelectChangesNothing() async throws {
        let (jobs, flow, settings) = try makeFlow()
        let first = await AgentActions.select(
            SelectionRequest(movieID: 280, featureTitle: 1, edition: "Special Edition"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        try #require(first.done)
        try #require(jobs.selectedTitleIndex == 1)

        let refusals: [SelectionRequest] = [
            // The issue's case: no --query and the film is not in feature 2's results.
            SelectionRequest(movieID: 999_999, featureTitle: 2),
            // A query that finds nothing is refused in the probe.
            SelectionRequest(movieID: 999_999, query: "", featureTitle: 2),
            // One film twice with one edition.
            SelectionRequest(movieID: 280, featureTitle: 2, edition: "Special Edition"),
            // A skip of a title that is not a feature, alongside a valid move.
            SelectionRequest(featureTitle: 2, skipFeatures: [42]),
            // An extra that is the feature the call moves to.
            SelectionRequest(featureTitle: 2, extras: [.init(titleIndex: 2)]),
            // A feature the disc does not have.
            SelectionRequest(movieID: 280, featureTitle: 99),
        ]
        for request in refusals {
            let titleBefore = jobs.selectedTitleIndex
            let selectionBefore = flow.featureSelection
            let extrasBefore = jobs.selectedExtraTitleIndices
            let gateBefore = flow.startDecision(jobs: jobs)

            let result = await AgentActions.select(
                request, jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
            #expect(!result.done, "should have been refused: \(request)")
            #expect(jobs.selectedTitleIndex == titleBefore, "moved the current title: \(request)")
            #expect(flow.featureSelection.choices == selectionBefore.choices)
            #expect(flow.featureSelection.editions == selectionBefore.editions)
            #expect(flow.featureSelection.skipped == selectionBefore.skipped)
            #expect(jobs.selectedExtraTitleIndices == extrasBefore)
            #expect(flow.startDecision(jobs: jobs) == gateBefore, "moved the Start gate: \(request)")
        }
    }

    /// The real danger of the second file: it must not read as "already in Plex"
    /// because the first one is.
    @Test func theSpecialEditionInThePlexLibraryDoesNotHideTheTheatricalCut() async throws {
        let ledger = Ledger()
        let (jobs, flow, settings) = try makeFlow(ledger)
        _ = await nameBothCuts(jobs, flow, settings)

        let library = LibraryLookup.present([
            LibraryEntry(folderName: "Terminator 2- Judgment Day (1991) {tmdb-280}",
                         folderPath: "/Movies/T2",
                         files: [LibraryFile(name: Self.special, sizeBytes: 5_000_000_000)])
        ])
        await flow.checkLibraryForFeature(1, settings: settings, probe: { _, _ in library })
        await flow.checkLibraryForFeature(2, settings: settings, probe: { _, _ in library })

        if case .present = flow.libraryStatus(for: 1) {} else {
            Issue.record("the Special Edition is in Plex and feature 1 should read present")
        }
        if case .absent = flow.libraryStatus(for: 2) {} else {
            Issue.record("feature 2 (the plain cut) must NOT read as already in Plex")
        }
        #expect(flow.importableFeatureCount == 1)

        #expect(flow.startRipping(jobs: jobs, settings: settings))
        flow.evaluateAutoStart(jobs: jobs, settings: settings)
        try await settle(jobs)
        #expect(ledger.fileNames == [Self.plain], "only the cut Plex does not have is encoded")
        let plan = try #require(flow.ripPlan)
        #expect(plan.entries.first?.state == .skipped(reason: "already in Plex"))
    }

    @Test func sharedExtrasGoToTheFirstCutOnly() async throws {
        let (jobs, flow, settings) = try makeFlow()
        _ = await nameBothCuts(jobs, flow, settings)
        let extra = await AgentActions.select(
            SelectionRequest(extras: [.init(titleIndex: 3, kind: "Trailers", label: "Trailer")]),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        try #require(extra.done, "\(extra.detail)")

        #expect(flow.extraTitleIndices(forFilmForTesting: 1, jobs: jobs) == [3])
        #expect(flow.extraTitleIndices(forFilmForTesting: 2, jobs: jobs) == [],
                "the second cut shares the folder, so it must not re-encode them")
    }

    @Test func editionAloneRenamesAFeatureThatAlreadyHasItsFilm() async throws {
        let (jobs, flow, settings) = try makeFlow()
        _ = await nameBothCuts(jobs, flow, settings)
        let result = await AgentActions.select(
            SelectionRequest(featureTitle: 2, edition: "Theatrical Cut"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        #expect(result.done, "\(result.detail)")
        #expect(flow.plannedFilms(jobs: jobs).map(\.metadata.edition) == ["Special Edition", "Theatrical Cut"])

        let clear = await AgentActions.select(
            SelectionRequest(featureTitle: 2, edition: ""),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        #expect(clear.done, "\(clear.detail)")
        #expect(flow.plannedFilms(jobs: jobs).map(\.metadata.fileName) == [Self.special, Self.plain])
    }

    @Test func aSingleFeatureDiscTakesTheEditionStraightIntoTheFlow() async throws {
        let jobs = JobController(
            runner: { _, _ in .succeeded(destination: URL(fileURLWithPath: "/tmp/x.mp4")) },
            ejector: PipelineTestSupport.fakeEject)
        jobs.insertedDisc = DiscInsertion(
            mountURL: URL(fileURLWithPath: "/Volumes/FARGO"), deviceNode: "disk6", discID: "d")
        jobs.menuState = .unavailable(.noMenus)
        let titles = [DiscTitle(index: 1, durationSeconds: 6_645, chapterCount: 21,
                                sizeBytes: 1, outputFileName: nil)]
        jobs.scanState = .scanned(DiscScanner.Result(
            disc: DiscInfo(volumeName: "FARGO", driveName: "disk6", titles: titles),
            mainFeatureIndex: 1, warnings: []))
        let flow = RipFlowController()
        let settings = AppSettings()
        settings.plexMediaRoot = NSTemporaryDirectory()
        settings.tmdbAPIKey = "k"
        flow.reconcile(jobs: jobs, apiKey: "", settings: settings)
        flow.search.present(query: "t2", results: [try Self.terminator()])

        let result = await AgentActions.select(
            SelectionRequest(movieID: 280, edition: "Special Edition"),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        #expect(result.done, "\(result.detail)")
        #expect(flow.edition == "Special Edition")
        #expect(result.film?.fileName == Self.special)

        let cleared = await AgentActions.select(
            SelectionRequest(edition: ""),
            jobs: jobs, flow: flow, settings: settings, sessionsAttached: 1)
        #expect(cleared.done)
        #expect(flow.edition == "")
    }

    // MARK: - Projection

    @Test func statusReportsEachPlannedFilmAndTheCurrentTitle() async throws {
        let (jobs, flow, settings) = try makeFlow()
        _ = await nameBothCuts(jobs, flow, settings)

        let status = BridgeStatusReader.snapshot(
            jobs: jobs, flow: flow, settings: settings, launchDate: Date(),
            clients: 1, sessions: 1, agents: 1, brokerRegistered: false)

        let films = try #require(status.films)
        #expect(films.map(\.featureTitle) == [1, 2])
        #expect(films.map(\.edition) == ["Special Edition", nil])
        #expect(films.map(\.fileName) == [Self.special, Self.plain])
        #expect(Set(films.map(\.folderName)).count == 1)
        #expect(films.map(\.active) == [false, true], "title 2 was named last, so it is current")
        #expect(status.scan.selectedTitleIndex == 2)
        #expect(films.allSatisfy { $0.state == "waiting" })
        // The singular `film` follows the active feature's edition too.
        #expect(status.film?.fileName == Self.plain)

        let lines = status.humanLines.filter { $0.contains("planned film") }
        #expect(lines.count == 2)
    }

    @Test func aChangeInThePlannedFilmsIsAnEvent() throws {
        func film(_ title: Int, _ edition: String?, state: String = "waiting") -> PlannedFilmStatus {
            PlannedFilmStatus(
                featureTitle: title, title: "T2", year: "1991", tmdbID: "280", edition: edition,
                folderName: "F", fileName: edition.map { "T2 {edition-\($0)}.mp4" } ?? "T2.mp4",
                state: state)
        }
        let one = BridgeFixtures.status(disc: BridgeFixtures.disc(), films: [film(1, "Special Edition")])
        let two = BridgeFixtures.status(disc: BridgeFixtures.disc(),
                                        films: [film(1, "Special Edition"), film(2, nil)])
        let drafts = BridgeStatusDiff.drafts(from: one, to: two)
        #expect(drafts.contains { $0.summary.hasPrefix("planned films:") })

        // A job moving from waiting to running is not a plan change.
        let running = BridgeFixtures.status(
            disc: BridgeFixtures.disc(),
            films: [film(1, "Special Edition", state: "running"), film(2, nil)])
        #expect(!BridgeStatusDiff.drafts(from: two, to: running).contains { $0.summary.hasPrefix("planned films:") })
    }
}
