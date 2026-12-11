// BridgeStatusDiff.swift

import Foundation

/// Turns two consecutive snapshots into the events a `watch` session should be
/// told about.
///
/// **Why a diff rather than notifications at the interesting moments.** The
/// alternative — calling an emitter from `DVDMonitor`'s insertion callback, from
/// `applyScanOutcome`, from `Job.advance(to:)`, from the identification paths —
/// would put a line of XPC bookkeeping into every one of those, and the rule
/// this ticket is held to is that *the rip flow must behave identically when no
/// CLI is attached*. Every such call site is a place the flow could later come
/// to depend on a client, and a place a future edit can forget. Diffing instead
/// means the flow is untouched: the app already republishes its state through
/// `@Observable`, the feed re-reads it, and this function decides what changed.
///
/// It also makes the interesting half of the feature a pure function over two
/// values, which is the only kind of coverage available here — UI tests are
/// forbidden in this project and the XPC transport itself is verified by hand.
///
/// **What it deliberately does not do.** It emits nothing for a scan entering
/// `scanning`, because that is the app starting work nobody asked about and
/// announcing it would double every disc insertion. It emits nothing for a
/// change in library-check state on its own, because "we looked and the film is
/// already there" shows up where it matters, as a `StartDecision`. And it
/// throttles progress to whole percentage points, because HandBrake's progress
/// lines arrive several times a second and a consumer reading JSONL does not
/// want 4,000 lines for one encode.
public enum BridgeStatusDiff {

    /// One event, before a session id and a sequence number are attached.
    ///
    /// The payload fields are copied off the *new* snapshot rather than
    /// described, so the feed's job is purely mechanical and this function's
    /// output is directly comparable in a test.
    public struct EventDraft: Equatable, Sendable {
        public var kind: String
        public var summary: String
        public var disc: DiscStatus?
        public var scan: ScanStatus?
        public var film: FilmStatus?
        public var job: JobStatus?
        public var flow: FlowStatus?
        public var start: StartStatus?

        public init(
            kind: String,
            summary: String,
            disc: DiscStatus? = nil,
            scan: ScanStatus? = nil,
            film: FilmStatus? = nil,
            job: JobStatus? = nil,
            flow: FlowStatus? = nil,
            start: StartStatus? = nil
        ) {
            self.kind = kind
            self.summary = summary
            self.disc = disc
            self.scan = scan
            self.film = film
            self.job = job
            self.flow = flow
            self.start = start
        }
    }

    /// What makes two plans "the same plan" to the event feed.
    static func planIdentity(_ films: [PlannedFilmStatus]?) -> [String] {
        (films ?? []).map {
            "\($0.featureTitle)|\($0.tmdbID)|\($0.edition ?? "")|\($0.fileName)"
                + "|\($0.state == PlannedFilmStatus.skippedState)"
        }
    }

