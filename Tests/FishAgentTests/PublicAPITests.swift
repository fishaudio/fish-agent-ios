import FishAgent
import Foundation
import XCTest

// This file imports the SDK the way an app does: no `@testable`, and no
// `@_spi(Experimental)`. It uses the public API by name, so renaming or
// removing any of it stops the tests from compiling. After 1.0.0 that is a
// breaking change and needs a major version; see "Working on it" in the README.

/// What an app's own code looks like. Never run against a call.
@MainActor
private func anApp(_ conversation: Conversation, tokenJSON: Data) async throws {
    let token = try SessionToken(json: tokenJSON)
    _ = token.sessionId

    var defaults = SessionOptions(language: "ja", clientToolTimeout: 10, microphone: false)
    defaults.serverUrl = nil
    defaults.timezone = "Asia/Tokyo"
    defaults.context = SessionContextOptions(currentTime: true)
    defaults.overrides = SessionOverrides(firstMessage: "Hi", voiceId: "voice", language: "ja")
    defaults.dynamicVariables = ["name": "Ada", "age": 36]
    defaults.endUserId = "user-1"
    defaults.metadata = ["plan": "pro"]
    defaults.toolEvents = true
    defaults.clientTools = ["get_cart": { params, context in
        _ = (params["id"]?.stringValue, context.callId, context.toolName)
        return ["items": 2]
    }]

    var phone = ConversationOptions(audioOutput: .speaker)
    phone.mutedSpeechDetection = true
    phone.holdOnInterruption = false
    _ = Conversation(defaults: defaults, options: phone)
    let made = Conversation(defaults: defaults, options: ConversationOptions(audioOutput: .speaker))
    _ = (made.status, made.mode, made.micMuted, made.audioOutput, made.messages, made.endReason)
    _ = (made.isSpeaking, made.sessionId, made.transcript)
    let playing: AudioOutputRoute? = made.activeAudioOutput
    let choices: [AudioOutputRoute] = made.availableAudioOutputs
    let held: Bool = made.onHold
    _ = (playing, choices, held)
    let levels: (Float, Float) = (made.inputLevel, made.outputLevel)
    _ = levels

    let id: String = try await conversation.startSession(.sessionToken(token)) { $0.microphone = true }
    _ = id
    try await conversation.startSession(.agentId("agent"))
    try await conversation.setMicMuted(true)
    conversation.sendUserMessage("hello")
    conversation.sendUserMessage("hello", audio: true)
    conversation.sendUserActivity()
    conversation.interrupt()
    conversation.setAudioOutput(.earpiece)
    conversation.setAudioOutput(.wiredHeadset)
    conversation.setAudioOutput(.bluetooth)
    conversation.setOutputVolume(0.5)
    let _: Float = conversation.outputVolume
    conversation.registerClientTool("ping") { _, _ in nil }
    conversation.setAgentAudioFrameListener { frame in
        _ = (frame.samples.count, frame.sampleRate, frame.channelCount, frame.sampleCount, frame.data)
    }
    let listener: AudioFrameListener = { _ in }
    conversation.setMicrophoneAudioFrameListener(listener)
    conversation.setMicrophoneAudioFrameListener(nil)
    conversation.unregisterClientTool("ping")
    conversation.registerFallbackClientTool { _, context in .string(context.toolName) }
    conversation.registerFallbackClientTool(nil)
    try await conversation.startSession(.agentId("agent")) { $0.fallbackClientTool = nil }
    try await conversation.endSession()

    for message in conversation.messages { _ = (message.id, message.role, message.text, message.isFinal) }
    for segment in conversation.transcript { _ = (segment.segmentId, segment.role, segment.text, segment.isFinal) }

    for await event in conversation.events() {
        // An app matches the kinds it wants. The compiler asks for the `default`.
        switch event {
        case let event as ConversationEvent.Connect: _ = event.sessionId
        case let event as ConversationEvent.Disconnect: _ = event.reason
        case let event as ConversationEvent.StatusChange: _ = event.status
        case let event as ConversationEvent.ModeChange: _ = event.mode
        case let event as ConversationEvent.UserTranscript: _ = (event.segmentId, event.text, event.isFinal)
        case let event as ConversationEvent.AgentResponseDelta: _ = (event.segmentId, event.delta, event.text)
        case let event as ConversationEvent.AgentResponse: _ = (event.segmentId, event.text)
        case let event as ConversationEvent.Message: _ = (event.role, event.text)
        case let event as ConversationEvent.ToolCallStarted:
            _ = (event.callId, event.toolName, event.source, event.input, event.inputTruncated)
        case let event as ConversationEvent.ToolCallCompleted:
            _ = (event.callId, event.toolName, event.source, event.output, event.outputTruncated)
        case let event as ConversationEvent.ToolCallFailed:
            _ = (event.callId, event.toolName, event.source, event.error, event.httpStatus)
        case let event as ConversationEvent.MutedSpeech:
            let level: Float = event.level
            _ = level
        case let event as ConversationEvent.AudioOutputChange:
            let active: AudioOutputRoute? = event.activeAudioOutput
            let available: [AudioOutputRoute] = event.availableAudioOutputs
            _ = (active, available)
        case let event as ConversationEvent.HoldChange:
            let held: Bool = event.onHold
            _ = held
        case let event as ConversationEvent.Error:
            let error: FishAgentError = event.error
            _ = (error.code, error.message, error.statusCode, error.stage, error.recovered, error.underlyingError)
        default: break
        }
    }
}

