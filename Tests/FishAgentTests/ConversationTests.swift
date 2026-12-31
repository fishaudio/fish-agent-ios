import AVFoundation
import Foundation
import XCTest
@testable import FishAgent

/// The device, faked: the microphone permission, audio routing, and one `FakeTransport` per call.
@MainActor
final class FakeEnvironment: ConversationEnvironment {
    let manualScheduler = ManualScheduler()
    var scheduler: Scheduler { manualScheduler }
    let tokens: SessionTokenResolver

    var microphoneGranted = true
    var permissionRequests = 0
    /// One per call, in order. Set `nextTransport` to prepare the next call's transport before it starts.
    var transports: [FakeTransport] = []
    var nextTransport = FakeTransport()
    /// Every route applied, with whether a call was live.
    var routes: [String] = []
    var callStarts = 0
    var callEnds = 0

    var transport: FakeTransport { transports[transports.count - 1] }

    init(http: FakeHTTP = FakeHTTP()) {
        tokens = resolver(http)
    }

    func requestMicrophonePermission() async -> Bool {
        permissionRequests += 1
        return microphoneGranted
    }

    func makeTransport() -> Transport {
        let created = nextTransport
        nextTransport = FakeTransport()
        transports.append(created)
        return created
    }

    func applyAudioOutput(_ route: AudioOutputRoute, callActive: Bool) {
        routes.append("\(route.rawValue)\(callActive ? " live" : "")")
    }

    func callWillStart() { callStarts += 1 }

    func callDidEnd() { callEnds += 1 }

    /// Where call audio plays, as the device would tell it. Change it, then `tell(_:)` the conversation.
    var audioRoutes = AudioRouteState(active: .speaker, available: [.speaker, .earpiece], selectable: true)
    private(set) var audioHandler: (@MainActor (CallAudioSignal) -> Void)?
    /// The handler of the last call, also after it stopped listening: a report can still be on its way.
    private(set) var lastAudioHandler: (@MainActor (CallAudioSignal) -> Void)?
    var monitoringStarts = 0

    func currentAudioRoutes() -> AudioRouteState { audioRoutes }

    func startAudioMonitoring(_ handler: @escaping @MainActor (CallAudioSignal) -> Void) {
        monitoringStarts += 1
        audioHandler = handler
        lastAudioHandler = handler
    }

    func stopAudioMonitoring() { audioHandler = nil }

    /// What the device tells, to the call that listens.
    func tell(_ signal: CallAudioSignal) { audioHandler?(signal) }

    /// What the device tells late, after the call stopped listening.
    func tellLate(_ signal: CallAudioSignal) { lastAudioHandler?(signal) }
}

@MainActor
final class ConversationTests: XCTestCase {
    private let auth = SessionAuth.sessionToken(validToken())

    override func tearDown() async throws {
        await MainActor.run { CallSlot.clearForTests() }
    }

    private func make(
        _ environment: FakeEnvironment? = nil,
        defaults: SessionOptions = SessionOptions(),
        options: ConversationOptions = ConversationOptions()
    ) -> (Conversation, FakeEnvironment) {
        let environment = environment ?? FakeEnvironment()
        return (Conversation(defaults: defaults, options: options, environment: environment), environment)
    }

    private func failure(_ body: () async throws -> Void) async -> Error? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Starting

    func testStartsACallAndMirrorsItsState() async throws {
        let (conversation, environment) = make()
        XCTAssertEqual(conversation.status, .idle)
        XCTAssertNil(conversation.sessionId)

        let id = try await conversation.startSession(auth)

        XCTAssertEqual(id, "sess-1")
        XCTAssertEqual(conversation.sessionId, "sess-1")
        XCTAssertEqual(conversation.status, .connected)
        XCTAssertEqual(conversation.mode, .listening)
        XCTAssertFalse(conversation.micMuted)
        XCTAssertEqual(environment.transports.count, 1)
        XCTAssertEqual(environment.permissionRequests, 1)
        XCTAssertEqual(environment.routes, ["auto", "auto live"])
    }