    /// The events implied by moving from `old` to `new`.
    ///
    /// `old == nil` means this is the first snapshot of a session, which emits
    /// nothing: the session's opening event already carries the whole snapshot,
    /// and replaying "a disc was inserted" for a disc that went in ten minutes
    /// ago would be a lie about when it happened.
    ///
    /// Order is causal, not alphabetical. A disc swap really does produce an
    /// eject followed by an insert, and a consumer that sees them the other way
    /// round would conclude the drive is empty.
    public static func drafts(from old: BridgeStatus?, to new: BridgeStatus) -> [EventDraft] {
        guard let old else { return [] }
        var drafts: [EventDraft] = []

        // 1. The disc. Compared by `insertionID`, never by label or `discID`:
        //    two discs with no resolvable identity can mount at the same path
        //    with the same device node, and a swap between them must not read as
        //    "nothing happened".
        let discChanged = old.disc?.insertionID != new.disc?.insertionID
        if discChanged {
            if let departed = old.disc {
                drafts.append(
                    EventDraft(
                        kind: BridgeEvent.Kind.discEjected,
                        summary: "the disc left the drive — \(departed.label)",
                        flow: new.flow,
                        start: new.start
                    )
                )
            }
            if let arrived = new.disc {
                drafts.append(
                    EventDraft(
                        kind: BridgeEvent.Kind.discInserted,
                        summary: "a disc went in — \(arrived.label)",
                        disc: arrived,
                        scan: new.scan,
                        flow: new.flow,
                        start: new.start
                    )
                )
            }
        }

        // 2. The scan, but only once it has settled.
        if old.scan.state != new.scan.state, ScanStatus.State.isTerminal(new.scan.state) {
            let summary: String = if new.scan.state == ScanStatus.State.failed {
                "the scan failed — \(new.scan.failure ?? "no reason given")"
            } else {
                "the scan found \(new.scan.titleCount ?? 0) title(s)"
                    + (new.scan.mainFeatureIndex.map { ", main feature \($0)" } ?? "")
            }
            drafts.append(
                EventDraft(
                    kind: BridgeEvent.Kind.scanFinished,
                    summary: summary,
                    disc: new.disc,
                    scan: new.scan,
                    flow: new.flow,
                    start: new.start
                )
            )
        }

        // 3. Identification. Suppressed when the disc itself changed in the same
        //    step: the insert event already said what is (or is not) known about
        //    the new disc, and a second line saying "no film identified" for a
        //    disc that has been in the drive for a quarter of a second is noise
        //    an agent would have to learn to ignore.
        if !discChanged, old.film?.identity != new.film?.identity {
            if let film = new.film {
                // #0200 — name the actual decider. "chosen by hand" covered an
                // agent's pick too, which is the one case a watching agent most
                // needs told apart from the app's own guess.
                let how: String
                switch film.chosenBy {
                case FilmStatus.Chooser.user:  how = "chosen by the user"
                case FilmStatus.Chooser.agent: how = "chosen by an agent"
                default: how = film.resolvedBy ?? "inferred"
                }
                drafts.append(
                    EventDraft(
                        kind: BridgeEvent.Kind.identificationSettled,
                        summary: "identified as \(film.title) (\(film.year)) "
                            + "{tmdb-\(film.tmdbID)} — \(how)",
                        disc: new.disc,
                        film: film,
                        flow: new.flow,
                        start: new.start
                    )
                )
            } else if new.disc != nil {
                drafts.append(
                    EventDraft(
                        kind: BridgeEvent.Kind.identificationSettled,
                        summary: "no film is identified for this disc any more",
                        disc: new.disc,
                        flow: new.flow,
                        start: new.start
                    )
                )
            }
        }

        // 3b. #0250 — the plan, when it holds more than one film. A single film
        //     is already `film`'s event; this is for the disc whose second
        //     `select` changed which files will be written without changing the
        //     film the window is showing. Compared on identity only (feature,
        //     film, edition, file, skipped) so a library check or a job moving
        //     from waiting to running is not a plan change.
        if !discChanged,
           (old.films?.count ?? 0) >= 2 || (new.films?.count ?? 0) >= 2,
           BridgeStatusDiff.planIdentity(old.films) != BridgeStatusDiff.planIdentity(new.films) {
            let lines = (new.films ?? []).map {
                "title \($0.featureTitle) → \($0.fileName)\($0.state == PlannedFilmStatus.skippedState ? " (skipped)" : "")"
            }
            drafts.append(
                EventDraft(
                    kind: BridgeEvent.Kind.identificationSettled,
                    summary: lines.isEmpty
                        ? "no films are planned for this disc any more"
                        : "planned films: " + lines.joined(separator: "; "),
                    disc: new.disc,
                    film: new.film,
                    flow: new.flow,
                    start: new.start
                )
            )
        }

        // 4. The job. A job that reached a terminal phase reports *finished*
        //    rather than a phase change: they are the same edge, and emitting
        //    both would make "has it finished?" a question with two answers.
        drafts.append(contentsOf: jobDrafts(from: old, to: new))

        // 5. The screen, last, because by now everything that moved it has been
        //    reported and this is the summary of where that left the app.
        if old.flow.step != new.flow.step
            || old.flow.stepDetail != new.flow.stepDetail
            || old.flow.discPhase != new.flow.discPhase
        {
            drafts.append(
                EventDraft(
                    kind: BridgeEvent.Kind.flowStepChanged,
                    summary: "step \(new.flow.discPhaseNumber) of \(new.flow.discPhaseCount), "
                        + "\(new.flow.discPhaseTitle.lowercased()) — showing \(new.flow.step)",
                    flow: new.flow,
                    start: new.start
                )
            )
        }

        // 6. The gate, when nothing above has already carried the new decision.
        //    A library check finishing, or a title being ticked, changes whether
        //    Start works without changing the screen — and "the gate just
        //    opened" is the single most useful thing a waiting agent can be
        //    told.
        if old.start.decision != new.start.decision,
           !drafts.contains(where: { $0.start != nil })
        {
            drafts.append(
                EventDraft(
                    kind: BridgeEvent.Kind.startDecisionChanged,
                    summary: new.start.permitted
                        ? "Start is available — \(new.start.decision)"
                        : "Start is refused — \(new.start.reason ?? new.start.decision)",
                    flow: new.flow,
                    start: new.start
                )
            )
        }

        return drafts
    }

