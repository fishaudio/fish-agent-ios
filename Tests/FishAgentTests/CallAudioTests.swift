import Foundation
import XCTest
@testable import FishAgent

/// Every event a conversation emits from now on, in order.
@MainActor
final class EventLog {
    private(set) var events: [ConversationEvent] = []
    private var task: Task<Void, Never>?

    init(_ conversation: Conversation) {
        let stream = conversation.events()
        task = Task { @MainActor [weak self] in
            for await event in stream { self?.events.append(event) }
        }
    }

    deinit { task?.cancel() }

    /// The events seen so far, in the fixture form, after letting what is on its way arrive.
    func seen() async -> [String] {
        await settle()
        return events.map { event in
            let form = fixtureForm(event)
            return "\(form.name) \(form.payload)"
        }
    }

    func names() async -> [String] {
        await settle()
        return events.map { fixtureForm($0).name }
    }

    func errors() async -> [FishAgentError] {
        await settle()
        return events.compactMap { ($0 as? ConversationEvent.Error)?.error }
    }

    func clear() async {
        await settle()
        events = []
    }
}

/// Where a call plays, where it can, and holds.
@MainActor
final class CallAudioTests: XCTestCase {
    private let auth = SessionAuth.sessionToken(validToken())
    private let loudspeaker = AudioRouteState(active: .speaker, available: [.speaker, .earpiece], selectable: true)
    private let onBluetooth = AudioRouteState(active: .bluetooth, available: [.bluetooth, .speaker, .earpiece], selectable: true)

    override func tearDown() async throws {
        await MainActor.run { CallSlot.clearForTests() }
    }

    private func call(_ options: ConversationOptions = ConversationOptions()) async throws -> (Conversation, FakeEnvironment, EventLog) {
        let environment = FakeEnvironment()
        environment.audioRoutes = loudspeaker
        let conversation = Conversation(defaults: SessionOptions(), options: options, environment: environment)
        try await conversation.startSession(auth)
        let log = EventLog(conversation)
        await settle()
        return (conversation, environment, log)
    }

    private func change(_ active: AudioOutputRoute?, _ available: [AudioOutputRoute]) -> String {
        fixtureName(ConversationEvent.AudioOutputChange(activeAudioOutput: active, availableAudioOutputs: available))
    }

    private func fixtureName(_ event: ConversationEvent) -> String {
        let form = fixtureForm(event)
        return "\(form.name) \(form.payload)"
    }

    private func interrupts(_ transport: FakeTransport) -> Int {
        transport.sent.filter { $0["type"]?.stringValue == "user.interrupt" }.count
    }

    // MARK: - Routes