final class PublicAPITests: XCTestCase {
    func testTheAppAboveCompiles() {
        // Compiling this file is the test. The reference keeps `anApp` from being reported as unused.
        _ = anApp
    }

    /// The values the other SDKs and the API use. Changing one changes what apps have stored and compared.
    func testTheValueTypesCarryTheSharedNames() {
        XCTAssertEqual(
            [EndReason.userHangup, .agentHangup, .conversationTimeout, .escalated, .llmEndpointFailure, .internalError, .connectionLost]
                .map(\.rawValue),
            ["user_hangup", "agent_hangup", "conversation_timeout", "escalated", "llm_endpoint_failure", "internal_error", "connection_lost"]
        )
        XCTAssertEqual(
            [
                FishAgentError.Code.sessionRequestFailed, .agentNotPublic, .originForbidden, .insufficientCredit,
                .unsupportedTransport, .micPermissionDenied, .deviceChangeFailed, .connectionFailed, .sessionExpired,
                .toolFailed, .toolTimeout, .providerError, .internalError,
            ].map(\.rawValue),
            [
                "session_request_failed", "agent_not_public", "origin_forbidden", "insufficient_credit",
                "unsupported_transport", "mic_permission_denied", "device_change_failed", "connection_failed",
                "session_expired", "tool_failed", "tool_timeout", "provider_error", "internal_error",
            ]
        )
        XCTAssertEqual([FishAgentError.Stage.llm, .stt, .tts, .runtime].map(\.rawValue), ["llm", "stt", "tts", "runtime"])
        XCTAssertEqual(
            [AudioOutputRoute.auto, .speaker, .earpiece, .wiredHeadset, .bluetooth, .airPlay, .carAudio, .hdmi, .lineOut, .other]
                .map(\.rawValue),
            ["auto", "speaker", "earpiece", "wired_headset", "bluetooth", "airplay", "car_audio", "hdmi", "line_out", "other"]
        )
        XCTAssertEqual(
            [ToolCallSource.client, .webhook, .mcp, .builtin, .background, .unknown].map(\.rawValue),
            ["client", "webhook", "mcp", "builtin", "background", "unknown"]
        )
        XCTAssertEqual(ConversationUsageError.callAlreadyActive.rawValue, "call_already_active")
        XCTAssertEqual(ConversationStatus.allCases.map(\.rawValue), ["idle", "connecting", "connected", "reconnecting", "ended"])
        XCTAssertEqual(AgentMode.allCases.map(\.rawValue), ["listening", "thinking", "speaking"])
        XCTAssertEqual(MessageRole.allCases.map(\.rawValue), ["user", "agent"])
    }

    /// A value from a newer runtime or a stored one is a value like any other, and falls to an app's `default`.
    func testAValueThisVersionDoesNotKnowIsStillAValue() {
        let reason = EndReason(rawValue: "moved_to_voicemail")
        XCTAssertNotEqual(reason, .agentHangup)
        XCTAssertEqual(reason, EndReason(rawValue: "moved_to_voicemail"))
        XCTAssertEqual("\(reason)", "moved_to_voicemail")
    }

    /// The join token lets anyone into the call. None of the ways a value gets printed shows it.
    func testASessionTokenNeverPrintsItsJoinToken() throws {
        let token = try SessionToken(json: Data(#"""
        {"transport":"livekit","session_id":"sess-1","livekit_url":"wss://room.example","token":"SECRET-JOIN-TOKEN"}
        """#.utf8))
        var dumped = ""
        dump(token, to: &dumped)
        for printed in ["\(token)", String(describing: token), String(reflecting: token), dumped] {
            XCTAssertFalse(printed.contains("SECRET"), printed)
            XCTAssertFalse(printed.contains("room.example"), printed)
            XCTAssertTrue(printed.contains("sess-1"), printed)
        }
    }
}