    // MARK: - Job

    private static func jobDrafts(from old: BridgeStatus, to new: BridgeStatus) -> [EventDraft] {
        finishedJobDrafts(from: old, to: new) + currentJobDrafts(from: old, to: new)
    }

    /// #0243 — a job that finished and was replaced in the same breath.
    ///
    /// On a double feature job 1 reaches a terminal phase and job 2 starts 55 ms
    /// later, so `job` goes from job 1 `organizing` straight to job 2 `starting`
    /// between two snapshots, and job 1's terminal state is never seen by
    /// `currentJobDrafts` below — which only ever looks at `new.job`. No
    /// `job.finished` was emitted for it, while `import`'s own help tells an
    /// agent to wait on exactly that event for exactly that id. The agent waited
    /// forever: a hang, not a cosmetic gap.
    ///
    /// Separate from `currentJobDrafts` rather than folded into it, because the
    /// two answer different questions — "did the job being reported change
    /// state" and "did a job end without ever being reported as ended" — and the
    /// second has to fire even when nothing else about the snapshot moved.
    ///
    /// `lastFinished` is `nil` whenever the finished job is still the reported
    /// one, which is the single-film case, so this cannot double-report what the
    /// ordinary phase transition already says.
    private static func finishedJobDrafts(from old: BridgeStatus,
                                          to new: BridgeStatus) -> [EventDraft] {
        // The guard is on the PREVIOUS snapshot's job, not on `lastFinished`
        // changing. That distinction is the whole fix for the regression this
        // shipped with.
        //
        // Keying on "`lastFinished` is new" replayed a finish that had already
        // been announced: Dragnet's job ended and was reported normally while it
        // was still `status.job`, then #0232 cleared it when the disc left, and
        // the NEXT disc's job starting made it newly non-nil — so a succeeded
        // event for a job finished the previous day was emitted in the same
        // millisecond as the new job's `starting`. A waiter that keys on
        // "job.finished arrived" rather than on the id tried to eject 0.4 s into
        // an encode.
        //
        // What this is actually for is narrow: a job that was **mid-flight in
        // the last snapshot** and has been replaced without ever being seen
        // terminal. If the previous snapshot already showed it terminal, the
        // ordinary phase transition announced it and there is nothing to add.
        guard let finished = new.lastFinished,
              let previous = old.job,
              previous.id == finished.id,
              !JobStatus.isTerminal(previous.phase)
        else { return [] }
        let detail = finished.failureReason.map { " — \($0)" } ?? ""
        return [
            EventDraft(
                kind: BridgeEvent.Kind.jobFinished,
                summary: "the job \(finished.outcome ?? finished.phase)\(detail)",
                disc: new.disc,
                film: finished.film ?? new.film,
                job: finished,
                flow: new.flow,
                start: new.start
            )
        ]
    }