    func testWithoutACallThereIsNoActiveRouteAndNoneToChoose() {
        let conversation = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: FakeEnvironment())
        XCTAssertNil(conversation.activeAudioOutput)
        XCTAssertEqual(conversation.availableAudioOutputs, [])
    }

    func testACallShowsWhereItPlaysAndWhatCanBeChosen() async throws {
        let environment = FakeEnvironment()
        environment.audioRoutes = loudspeaker
        let conversation = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: environment)
        let log = EventLog(conversation)

        try await conversation.startSession(auth)

        XCTAssertEqual(conversation.activeAudioOutput, .speaker)
        XCTAssertEqual(conversation.availableAudioOutputs, [.speaker, .earpiece])
        XCTAssertEqual(conversation.audioOutput, .auto, "the route asked for is still auto")
        XCTAssertEqual(environment.monitoringStarts, 1)
        let changes = await log.seen().filter { $0.hasPrefix("audioOutputChange") }
        XCTAssertEqual(changes, [change(.speaker, [.speaker, .earpiece])])
    }

    func testAHeadsetConnectedOrRemovedDuringACallMovesTheCallAndIsOneEvent() async throws {
        let (conversation, environment, log) = try await call()

        environment.audioRoutes = onBluetooth
        environment.tell(.routeChanged(devicesChanged: true))
        XCTAssertEqual(conversation.activeAudioOutput, .bluetooth)
        XCTAssertEqual(conversation.availableAudioOutputs, [.bluetooth, .speaker, .earpiece])
        XCTAssertEqual(environment.routes.last, "auto live", "the route asked for is chosen again among what is there")
        let seen = await log.seen()
        XCTAssertEqual(seen, [change(.bluetooth, [.bluetooth, .speaker, .earpiece])])
        await log.clear()

        environment.audioRoutes = loudspeaker
        environment.tell(.routeChanged(devicesChanged: true))
        let after = await log.seen()
        XCTAssertEqual(after, [change(.speaker, [.speaker, .earpiece])])
    }

    func testRoutesToldAgainWithoutAChangeAreNoEvent() async throws {
        let (conversation, environment, log) = try await call()
        let applied = environment.routes.count

        environment.tell(.routeChanged(devicesChanged: false))
        environment.tell(.routeChanged(devicesChanged: false))

        let seen = await log.seen()
        XCTAssertEqual(seen, [])
        XCTAssertEqual(environment.routes.count, applied, "a change without a new device does not choose the route again")
        XCTAssertEqual(conversation.activeAudioOutput, .speaker)
    }

    func testARouteThatCannotBeChosenDuringACallIsRefusedAndNothingChanges() async throws {
        let (conversation, environment, log) = try await call()
        let applied = environment.routes

        conversation.setAudioOutput(.bluetooth)

        XCTAssertEqual(conversation.audioOutput, .auto)
        XCTAssertEqual(conversation.activeAudioOutput, .speaker)
        XCTAssertEqual(environment.routes, applied)
        let errors = await log.errors()
        XCTAssertEqual(errors.map(\.code), [.deviceChangeFailed])
        XCTAssertTrue(errors.first?.message.contains("speaker, earpiece") == true, errors.first?.message ?? "")
    }

    func testARouteThatCanBeChosenIsTakenAndAutoAlwaysIs() async throws {
        let (conversation, environment, log) = try await call()

        conversation.setAudioOutput(.earpiece)
        environment.audioRoutes = AudioRouteState(active: .earpiece, available: [.speaker, .earpiece], selectable: true)
        environment.tell(.routeChanged(devicesChanged: false))
        XCTAssertEqual(conversation.audioOutput, .earpiece)
        XCTAssertEqual(conversation.activeAudioOutput, .earpiece)

        conversation.setAudioOutput(.auto)
        XCTAssertEqual(conversation.audioOutput, .auto)
        XCTAssertEqual(Array(environment.routes.suffix(2)), ["earpiece live", "auto live"])
        let errors = await log.errors()
        XCTAssertEqual(errors.count, 0)
    }

    func testBeforeACallAnyRouteIsTakenAndTheCallStartsWithIt() async throws {
        let environment = FakeEnvironment()
        environment.audioRoutes = loudspeaker
        let conversation = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: environment)
        let log = EventLog(conversation)

        conversation.setAudioOutput(.bluetooth)
        try await conversation.startSession(auth)

        XCTAssertEqual(conversation.audioOutput, .bluetooth, "the request is kept")
        XCTAssertEqual(conversation.activeAudioOutput, .speaker, "the call plays where it can")
        XCTAssertEqual(environment.routes, ["bluetooth", "bluetooth live"])
        let errors = await log.errors()
        XCTAssertEqual(errors.count, 0)

        // The headset comes, and the call moves to it.
        environment.audioRoutes = onBluetooth
        environment.tell(.routeChanged(devicesChanged: true))
        XCTAssertEqual(environment.routes.last, "bluetooth live")
        XCTAssertEqual(conversation.activeAudioOutput, .bluetooth)
    }

    func testWhereTheSystemChoosesTheOutputAnyRouteIsTaken() async throws {
        let environment = FakeEnvironment()
        environment.audioRoutes = AudioRouteState(active: .hdmi, available: [], selectable: false)
        let conversation = Conversation(defaults: SessionOptions(), options: ConversationOptions(), environment: environment)
        try await conversation.startSession(auth)
        let log = EventLog(conversation)

        conversation.setAudioOutput(.speaker)

        XCTAssertEqual(conversation.audioOutput, .speaker)
        XCTAssertEqual(conversation.activeAudioOutput, .hdmi)
        XCTAssertEqual(conversation.availableAudioOutputs, [])
        let errors = await log.errors()
        XCTAssertEqual(errors.count, 0)
    }

    func testACallThatEndsHasNoActiveRouteAnymoreToldBeforeTheEnd() async throws {
        let (conversation, environment, log) = try await call()

        try await conversation.endSession()

        XCTAssertNil(conversation.activeAudioOutput)
        XCTAssertEqual(conversation.availableAudioOutputs, [])
        let seen = await log.names()
        XCTAssertEqual(seen, ["audioOutputChange", "statusChange", "disconnect"])
        XCTAssertNil(environment.audioHandler, "the call stopped listening")

        // A report on its way when the call ended says nothing.
        await log.clear()
        environment.audioRoutes = onBluetooth
        environment.tellLate(.routeChanged(devicesChanged: true))
        environment.tellLate(.interruptionBegan)
        XCTAssertNil(conversation.activeAudioOutput)
        XCTAssertFalse(conversation.onHold)
        let late = await log.names()
        XCTAssertEqual(late, [])
    }

    func testACallEndedByTheOtherSideHasNoActiveRouteAnymoreEither() async throws {
        let (conversation, environment, log) = try await call()

        environment.transport.state(.disconnected, reason: DisconnectReasons.roomDeleted)

        XCTAssertNil(conversation.activeAudioOutput)
        let seen = await log.names()
        XCTAssertEqual(seen.first, "audioOutputChange")
        XCTAssertEqual(seen.last, "disconnect", "the end is the last thing the call emits")
    }

    func testTheNextCallStartsWithItsOwnRoutes() async throws {
        let (conversation, environment, _) = try await call()
        try await conversation.endSession()

        environment.audioRoutes = AudioRouteState(active: .earpiece, available: [.speaker, .earpiece], selectable: true)
        try await conversation.startSession(auth)

        XCTAssertEqual(conversation.activeAudioOutput, .earpiece)
        XCTAssertEqual(environment.monitoringStarts, 2)
    }

    // MARK: - Hold

    func testACallIsHeldWhileSomethingElseHasTheAudio() async throws {
        let (conversation, environment, log) = try await call()
        XCTAssertFalse(conversation.onHold)

        environment.tell(.interruptionBegan)
        await settle()

        XCTAssertTrue(conversation.onHold)
        let seen = await log.seen()
        XCTAssertEqual(seen, [fixtureName(ConversationEvent.HoldChange(onHold: true))])
        XCTAssertFalse(environment.transport.micEnabled, "the microphone is muted for the agent")
        XCTAssertEqual(environment.transport.outputVolumes.last, 0, "the agent is silent")
        XCTAssertEqual(interrupts(environment.transport), 1, "what the agent was saying is interrupted, once")
        XCTAssertFalse(conversation.micMuted, "the app's own mute is not touched")
        XCTAssertEqual(conversation.outputVolume, 1, "nor its volume")
    }

    func testAHeldCallResumesByItselfWhenTheInterruptionEnds() async throws {
        let (conversation, environment, log) = try await call()
        conversation.setOutputVolume(0.4)
        environment.tell(.interruptionBegan)
        await log.clear()

        environment.tell(.interruptionEnded)
        await settle()

        XCTAssertFalse(conversation.onHold)
        let seen = await log.seen()
        XCTAssertEqual(seen, [fixtureName(ConversationEvent.HoldChange(onHold: false))])
        XCTAssertTrue(environment.transport.micEnabled)
        XCTAssertEqual(environment.transport.outputVolumes.last, 0.4, "the agent plays as loud as the app had set it")
        XCTAssertEqual(interrupts(environment.transport), 1, "nothing more is interrupted")
    }

    func testAHoldWhoseEndIsNeverToldEndsWhenTheAppComesBack() async throws {
        let (conversation, environment, _) = try await call()
        environment.tell(.interruptionBegan)
        await settle()

        environment.tell(.appBecameActive)
        await settle()

        XCTAssertFalse(conversation.onHold)
        XCTAssertTrue(environment.transport.micEnabled)
        XCTAssertEqual(environment.transport.outputVolumes.last, 1)
    }

    func testTheAppComingBackWithoutAHoldChangesNothing() async throws {
        let (conversation, environment, log) = try await call()
        let volumes = environment.transport.outputVolumes

        environment.tell(.appBecameActive)
        environment.tell(.interruptionEnded)

        XCTAssertFalse(conversation.onHold)
        XCTAssertEqual(environment.transport.outputVolumes, volumes)
        let seen = await log.seen()
        XCTAssertEqual(seen, [])
    }

    func testAnInterruptionToldTwiceIsOneHold() async throws {
        let (conversation, environment, log) = try await call()

        environment.tell(.interruptionBegan)
        environment.tell(.interruptionBegan)
        await settle()

        let seen = await log.names()
        XCTAssertEqual(seen, ["holdChange"])
        XCTAssertEqual(interrupts(environment.transport), 1)
        XCTAssertTrue(conversation.onHold)
    }

    func testACallTheAppHasMutedStaysMutedAfterAHold() async throws {
        let (conversation, environment, _) = try await call()
        try await conversation.setMicMuted(true)

        environment.tell(.interruptionBegan)
        await settle()
        environment.tell(.interruptionEnded)
        await settle()

        XCTAssertTrue(conversation.micMuted)
        XCTAssertFalse(environment.transport.micEnabled)
    }

    func testAMuteOrUnmuteDuringAHoldIsTheAppsChoiceForWhenTheCallResumes() async throws {
        let (conversation, environment, _) = try await call()
        environment.tell(.interruptionBegan)
        await settle()

        try await conversation.setMicMuted(true)
        XCTAssertTrue(conversation.micMuted)
        XCTAssertFalse(environment.transport.micEnabled, "still off for the hold")
        environment.tell(.interruptionEnded)
        await settle()
        XCTAssertFalse(environment.transport.micEnabled, "muted by the app now")

        environment.tell(.interruptionBegan)
        await settle()
        try await conversation.setMicMuted(false)
        XCTAssertFalse(conversation.micMuted)
        XCTAssertFalse(environment.transport.micEnabled, "still off for the hold")
        environment.tell(.interruptionEnded)
        await settle()
        XCTAssertTrue(environment.transport.micEnabled, "unmuted by the app")
    }

    func testAVolumeSetDuringAHoldAppliesWhenTheCallResumes() async throws {
        let (conversation, environment, _) = try await call()
        environment.tell(.interruptionBegan)
        await settle()

        conversation.setOutputVolume(0.25)
        XCTAssertEqual(conversation.outputVolume, 0.25)
        XCTAssertEqual(environment.transport.outputVolumes.last, 0, "still silent for the hold")

        environment.tell(.interruptionEnded)
        await settle()
        XCTAssertEqual(environment.transport.outputVolumes.last, 0.25)
    }

    func testWithTheOptionOffACallTakesNoNoticeOfInterruptions() async throws {
        var options = ConversationOptions()
        options.holdOnInterruption = false
        let (conversation, environment, log) = try await call(options)
        let volumes = environment.transport.outputVolumes

        environment.tell(.interruptionBegan)
        await settle()

        XCTAssertFalse(conversation.onHold)
        XCTAssertTrue(environment.transport.micEnabled)
        XCTAssertEqual(environment.transport.outputVolumes, volumes)
        XCTAssertEqual(interrupts(environment.transport), 0)
        let seen = await log.seen()
        XCTAssertEqual(seen, [])
    }

    func testACallThatEndsWhileItIsHeldIsNotHeldAnymoreToldBeforeTheEnd() async throws {
        let (conversation, environment, log) = try await call()
        environment.tell(.interruptionBegan)
        await log.clear()

        try await conversation.endSession()

        XCTAssertFalse(conversation.onHold)
        let seen = await log.names()
        XCTAssertEqual(seen, ["holdChange", "audioOutputChange", "statusChange", "disconnect"])

        await log.clear()
        environment.tellLate(.interruptionEnded)
        let late = await log.names()
        XCTAssertEqual(late, [])
    }

    func testTheNextCallDoesNotStartHeldBecauseTheOneBeforeEndedHeld() async throws {
        let (conversation, environment, _) = try await call()
        environment.tell(.interruptionBegan)
        await settle()
        try await conversation.endSession()

        try await conversation.startSession(auth)

        XCTAssertFalse(conversation.onHold)
        XCTAssertTrue(environment.transport.micEnabled)
        XCTAssertFalse(environment.transport.outputVolumes.contains(0))
    }

    func testSpeechIntoTheMicrophoneOfAHeldCallIsNotReportedAsMutedSpeech() async throws {
        var options = ConversationOptions()
        options.mutedSpeechDetection = true
        let (conversation, environment, log) = try await call(options)
        let heard = try XCTUnwrap(environment.transport.mutedSpeechHandler)
        try await conversation.setMicMuted(true)
        environment.tell(.interruptionBegan)
        await log.clear()

        heard(0.5)
        let during = await log.names()
        XCTAssertEqual(during, [])

        environment.tell(.interruptionEnded)
        heard(0.5)
        let after = await log.names()
        XCTAssertEqual(after, ["holdChange", "mutedSpeech"], "after the hold it is, for a microphone the app has muted")
    }

    func testAHoldWhoseMuteTheTransportFailsIsReportedAndTheCallIsHeldAllTheSame() async throws {
        let (conversation, environment, log) = try await call()
        environment.transport.micError = TestError("the track is gone")

        environment.tell(.interruptionBegan)

        XCTAssertTrue(conversation.onHold)
        XCTAssertEqual(environment.transport.outputVolumes.last, 0)
        let errors = await log.errors()
        XCTAssertEqual(errors.map(\.code), [.connectionFailed])
    }

    func testAReconnectingCallIsHeldWithoutAnInterrupt() async throws {
        let (conversation, environment, _) = try await call()
        environment.transport.state(.reconnecting)

        environment.tell(.interruptionBegan)
        await settle()

        XCTAssertTrue(conversation.onHold)
        XCTAssertEqual(interrupts(environment.transport), 0, "nothing is sent to an agent that cannot be reached")
    }

    func testAHoldBegunWhileReconnectingInterruptsTheAgentWhenItSpeaksIntoTheHold() async throws {
        let (conversation, environment, _) = try await call()
        environment.transport.state(.reconnecting)
        environment.tell(.interruptionBegan)
        environment.transport.state(.connected)
        await settle()
        XCTAssertEqual(interrupts(environment.transport), 0, "an agent that is not speaking has nothing to interrupt")

        environment.transport.transcription("a1", .agent, "Hello", isFinal: false)
        await settle()
        XCTAssertEqual(interrupts(environment.transport), 1, "what it says into the hold is interrupted")

        environment.transport.transcription("a1", .agent, "Hello", isFinal: true)
        environment.transport.transcription("a2", .agent, "Are you", isFinal: false)
        await settle()
        XCTAssertEqual(interrupts(environment.transport), 1, "once for the hold")
        XCTAssertTrue(conversation.onHold)
    }

    func testAHoldBegunWhileReconnectingAndOverBeforeTheAgentSpeaksOwesNothing() async throws {
        let (conversation, environment, _) = try await call()
        environment.transport.state(.reconnecting)
        environment.tell(.interruptionBegan)
        environment.tell(.interruptionEnded)
        environment.transport.state(.connected)
        environment.transport.transcription("a1", .agent, "Hello", isFinal: false)
        await settle()

        XCTAssertFalse(conversation.onHold)
        XCTAssertEqual(interrupts(environment.transport), 0)
    }
}
