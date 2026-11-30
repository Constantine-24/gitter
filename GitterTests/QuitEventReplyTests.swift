import AppKit
import Foundation
import GitCore
import GitCoreTestSupport
import Testing

@testable import Gitter

/// E3 Task 1: the quit Apple Event's reply (the Dock's Quit, a logout, a shutdown) is held until
/// the quit's outcome and then answered once — `userCanceledErr` (−128) when the quit is called
/// off, 0 when it goes ahead (measurements A1, A2). The suspend, reply and resume go through
/// `QuitFlow.replies`, which these tests swap for a recording fake; every ending path is driven and
/// each held id must be answered exactly once, with the right number.
///
/// Nested in `QuitFlowTests`, whose `.serialized` covers it: the held list, `QuitFlow.replies` and
/// "under way" are the app's one static state, so none of these may overlap a `QuitFlow` test.
/// Every test puts the live replies back after answering whatever is still held into the fake, so
/// no made-up id ever reaches the real `NSAppleEventManager`.
extension QuitFlowTests {

    /// Hands out ids 1, 2, 3, … from `suspendCurrent` (or nil, as with no event being handled:
    /// ⌘Q, the menu — A4), and records every answer, in order. The ids are made up and never
    /// dereferenced.
    @MainActor final class RecordingReplies: QuitEventReplies {
        struct Answer: Equatable, CustomStringConvertible {
            let id: Int
            let errorNumber: Int32
            init(_ id: Int, _ errorNumber: Int32) {
                self.id = id
                self.errorNumber = errorNumber
            }
            var description: String { "(\(id), \(errorNumber))" }
        }

        var handsOutIDs = true
        private var next = 0
        private(set) var answers: [Answer] = []
        /// The answers and AppKit's replies in the order they happened (`reply(…)` lines are
        /// appended by the tests' reply seam).
        var events: [String] = []

        /// The fake in place of AppKit, and how to put AppKit back.
        static func install() -> (RecordingReplies, restore: @MainActor () -> Void) {
            let fake = RecordingReplies()
            QuitFlow.replies = fake
            return (
                fake,
                {
                    QuitFlow.answerHeldQuitEvents(quitting: false)
                    QuitFlow.replies = AppleEventReplies()
                }
            )
        }

        func suspendCurrent() -> NSAppleEventManager.SuspensionID? {
            guard handsOutIDs else { return nil }
            next += 1
            return OpaquePointer(bitPattern: next)
        }

        func answer(_ id: NSAppleEventManager.SuspensionID, errorNumber: Int32) {
            let answer = Answer(Int(bitPattern: id), errorNumber)
            answers.append(answer)
            events.append("answer\(answer)")
        }
    }

    @MainActor @Suite(.leavesTheRealDefaultsAlone) struct QuitEventReplyTests {
        static let calledOff = Int32(userCanceledErr)

        @Test func aCalledOffQuitAnswersEveryHeldEventOnceWithUserCanceled() {
            #expect(Self.calledOff == -128)
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }

            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitFlow.heldQuitEvents.count == 2)
            QuitFlow.answerHeldQuitEvents(quitting: false)