    private static func currentJobDrafts(from old: BridgeStatus,
                                         to new: BridgeStatus) -> [EventDraft] {
        guard let job = new.job else { return [] }
        let previous = old.job

        // A different job id is a new job, whatever the phases say.
        let isNewJob = previous?.id != job.id
        let phaseChanged = isNewJob || previous?.phase != job.phase

        if phaseChanged, JobStatus.isTerminal(job.phase) {
            // #0205 — a cancel says who asked for it.
            //
            // The event already fired for a cancel, because `cancelled` is a
            // terminal phase; what it did not say was the decider. A watcher
            // could infer "the user did it" from no `agent.action` arriving
            // beside it, and inference from a missing message is exactly what
            // #0200 removed for `chosenBy`.
            // #0229 — a job that lost extras says so in the line an agent
            // reads, rather than only in a field it has to go and look at.
            // "succeeded" reads as a complete import and is not one when a
            // featurette was dropped along the way.
            let lost = (job.extras ?? []).filter {
                $0.state.map(PlannedExtra.State.unproduced.contains) ?? false
            }.count
            let extrasNote = lost > 0
                ? " — \(lost) extra(s) did not make it"
                : ""
            let detail = job.failureReason.map { " — \($0)" }
                ?? job.cancelledBy.map { " — \(JobStatus.cancelledByPhrase($0))" }
                ?? extrasNote
            return [
                EventDraft(
                    kind: BridgeEvent.Kind.jobFinished,
                    summary: "the job \(job.outcome ?? job.phase)\(detail)",
                    disc: new.disc,
                    film: job.film ?? new.film,
                    job: job,
                    flow: new.flow,
                    start: new.start
                )
            ]
        }

        if phaseChanged {
            let film = job.film.map { " — \($0.title) (\($0.year))" } ?? ""
            return [
                EventDraft(
                    kind: BridgeEvent.Kind.jobPhaseChanged,
                    summary: "the job is \(job.phase)\(film)",
                    disc: new.disc,
                    film: job.film,
                    job: job,
                    flow: new.flow,
                    start: new.start
                )
            ]
        }

        // Progress, throttled to whole percentage points. HandBrake reports
        // several times a second; a consumer reading one JSON object per line
        // does not want four thousand of them for one encode.
        //
        // A change of `unit` also qualifies even at the same whole percent: the
        // step from the feature encode to "extra 1 of 3" is a real transition
        // that happens to carry no phase change, because both are `extras`-free
        // work inside one phase.
        if let percent = job.percent {
            let previousWhole = previous?.percent.map { Int($0.rounded(.down)) }
            let whole = Int(percent.rounded(.down))
            if previousWhole != whole || previous?.unit != job.unit {
                return [
                    EventDraft(
                        kind: BridgeEvent.Kind.jobProgress,
                        summary: progressSummary(job, percent: whole),
                        job: job
                    )
                ]
            }
        }

        return []
    }

    private static func progressSummary(_ job: JobStatus, percent: Int) -> String {
        var parts = ["\(percent)%"]
        switch job.unit {
        case "extra":
            if let index = job.extraIndex, let count = job.extraCount {
                parts.append("extra \(index) of \(count)")
            } else {
                parts.append("extra")
            }
        case let unit?:
            parts.append(unit)
        case nil:
            break
        }
        if let eta = job.etaSeconds {
            parts.append("eta \(eta)s")
        }
        if let fps = job.averageFPS {
            parts.append(String(format: "%.1f fps", fps))
        }
        return parts.joined(separator: ", ")
    }
}