    func testASecondStartWhileOneIsOnItsWayJoinsIt() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let first = Task { try await conversation.startSession(self.auth) }
        let second = Task { try await conversation.startSession(self.auth) }
        await settle()
        XCTAssertEqual(conversation.status, .connecting)
        environment.transport.releaseConnect()
        let ids = [try await first.value, try await second.value]
        XCTAssertEqual(ids, ["sess-1", "sess-1"])
        XCTAssertEqual(environment.transports.count, 1)
    }

    func testAStartDuringALiveCallReturnsThatCall() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        let again = try await conversation.startSession(auth)
        XCTAssertEqual(again, "sess-1")
        XCTAssertEqual(environment.transports.count, 1)
    }

    func testAFailedStartGoesBackToIdleAndReleasesEverything() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.connectError = TestError("ice failed")
        let error = await failure { try await conversation.startSession(self.auth) } as? FishAgentError
        XCTAssertEqual(error?.code, .connectionFailed)
        XCTAssertEqual(conversation.status, .idle)
        XCTAssertNil(conversation.endReason)
        XCTAssertEqual(environment.callEnds, 1)

        // Nothing is left held: the next start works, here or in another conversation.
        let (other, _) = make()
        let id = try await other.startSession(auth)
        XCTAssertEqual(id, "sess-1")
    }

    func testAFailedSessionRequestCreatesNoTransport() async {
        let environment = FakeEnvironment(http: FakeHTTP(status: 402, body: #"{"message":"Out of credit"}"#))
        let (conversation, _) = make(environment)
        let error = await failure { try await conversation.startSession(.agentId("agent-1")) } as? FishAgentError
        XCTAssertEqual(error?.code, .insufficientCredit)
        XCTAssertTrue(environment.transports.isEmpty)
        XCTAssertEqual(conversation.status, .idle)
    }

    func testWithoutTheMicrophonePermissionTheStartFailsBeforeAnythingIsCreated() async {
        let http = FakeHTTP()
        let environment = FakeEnvironment(http: http)
        environment.microphoneGranted = false
        let (conversation, _) = make(environment)
        let error = await failure { try await conversation.startSession(.agentId("agent-1")) } as? FishAgentError
        XCTAssertEqual(error?.code, .micPermissionDenied)
        XCTAssertTrue(http.requests.isEmpty, "no server session may be created")
        XCTAssertTrue(environment.transports.isEmpty)
        XCTAssertEqual(conversation.status, .idle)
    }

    func testACallWithoutTheMicrophoneDoesNotAskForItUntilTheFirstUnmute() async throws {
        let environment = FakeEnvironment()
        environment.microphoneGranted = false
        let (conversation, _) = make(environment)
        try await conversation.startSession(auth) { $0.microphone = false }
        XCTAssertEqual(environment.permissionRequests, 0)
        XCTAssertTrue(conversation.micMuted)
        XCTAssertEqual(environment.transport.connectedWithMicrophone, false)

        let denied = await failure { try await conversation.setMicMuted(false) } as? FishAgentError
        XCTAssertEqual(denied?.code, .micPermissionDenied)
        XCTAssertTrue(conversation.micMuted)

        environment.microphoneGranted = true
        try await conversation.setMicMuted(false)
        XCTAssertFalse(conversation.micMuted)
        XCTAssertTrue(environment.transport.micEnabled)
    }

    func testMuteDoesNothingWithoutACall() async throws {
        let (conversation, _) = make()
        try await conversation.setMicMuted(true)
        XCTAssertFalse(conversation.micMuted)
    }

    func testTheLevelsAreTheLiveCallsAndZeroOtherwise() async throws {
        let (conversation, environment) = make()
        XCTAssertEqual(conversation.inputLevel, 0)
        XCTAssertEqual(conversation.outputLevel, 0)
        try await conversation.startSession(auth)
        environment.transport.inputLevel = 0.2
        environment.transport.outputLevel = 0.6
        XCTAssertEqual(conversation.inputLevel, 0.2)
        XCTAssertEqual(conversation.outputLevel, 0.6)
        try await conversation.endSession()
        XCTAssertEqual(conversation.inputLevel, 0)
        XCTAssertEqual(conversation.outputLevel, 0)
    }

    // MARK: - Ending

    func testHangingUpEndsTheCallAndPutsTheAudioBack() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        try await conversation.endSession()
        XCTAssertEqual(conversation.status, .ended)
        XCTAssertEqual(conversation.endReason, .userHangup)
        XCTAssertEqual(environment.callEnds, 1)
        XCTAssertEqual(environment.transport.disconnectCalls, 1)
        // Again does nothing.
        try await conversation.endSession()
        XCTAssertEqual(environment.transport.disconnectCalls, 1)
        XCTAssertEqual(environment.callEnds, 1)
    }

    func testACallEndedByTheOtherSidePutsTheAudioBackToo() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        environment.transport.state(.disconnected, reason: DisconnectReasons.roomDeleted)
        XCTAssertEqual(conversation.status, .ended)
        XCTAssertEqual(conversation.endReason, .agentHangup)
        XCTAssertEqual(environment.callEnds, 1)
        XCTAssertEqual(conversation.sessionId, "sess-1")
    }

    func testHangingUpDuringAStartStopsItWhereItIs() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let start = Task { try await conversation.startSession(self.auth) }
        await settle()
        // The join is still on its way and nobody lets it finish.
        try await conversation.endSession()
        XCTAssertEqual(conversation.status, .ended)
        let error = await failure { _ = try await start.value }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(environment.transport.disconnectCalls, 1, "the room it was joining is left")
        XCTAssertNil(conversation.sessionId)
        XCTAssertEqual(environment.callStarts, 1)
        XCTAssertEqual(environment.callEnds, 1)
    }

    func testAStartThatFinishesJustAsTheUserHangsUpIsClosed() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let start = Task { try await conversation.startSession(self.auth) }
        await settle()
        // The join completes in the same moment: the session exists, and must not be left running.
        environment.transport.releaseConnect()
        try await conversation.endSession()
        let error = await failure { _ = try await start.value }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(environment.transport.disconnectCalls, 1)
        XCTAssertEqual(conversation.status, .ended)
        XCTAssertNil(conversation.sessionId)
        XCTAssertEqual(environment.callEnds, 1)
    }

    func testHangingUpDuringTheSessionRequestEndsAsACancellationAndJoinsNoRoom() async throws {
        let http = FakeHTTP(hold: true)
        let (conversation, environment) = make(FakeEnvironment(http: http))
        let start = Task { try await conversation.startSession(.agentId("agent-1")) }
        await settle()
        XCTAssertEqual(http.requests.count, 1)
        try await conversation.endSession()
        let error = await failure { _ = try await start.value }
        // Not session_request_failed: the request was cancelled, the endpoint was not unreachable.
        XCTAssertTrue(error is CancellationError, "got \(String(describing: error))")
        XCTAssertTrue(environment.transports.isEmpty)
        XCTAssertEqual(conversation.status, .ended)
    }

    func testAStartRightAfterHangingUpOnAStartGetsAConnectionOfItsOwn() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let first = Task { try await conversation.startSession(self.auth) }
        await settle()
        let firstTransport = environment.transport
        let hangup = Task { try await conversation.endSession() }
        // Not awaited: the user taps call again at once.
        let second = Task { try await conversation.startSession(self.auth) }
        let id = try await second.value
        try await hangup.value
        XCTAssertEqual(id, "sess-1")
        let error = await failure { _ = try await first.value }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(environment.transports.count, 2)
        XCTAssertEqual(conversation.status, .connected)
        XCTAssertEqual(firstTransport.disconnectCalls, 1)
        // The audio belongs to the second call: neither the first start's release nor the hangup took it away.
        XCTAssertEqual(environment.routes.last, "auto live")
        XCTAssertEqual(environment.callStarts, 2)
        XCTAssertEqual(environment.callEnds, 1)
    }

    func testACancelledCallerStopsWaitingButTheCallStillStarts() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let caller = Task { try await conversation.startSession(self.auth) }
        await settle()
        caller.cancel()
        let error = await failure { _ = try await caller.value }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(conversation.status, .connecting)
        environment.transport.releaseConnect()
        await settle()
        XCTAssertEqual(conversation.status, .connected)
        XCTAssertEqual(conversation.sessionId, "sess-1")
    }

    // MARK: - One call per process

    func testASecondConversationCannotStartWhileTheFirstHasACall() async throws {
        let (first, _) = make()
        let (second, secondEnvironment) = make()
        try await first.startSession(auth)

        let error = await failure { try await second.startSession(self.auth) }
        XCTAssertEqual(error as? ConversationUsageError, .callAlreadyActive)
        XCTAssertTrue(secondEnvironment.transports.isEmpty)
        XCTAssertEqual(second.status, .idle)

        try await first.endSession()
        let id = try await second.startSession(auth)
        XCTAssertEqual(id, "sess-1")
    }

    func testAConversationReleasedBeforeItsStartRanGivesTheSlotBack() async throws {
        @MainActor final class Holder { var conversation: Conversation? }
        let holder = Holder()
        holder.conversation = make().0
        // The caller is cancelled, so it stops waiting at once, and lets go of
        // the conversation before the start it asked for has run.
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try? await holder.conversation?.startSession(self.auth)
            holder.conversation = nil
        }
        await caller.value
        await settle()

        let (next, _) = make()
        let id = try await next.startSession(auth)
        XCTAssertEqual(id, "sess-1", "the slot was not left claimed by a conversation that is gone")
        try await next.endSession()
    }

    func testAReleasedConversationKeepsTheSlotUntilItsCallHasEnded() async throws {
        let firstEnvironment = FakeEnvironment()
        var first: Conversation? = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: firstEnvironment)
        try await first!.startSession(auth)
        let transport = firstEnvironment.transport
        transport.holdDisconnect = true
        first = nil
        await settle()
        XCTAssertEqual(transport.disconnectCalls, 1, "releasing the conversation hangs up")

        // Several, so that one of them is likely to be given the released conversation's address.
        let others = (0..<8).map { _ in make().0 }
        for other in others {
            let error = await failure { try await other.startSession(self.auth) }
            XCTAssertEqual(error as? ConversationUsageError, .callAlreadyActive, "the first call is still ending")
        }

        transport.releaseDisconnect()
        await settle()
        let id = try await others[0].startSession(auth)
        XCTAssertEqual(id, "sess-1")
        let error = await failure { try await others[1].startSession(self.auth) }
        XCTAssertEqual(error as? ConversationUsageError, .callAlreadyActive, "the old call's end did not free the new call's slot")
        try await others[0].endSession()
    }

    func testTheSlotIsFreeAgainAfterTheOtherSideEndsTheCall() async throws {
        let (first, firstEnvironment) = make()
        let (second, _) = make()
        try await first.startSession(auth)
        firstEnvironment.transport.state(.disconnected)
        let id = try await second.startSession(auth)
        XCTAssertEqual(id, "sess-1")
    }

    // MARK: - Sending

    func testSendersDoNothingWithoutACall() async throws {
        let (conversation, environment) = make()
        conversation.sendUserMessage("hello")
        conversation.sendUserActivity()
        conversation.interrupt()
        await settle()
        XCTAssertTrue(environment.transports.isEmpty)
        XCTAssertTrue(conversation.messages.isEmpty)

        try await conversation.startSession(auth)
        try await conversation.endSession()
        conversation.sendUserMessage("after the call")
        await settle()
        XCTAssertEqual(environment.transport.sent.map { $0["type"]?.stringValue }, ["user.hangup"])
    }

    func testATypedMessageIsSentAndShown() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        environment.transport.agentState("initializing")
        environment.transport.ready()
        conversation.sendUserMessage("where is my order?")
        await settle()
        XCTAssertEqual(environment.transport.sent.first?["text"]?.stringValue, "where is my order?")
        XCTAssertEqual(conversation.messages, [ChatMessage(id: "user-typed_1", role: .user, text: "where is my order?", isFinal: true)])
    }

    // MARK: - Messages and events

    func testMessagesStreamInPlaceStayAfterTheCallAndAreEmptiedByTheNextOne() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        let transport = environment.transport
        transport.transcription("SG_1", .agent, "Hi", isFinal: false)
        XCTAssertEqual(conversation.messages, [ChatMessage(id: "agent-SG_1", role: .agent, text: "Hi", isFinal: false)])
        transport.transcription("SG_2", .user, "where", isFinal: false)
        transport.transcription("SG_1", .agent, "Hi there", isFinal: true)
        transport.transcription("SG_2", .user, "where is it", isFinal: true)
        let expected = [
            ChatMessage(id: "agent-SG_1", role: .agent, text: "Hi there", isFinal: true),
            ChatMessage(id: "user-SG_2", role: .user, text: "where is it", isFinal: true),
        ]
        XCTAssertEqual(conversation.messages, expected)

        try await conversation.endSession()
        XCTAssertEqual(conversation.messages, expected)
        XCTAssertEqual(conversation.transcript.count, 2)

        try await conversation.startSession(auth)
        XCTAssertTrue(conversation.messages.isEmpty)
        XCTAssertNil(conversation.endReason)
        XCTAssertEqual(conversation.status, .connected)
    }

    func testEveryEventStreamGetsEveryEventAndNothingIsReplayed() async throws {
        let (conversation, environment) = make()
        let firstStream = conversation.events()
        let secondStream = conversation.events()
        let first = Task { @MainActor in
            var seen: [String] = []
            for await event in firstStream { seen.append(fixtureForm(event).name); if seen.count == 4 { break } }
            return seen
        }
        let second = Task { @MainActor in
            var seen: [String] = []
            for await event in secondStream { seen.append(fixtureForm(event).name); if seen.count == 4 { break } }
            return seen
        }
        try await conversation.startSession(auth)
        // A stream made now sees nothing from before.
        let lateStream = conversation.events()
        let late = Task { @MainActor in
            var seen: [String] = []
            for await event in lateStream { seen.append(fixtureForm(event).name); if seen.count == 1 { break } }
            return seen
        }
        await settle()
        environment.transport.agentState("thinking")
        let all = [await first.value, await second.value]
        let expected = ["statusChange", "connect", "audioOutputChange", "modeChange"]
        XCTAssertEqual(all, [expected, expected])
        let lateSeen = await late.value
        XCTAssertEqual(lateSeen, ["modeChange"])
        XCTAssertEqual(conversation.mode, .thinking)
    }

    func testAFailedStartReportsItsEventsButLeavesNoEndReason() async {
        let (conversation, environment) = make()
        let stream = conversation.events()
        let seen = Task { @MainActor in
            var names: [String] = []
            for await event in stream { names.append(fixtureForm(event).name); if names.count == 2 { break } }
            return names
        }
        environment.nextTransport.connectError = TestError("ice failed")
        _ = await failure { try await conversation.startSession(self.auth) }
        let names = await seen.value
        XCTAssertEqual(names, ["statusChange", "disconnect"])
        XCTAssertEqual(conversation.status, .idle)
        XCTAssertNil(conversation.endReason)
    }

    // MARK: - Audio route and tools

    func testTheAudioRouteAppliesToTheCallAndIsKeptForTheNextOne() async throws {
        let (conversation, environment) = make(options: ConversationOptions(audioOutput: .speaker))
        XCTAssertEqual(conversation.audioOutput, .speaker)
        conversation.setAudioOutput(.earpiece)
        XCTAssertEqual(conversation.audioOutput, .earpiece)
        XCTAssertTrue(environment.routes.isEmpty, "nothing to route before a call")

        try await conversation.startSession(auth)
        XCTAssertEqual(environment.routes, ["earpiece", "earpiece live"])
        conversation.setAudioOutput(.auto)
        XCTAssertEqual(environment.routes.last, "auto live")

        try await conversation.endSession()
        let count = environment.routes.count
        conversation.setAudioOutput(.speaker)
        XCTAssertEqual(environment.routes.count, count, "the ended call's audio is not touched")
        try await conversation.startSession(auth)
        XCTAssertEqual(environment.routes.last, "speaker live")
    }

    func testAudioFrameListenersServeEveryCallAndCanBeSetBeforeTheFirst() async throws {
        final class Count: @unchecked Sendable { var agent = 0; var microphone = 0 }
        let count = Count()
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buffer.frameLength = 4

        let (conversation, environment) = make()
        conversation.setAgentAudioFrameListener { _ in count.agent += 1 }
        try await conversation.startSession(auth)
        environment.transport.agentTap?.deliver(buffer)
        environment.transport.microphoneTap?.deliver(buffer)
        XCTAssertEqual([count.agent, count.microphone], [1, 0], "each side has its own listener")

        conversation.setMicrophoneAudioFrameListener { _ in count.microphone += 1 }
        environment.transport.microphoneTap?.deliver(buffer)
        XCTAssertEqual([count.agent, count.microphone], [1, 1], "set during a call, it gets that call's audio")

        try await conversation.endSession()
        try await conversation.startSession(auth)
        environment.transport.agentTap?.deliver(buffer)
        XCTAssertEqual(count.agent, 2, "the next call's audio goes to the same listener")

        conversation.setAgentAudioFrameListener(nil)
        environment.transport.agentTap?.deliver(buffer)
        XCTAssertEqual(count.agent, 2)
        try await conversation.endSession()
    }

    func testTheOutputVolumeAppliesToTheCallAndIsKeptForTheNextOne() async throws {
        let (conversation, environment) = make()
        XCTAssertEqual(conversation.outputVolume, 1)
        try await conversation.startSession(auth)
        XCTAssertEqual(environment.transport.outputVolumes, [1], "a new call plays at the conversation's volume")

        conversation.setOutputVolume(0.25)
        XCTAssertEqual(conversation.outputVolume, 0.25)
        XCTAssertEqual(environment.transport.outputVolumes.last, 0.25)

        conversation.setOutputVolume(7)
        XCTAssertEqual(conversation.outputVolume, 1, "brought into the range")
        conversation.setOutputVolume(-1)
        XCTAssertEqual(conversation.outputVolume, 0)
        conversation.setOutputVolume(.nan)
        XCTAssertEqual(conversation.outputVolume, 0, "not a number: ignored")
        XCTAssertEqual(environment.transport.outputVolumes, [1, 0.25, 1, 0])

        try await conversation.endSession()
        let first = environment.transport
        conversation.setOutputVolume(0.5)
        XCTAssertEqual(first.outputVolumes.count, 4, "the ended call is not touched")

        try await conversation.startSession(auth)
        XCTAssertEqual(environment.transport.outputVolumes, [0.5, 0.5], "set before the room is joined, and again once the call is up")
        try await conversation.endSession()
    }

    func testWithoutMutedSpeechDetectionTheCallDoesNotListenForIt() async throws {
        let (conversation, environment) = make()
        try await conversation.startSession(auth)
        XCTAssertNil(environment.transport.mutedSpeechHandler)
        try await conversation.endSession()
    }

    func testSpeechIntoAMutedMicrophoneIsAnEventOnlyWhileTheCallIsLiveAndMuted() async throws {
        var options = ConversationOptions()
        options.mutedSpeechDetection = true
        let (conversation, environment) = make(options: options)
        let stream = conversation.events()
        let seen = Task { @MainActor in
            var levels: [Float] = []
            for await event in stream {
                if let event = event as? ConversationEvent.MutedSpeech { levels.append(event.level) }
                if let event = event as? ConversationEvent.StatusChange, event.status == .ended { break }
            }
            return levels
        }
        try await conversation.startSession(auth)
        let heard = try XCTUnwrap(environment.transport.mutedSpeechHandler)

        heard(0.1)  // not muted: a report that was on its way when the user unmuted
        try await conversation.setMicMuted(true)
        heard(0.25)
        try await conversation.setMicMuted(false)
        heard(0.3)
        try await conversation.setMicMuted(true)
        heard(0.5)
        try await conversation.endSession()
        heard(0.7)  // the call is over

        let levels = await seen.value
        XCTAssertEqual(levels, [0.25, 0.5])
    }

    func testSpeechReportedByAnEarlierCallIsNotTheNextCallsEvent() async throws {
        var options = ConversationOptions()
        options.mutedSpeechDetection = true
        let (conversation, environment) = make(options: options)
        try await conversation.startSession(auth)
        let earlier = try XCTUnwrap(environment.transport.mutedSpeechHandler)
        try await conversation.endSession()

        let stream = conversation.events()
        let seen = Task { @MainActor in
            var levels: [Float] = []
            for await event in stream {
                if let event = event as? ConversationEvent.MutedSpeech { levels.append(event.level) }
                if let event = event as? ConversationEvent.StatusChange, event.status == .ended { break }
            }
            return levels
        }
        try await conversation.startSession(auth)
        try await conversation.setMicMuted(true)
        earlier(0.9)
        try XCTUnwrap(environment.transport.mutedSpeechHandler)(0.4)
        try await conversation.endSession()
        let levels = await seen.value
        XCTAssertEqual(levels, [0.4])
    }

    func testAVolumeSetWhileTheCallIsStartingReachesThatCall() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let start = Task { try await conversation.startSession(self.auth) }
        await settle()
        conversation.setOutputVolume(0.3)
        environment.transport.releaseConnect()
        _ = try await start.value
        XCTAssertEqual(environment.transport.outputVolumes.last, 0.3)
        try await conversation.endSession()
    }

    func testAToolRegisteredOnTheConversationServesThisCallAndLaterOnes() async throws {
        var defaults = SessionOptions()
        defaults.clientTools = ["from_defaults": { _, _ in "defaults" }]
        let (conversation, environment) = make(defaults: defaults)
        func call(_ tool: String) -> JSONValue {
            ["type": "client_tool.call", "callId": .string("call-\(tool)"), "toolName": .string(tool), "params": [:], "expectsResponse": true]
        }
        func results(_ transport: FakeTransport) -> Set<String> {
            Set(transport.toolResults.compactMap { $0["result"]?.stringValue })
        }

        try await conversation.startSession(auth)
        conversation.registerClientTool("registered") { _, _ in "registered" }
        environment.transport.agent(call("registered"))
        environment.transport.agent(call("from_defaults"))
        await settle()
        XCTAssertEqual(results(environment.transport), ["registered", "defaults"])

        try await conversation.endSession()
        try await conversation.startSession(auth) { $0.clientTools = ["registered": { _, _ in "per call" }] }
        environment.transport.agent(call("registered"))
        environment.transport.agent(call("from_defaults"))
        await settle()
        XCTAssertEqual(results(environment.transport), ["per call", "defaults"], "per-call tools win")
    }

    private func toolCall(_ tool: String, callId: String? = nil) -> JSONValue {
        ["type": "client_tool.call", "callId": .string(callId ?? "call-\(tool)"), "toolName": .string(tool), "params": [:], "expectsResponse": true]
    }

    private func toolResults(_ transport: FakeTransport) -> [String] {
        transport.toolResults.compactMap { $0["result"]?.stringValue }
    }

    func testAToolRegisteredWhileTheCallIsStartingIsUsedInThatCall() async throws {
        let (conversation, environment) = make()
        environment.nextTransport.holdConnect = true
        let start = Task { try await conversation.startSession(self.auth) }
        await settle()
        XCTAssertEqual(conversation.status, .connecting)
        conversation.registerClientTool("early") { _, _ in "early" }
        conversation.registerFallbackClientTool { _, context in .string("fallback:\(context.toolName)") }
        environment.transport.releaseConnect()
        _ = try await start.value

        environment.transport.agent(toolCall("early"))
        environment.transport.agent(toolCall("unknown"))
        await settle()
        XCTAssertEqual(Set(toolResults(environment.transport)), ["early", "fallback:unknown"])
        try await conversation.endSession()
    }

    func testAToolRegisteredOverADefaultStaysInLaterCalls() async throws {
        var defaults = SessionOptions()
        defaults.clientTools = ["tool": { _, _ in "defaults" }]
        let (conversation, environment) = make(defaults: defaults)

        try await conversation.startSession(auth)
        conversation.registerClientTool("tool") { _, _ in "registered" }
        environment.transport.agent(toolCall("tool"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["registered"])

        try await conversation.endSession()
        try await conversation.startSession(auth)
        environment.transport.agent(toolCall("tool"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["registered"], "the default does not come back")
        try await conversation.endSession()
    }

    func testAnUnregisteredToolIsGoneFromThisCallAndLaterOnes() async throws {
        var defaults = SessionOptions()
        defaults.clientTools = ["tool": { _, _ in "defaults" }]
        let (conversation, environment) = make(defaults: defaults)

        try await conversation.startSession(auth)
        conversation.unregisterClientTool("tool")
        conversation.unregisterClientTool("never registered")
        environment.transport.agent(toolCall("tool"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["Tool is not registered"])
        XCTAssertEqual(environment.transport.toolResults.first?["isError"]?.boolValue, true)

        try await conversation.endSession()
        try await conversation.startSession(auth)
        environment.transport.agent(toolCall("tool"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["Tool is not registered"])
        try await conversation.endSession()
    }

    func testTheFallbackToolServesEveryCallUntilItIsRemovedAndOneCallCanGoWithout() async throws {
        var defaults = SessionOptions()
        defaults.fallbackClientTool = { _, context in .string("defaults:\(context.toolName)") }
        let (conversation, environment) = make(defaults: defaults)

        try await conversation.startSession(auth)
        environment.transport.agent(toolCall("a"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["defaults:a"])
        conversation.registerFallbackClientTool { _, context in .string("registered:\(context.toolName)") }
        environment.transport.agent(toolCall("b"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["defaults:a", "registered:b"])

        try await conversation.endSession()
        try await conversation.startSession(auth) { $0.fallbackClientTool = nil }
        environment.transport.agent(toolCall("c"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["Tool is not registered"], "this call has none")

        try await conversation.endSession()
        try await conversation.startSession(auth)
        environment.transport.agent(toolCall("d"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["registered:d"], "the next call has the conversation's again")

        conversation.registerFallbackClientTool(nil)
        environment.transport.agent(toolCall("e"))
        await settle()
        XCTAssertEqual(toolResults(environment.transport), ["registered:d", "Tool is not registered"])
        try await conversation.endSession()
    }

    func testReleasingTheConversationEndsItsEventStreams() async throws {
        var conversation: Conversation? = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: FakeEnvironment())
        let stream = conversation!.events()
        let reader = Task { @MainActor in
            for await _ in stream {}
            return true
        }
        await settle()
        conversation = nil
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await reader.value }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next()!
            group.cancelAll()
            return first
        }
        XCTAssertTrue(finished, "a reader of the stream must not wait for good")
        reader.cancel()
    }

    func testReleasingTheConversationEndsItsCall() async throws {
        let environment = FakeEnvironment()
        var conversation: Conversation? = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: environment)
        try await conversation?.startSession(auth)
        conversation = nil
        await settle()
        XCTAssertEqual(environment.transport.disconnectCalls, 1)
        XCTAssertEqual(environment.callEnds, 1)
        // The slot is free for another conversation.
        let (other, _) = make()
        let id = try await other.startSession(auth)
        XCTAssertEqual(id, "sess-1")
    }
}