            #expect(fake.answers == [.init(1, -128), .init(2, -128)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
            // Idempotent: nothing is answered twice.
            QuitFlow.answerHeldQuitEvents(quitting: false)
            QuitFlow.answerHeldQuitEvents(quitting: true)
            #expect(fake.answers == [.init(1, -128), .init(2, -128)])
        }

        @Test func aQuitThatGoesAheadAnswersTheHeldEventWithZero() {
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }

            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.answerHeldQuitEvents(quitting: true)

            #expect(fake.answers == [.init(1, 0)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        /// ⌘Q, the menu's Quit, the harness `quit`: no event is being handled (A4).
        @Test func withNoEventNothingIsHeldAndNothingAnswered() {
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            fake.handsOutIDs = false

            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitFlow.heldQuitEvents.isEmpty)
            QuitFlow.answerHeldQuitEvents(quitting: false)
            QuitFlow.answerHeldQuitEvents(quitting: true)
            #expect(fake.answers.isEmpty)
        }

        /// RF1: an event held after a call-off belongs to the next outcome, and only to it.
        @Test func eachOutcomeAnswersOnlyTheEventsHeldBeforeIt() {
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }

            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.answerHeldQuitEvents(quitting: false)
            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.answerHeldQuitEvents(quitting: true)

            #expect(fake.answers == [.init(1, -128), .init(2, -128), .init(3, 0)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        // MARK: - The outcomes are wired

        /// `QuitFlow.run` through the hang guard, on `recorder`'s injected AppKit.
        private func run(
            _ recorder: Recorder, bound: Duration, sourceLocation: SourceLocation = #_sourceLocation
        ) async -> QuitFlow.Outcome? {
            let call = CallUnderTest { @MainActor in
                await QuitFlow.run(
                    .appleEvent, environment: recorder.environment(poll: .milliseconds(5), bound: bound))
            }
            return await call.value("the quit flow", sourceLocation: sourceLocation)
        }

        @Test(.timeLimit(.minutes(10))) func sheetsThatNeverDetachAnswerTheHeldEventCalledOff() async {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            let recorder = Recorder()
            recorder.attached = true

            QuitFlow.holdCurrentQuitEvent()
            #expect(await run(recorder, bound: .milliseconds(100)) == .sheetsStillAttached)

            #expect(fake.answers == [.init(1, -128)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        @Test(arguments: ["summary", "draft", "reply"]) func unsavedHostedFeedbackRefusesQuitBeforeClosingAnySheets(
            editor: String
        ) async throws {
            defer { QuitFlow.quitEnded() }
            defer { AppModel.windows.endAppTermination() }
            let summaryUnsettled = editor == "summary"
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            let (store, _, cleanup) = makeTestStore()
            defer { cleanup() }
            let (other, _, cleanupOther) = makeTestStore()
            defer { cleanupOther() }
            other.activeSheet = .rename("main")
            let drafts = HostedDraftStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
            let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase,
                                           identity: QuitThreadReviewClient.reviewer)
            let services = HostedReviewServices(connections: { [account] },
                makeClient: { _ in
                    guard editor == "reply" else { throw HostedReviewError.credentials }
                    return QuitThreadReviewClient()
                }, drafts: drafts)
            let remotes = [Remote(name: "origin", fetchURL: "https://github.com/org/repo.git", pushURL: nil)]
            let session = HostedReviewSession(remotes: remotes, services: services)
            store.hostedReview = session
            if summaryUnsettled {
                let project = try #require(session.projects.first)
                session.selectProject(project)
                session.selectRequest(1)
                await session.readTask?.value
                session.setSummaryUnsettled(true, for: HostedDraftScope(project: project, accountID: account.identity.id, number: 1))
                try #require(session.hasUnsettledSummary)
            } else if editor == "reply" {
                session.selectProject(try #require(session.projects.first))
                await session.readTask?.value
                session.selectRequest(1)
                await session.readTask?.value
                session.beginThreadReply(to: try #require(session.snapshot?.threadActions["1"]))
                try #require(session.threadReply != nil)
            } else {
                session.isDraftEditorOpen = true
            }

            let previous = QuitGuard.environment
            var messages: [String] = []
            QuitGuard.environment = .init(present: { alert, _, _ in messages.append(alert.informativeText) }, reply: { _ in })
            defer { QuitGuard.environment = previous }
            let recorder = Recorder()
            recorder.stores = [store, other]
            recorder.attached = true
            for reason in [QuitFlow.Reason.menu, .appleEvent] {
                if reason == .appleEvent { QuitFlow.holdCurrentQuitEvent() }
                let outcome = await QuitFlow.run(reason, environment: recorder.environment(poll: .milliseconds(5), bound: .zero))
                #expect(outcome == (summaryUnsettled ? .editingHostedSummary : .editingHostedDraft))
                #expect(other.activeSheet == .rename("main"))
                #expect(summaryUnsettled ? session.hasUnsettledSummary
                    : editor == "reply" ? session.threadReply != nil : session.isDraftEditorOpen)
                #expect(!QuitFlow.isUnderWay)
            }
            #expect(QuitGuard.shouldTerminate([store]) == .terminateCancel)
            #expect(recorder.polls == 0)
            #expect(recorder.terminates == 0)
            let message = summaryUnsettled ? "Finish or discard the unsaved Review Summary before quitting Gitter."
                : editor == "reply" ? "Post or cancel the discussion reply before quitting Gitter."
                : "Save or cancel the hosted review draft before quitting Gitter."
            #expect(messages == Array(repeating: message, count: 3))
            #expect(fake.answers == [.init(1, -128)])
        }

        @Test(.timeLimit(.minutes(10))) func aTerminateAppKitNeverAsksAboutAnswersTheHeldEventCalledOff() async {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            let recorder = Recorder()
            recorder.asksOnTerminate = false

            QuitFlow.holdCurrentQuitEvent()
            #expect(await run(recorder, bound: .milliseconds(100)) == .terminateCalled)

            #expect(recorder.terminates == 1)
            #expect(fake.answers == [.init(1, -128)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        /// The flow's own success hands the quit to `QuitGuard`, whose outcome answers it.
        @Test(.timeLimit(.minutes(10))) func aQuitAppKitAsksAboutLeavesTheHeldEventForQuitGuard() async {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            let recorder = Recorder()

            QuitFlow.holdCurrentQuitEvent()
            #expect(await run(recorder, bound: .seconds(60)) == .terminateCalled)

            #expect(fake.answers.isEmpty)
            #expect(QuitFlow.heldQuitEvents.count == 1)
        }

        /// A2d: a second quit event while a quit is under way is held too, and answered with the
        /// first one's outcome.
        @Test(.timeLimit(.minutes(10))) func anEventDuringAQuitUnderWayIsHeldForItsOutcome() async {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            defer { AppModel.windows.endAppTermination() }

            QuitFlow.delegateWasAsked()
            QuitFlow.holdCurrentQuitEvent()
            #expect(await run(Recorder(), bound: .seconds(60)) == .ignoredAlreadyUnderWay)
            #expect(fake.answers.isEmpty)
            #expect(QuitFlow.heldQuitEvents.count == 1)

            QuitGuard.calledOff(reply: { _ in })
            #expect(fake.answers == [.init(1, -128)])
        }

        @Test func quitGuardCallingOffAnswersTheHeldEventsWithUserCanceled() {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            defer { AppModel.windows.endAppTermination() }

            QuitFlow.delegateWasAsked()
            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.holdCurrentQuitEvent()
            QuitGuard.calledOff(reply: { fake.events.append("reply(\($0))") })

            #expect(fake.answers == [.init(1, -128), .init(2, -128)])
            #expect(fake.events == ["answer(1, -128)", "answer(2, -128)", "reply(false)"])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
            #expect(!QuitFlow.isUnderWay)
        }

        /// Answered before the reply to AppKit, which may end the process.
        @Test func quitGuardGoingAheadAnswersTheHeldEventWithZeroBeforeTheReply() {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            defer { AppModel.windows.endAppTermination() }

            QuitFlow.holdCurrentQuitEvent()
            QuitGuard.wentAhead(reply: { fake.events.append("reply(\($0))") })

            #expect(fake.events == ["answer(1, 0)", "reply(true)"])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
            #expect(AppModel.windows.isTerminating)
        }

        /// `.terminateNow`: with every lane free the quit goes ahead at once.
        @Test func aQuitWithEveryLaneFreeAnswersTheHeldEventWithZero() {
            defer { QuitFlow.quitEnded() }
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            defer { AppModel.windows.endAppTermination() }

            QuitFlow.holdCurrentQuitEvent()
            #expect(QuitGuard.shouldTerminate([]) == .terminateNow)

            #expect(fake.answers == [.init(1, 0)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        /// The net (final review M5): a quit event still held when the app goes is answered 0 by
        /// `AppDelegate.applicationWillTerminate`, and nothing stays held. Its control, first: with
        /// nothing held it answers nothing. The delegate is made bare — never
        /// `applicationWillFinishLaunching`, which would install the real Apple Event handler.
        @Test func applicationWillTerminateAnswersAHeldEventWithZero() {
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }
            let delegate = AppDelegate()
            let goes = Notification(name: NSApplication.willTerminateNotification)

            delegate.applicationWillTerminate(goes)
            #expect(fake.answers.isEmpty, "nothing held, nothing answered")

            QuitFlow.holdCurrentQuitEvent()
            delegate.applicationWillTerminate(goes)
            #expect(fake.answers == [.init(1, 0)])
            #expect(QuitFlow.heldQuitEvents.isEmpty)
        }

        /// The fake's control: the comparison these tests rest on can fail.
        @Test func control_wrongExpectedAnswersAreCaught() {
            let (fake, restore) = RecordingReplies.install()
            defer { restore() }

            QuitFlow.holdCurrentQuitEvent()
            QuitFlow.answerHeldQuitEvents(quitting: false)
            withKnownIssue("a called-off quit answers −128, not 0") {
                #expect(fake.answers == [.init(1, 0)])
            }
        }
    }
}

private struct QuitThreadReviewClient: HostedReviewClient {
    static let reviewer = HostedIdentity(id: "42", username: "reviewer")

    func identity() async throws -> HostedIdentity { Self.reviewer }

    func openRequests(in project: HostedProject) async throws -> [HostedRequest] { [] }

    func snapshot(in project: HostedProject, number: Int) async throws -> HostedReviewSnapshot {
        let request = HostedRequest(number: number, title: "Review", author: "author", sourceBranch: "feature",
                                    targetBranch: "main", isDraft: false, isOpen: true, webURL: project.baseURL)
        let actions = HostedThreadActions(
            target: .init(project: project, number: number, id: .gitHub(rootCommentID: 1)), resolution: nil)
        return HostedReviewSnapshot(request: request, revision: .init(base: "base", head: "head", start: nil),
            files: [], discussions: [], verdicts: [], filesIncomplete: false, threadActions: ["1": actions])
    }

    func submit(in project: HostedProject, number: Int, revision: HostedRevision, drafts: [HostedDraft],
                summary: String, verdict: HostedVerdict) async throws -> HostedSubmission {
        throw HostedReviewError.unsupported
    }
}
