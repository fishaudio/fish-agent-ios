import Foundation
import os

/// How long after connecting the agent gets to show up. Normal joins land within a couple of seconds.
let agentJoinTimeoutMs = 15000

/// The agent's state is published seconds before its ready signal, so a state
/// alone only proves the agent joined. Queued messages wait this long for the
/// ready signal before treating the agent as an older runtime that never sends one.
let agentReadyFallbackMs = 8000

/// The runtime tears the room down right after announcing `session.ended`. If
/// that never lands, end locally with the announced reason.
let sessionEndedGraceMs = 10000

/// How long a hangup waits for its goodbye to be sent. While the connection is
/// being restored a send can wait for seconds; the participant leaving is the
/// runtime's fallback.
let hangupSendTimeoutMs = 2000

let sdkLog = Logger(subsystem: "audio.fish.agent", category: "FishAgent")

/// Everything a session needs from outside itself. Tests replace all of it.
@MainActor
struct SessionDependencies {
    let makeTransport: @MainActor () -> Transport
    let tokens: SessionTokenResolver
    let scheduler: Scheduler
    /// Receives every event, synchronously, in order.
    let onEvent: @MainActor (ConversationEvent) -> Void
}

/// One call: the state machine between the app-facing `Conversation` and the
/// transport. Port of packages/client/src/session/agentSession.ts, which is the
/// reference; behaviour written down in docs/protocol.md is followed to the letter.
@MainActor
final class AgentSession: TransportDelegate {
    let sessionId: String
    private(set) var status: ConversationStatus = .connecting
    private(set) var mode: AgentMode = .listening
    private(set) var micMuted = false
    private(set) var endReason: EndReason?

    private let transport: Transport
    private let scheduler: Scheduler
    private let onEvent: @MainActor (ConversationEvent) -> Void
    private var tools: ClientToolDispatcher!

    /// Reason announced by the runtime over `session.ended`, held until the transport disconnects.
    private var announcedEndReason: EndReason?
    private var endedGraceTimer: ScheduledWork?
    private var endedByClient = false
    private var ending: Task<Void, Error>?

    /// Text already delivered per agent segment, to work out deltas from full-text updates.
    private var agentSegments: [String: String] = [:]
    /// Every transcript segment so far, in conversation order.
    private(set) var transcript: [TranscriptSegment] = []
    private var transcriptIndex: [String: Int] = [:]
    private var typedMessageCount = 0

    // Data packets reach only participants already in the room, and the agent
    // registers its handlers while it starts up. So typed messages wait here
    // until the agent announces itself: its ready signal, or for older
    // runtimes its first state followed by agentReadyFallbackMs without one.
    private var agentPresent = false
    /// The agent participant is in the room (any state seen), ready or not.
    private var agentJoined = false
    private var pendingMessages: [JSONValue] = []
    private var joinTimer: ScheduledWork?
    private var readyFallbackTimer: ScheduledWork?

    /// Messages on their way out. One task drains it, so they leave in the order they were queued.
    private var outbox: [JSONValue] = []
    private var draining = false

    private init(sessionId: String, transport: Transport, scheduler: Scheduler, onEvent: @escaping @MainActor (ConversationEvent) -> Void) {
        self.sessionId = sessionId
        self.transport = transport
        self.scheduler = scheduler
        self.onEvent = onEvent
    }

    var isSpeaking: Bool { mode == .speaking }

    // MARK: - Starting

    /// Gets a session token if needed, connects and hands back a live session.
    /// Throws `FishAgentError` when the session request or the connection fails.
    ///
    /// `registry` is the call's tools when the caller keeps changing them
    /// while the call starts; without one they are the options' tools.
    static func start(
        _ auth: SessionAuth,
        options: SessionOptions,
        dependencies: SessionDependencies,
        registry: ClientToolRegistry? = nil
    ) async throws -> AgentSession {
        let sessionToken = try await dependencies.tokens.resolve(auth, options: options)
        // A start that was hung up on during the session request joins no room.
        try Task.checkCancellation()
        let transport = dependencies.makeTransport()
        let session = AgentSession(
            sessionId: sessionToken.sessionId,
            transport: transport,
            scheduler: dependencies.scheduler,
            onEvent: dependencies.onEvent
        )
        if !options.microphone { session.micMuted = true }
        session.tools = ClientToolDispatcher(
            registry: registry ?? ClientToolRegistry(tools: options.clientTools, fallback: options.fallbackClientTool),
            fallbackTimeoutMs: Int((options.clientToolTimeout * 1000).rounded()),
            scheduler: dependencies.scheduler,
            send: { [transport] message in try await transport.sendClientEvent(message) },
            onError: { [weak session] error in session?.emit(ConversationEvent.Error(error: error)) }
        )

        do {
            try await transport.connect(sessionToken: sessionToken, delegate: session, microphone: options.microphone)
        } catch {
            // connect() can fail after the room is joined (the microphone, for
            // one); leave it, or the room stays connected with no owner.
            try? await transport.disconnect()
            session.finalize(.connectionLost)
            if error is CancellationError { throw error }
            throw error as? FishAgentError
                ?? FishAgentError(.connectionFailed, "Could not establish the realtime session", underlyingError: error)
        }

        if session.status == .connecting {
            session.setStatus(.connected)
            session.emit(ConversationEvent.Connect(sessionId: session.sessionId))
        }
        if !session.agentJoined, session.status == .connected {
            session.joinTimer = session.scheduler.schedule(afterMilliseconds: agentJoinTimeoutMs) { [weak session] in
                session?.joinTimer = nil
                session?.abandonAgentWait()
            }
        }
        return session
    }

    // MARK: - Text and control

    /// Typed turns get a text-only reply unless `audio` is true.
    func sendUserMessage(_ text: String, audio: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let message = ClientMessages.userMessage(text: trimmed, audio: audio)
        if agentPresent { sendClientEvent(message) } else { pendingMessages.append(message) }
        recordTypedUserMessage(trimmed)
    }

    func sendUserActivity() { sendClientEvent(ClientMessages.userActivity) }

    func interrupt() { sendClientEvent(ClientMessages.userInterrupt) }

    func registerClientTool(_ name: String, handler: @escaping ClientToolHandler) {
        tools.register(name, handler: handler)
    }

    func unregisterClientTool(_ name: String) {
        tools.unregister(name)
    }

    func registerFallbackClientTool(_ handler: ClientToolHandler?) {
        tools.setFallback(handler)
    }

    // MARK: - Audio

    var inputLevel: Float { status == .ended ? 0 : transport.inputLevel }
    var outputLevel: Float { status == .ended ? 0 : transport.outputLevel }

    /// The call is held: the microphone is off for the agent and the agent is
    /// silent. `micMuted` and the volume stay the app's own, and apply again
    /// when the hold ends.
    private(set) var held = false
    /// A hold that began while the call was not connected, reconnecting for
    /// one, owes the agent its interrupt: it is sent once the call is
    /// connected and the agent speaks into the hold.
    private var interruptOwed = false
    /// The volume the app asked for, applied whenever the call is not held.
    private var volume: Float = 1

    func setOutputVolume(_ volume: Float) {
        self.volume = volume
        guard status != .ended, !held else { return }
        transport.setOutputVolume(volume)
    }

    /// Holds the call or resumes it. A hold interrupts what the agent was
    /// saying, once, and sends nothing else: there is no hold in the protocol
    /// yet. A microphone the transport cannot turn off or on again is
    /// reported, and the call is held or resumed all the same.
    func setHeld(_ hold: Bool) {
        guard status != .ended, hold != held else { return }
        held = hold
        transport.setOutputVolume(hold ? 0 : volume)
        if hold, status == .connected { interrupt() }
        interruptOwed = hold && status != .connected
        // A microphone the app has muted stays as it is.
        guard !micMuted else { return }
        Task { @MainActor in
            // By the time this runs, the app may have muted, or the hold ended again: the newest state wins.
            guard self.status != .ended, self.held == hold, !self.micMuted else { return }
            do {
                try await self.transport.setMicEnabled(!hold)
            } catch {
                self.emit(ConversationEvent.Error(error: FishAgentError(
                    .connectionFailed,
                    hold ? "Could not mute the microphone for the hold" : "Could not turn the microphone on again after the hold",
                    underlyingError: error
                )))
            }
        }
    }

    /// After a start without the microphone, the first unmute captures and
    /// publishes it. During a hold it is recorded, and applies when the hold ends.
    func setMicMuted(_ muted: Bool) async throws {
        if held {
            micMuted = muted
            return
        }
        let previous = micMuted
        micMuted = muted
        do {
            try await transport.setMicEnabled(!muted)
        } catch {
            micMuted = previous
            if error is CancellationError { throw error }
            throw error as? FishAgentError
                ?? FishAgentError(.connectionFailed, "Could not toggle the microphone", underlyingError: error)
        }
    }

    // MARK: - Ending

    /// Hangs up. Safe to call more than once: concurrent calls share one hangup.
    func end() async throws {
        if let ending { return try await ending.value }
        if status == .ended { return }
        let attempt = Task { @MainActor in try await self.endOnce() }
        ending = attempt
        do {
            try await attempt.value
        } catch {
            // A failed teardown can be tried again.
            ending = nil
            throw error
        }
    }

    private func endOnce() async throws {
        endedByClient = true
        // A graceful hangup; the participant leaving is the runtime's fallback if this is lost.
        await sendHangup()
        try await transport.disconnect()
        finalize(.userHangup)
    }

    // MARK: - Internals

    /// Sends `user.hangup` and returns when it is sent, has failed, or `hangupSendTimeoutMs` have passed.
    private func sendHangup() async {
        final class Once { var done = false }
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finish: @MainActor () -> Void = {
                guard !once.done else { return }
                once.done = true
                continuation.resume()
            }
            let limit = scheduler.schedule(afterMilliseconds: hangupSendTimeoutMs, finish)
            Task { @MainActor [transport] in
                try? await transport.sendClientEvent(ClientMessages.userHangup)
                limit.cancel()
                finish()
            }
        }
    }

    private func emit(_ event: ConversationEvent) {
        onEvent(event)
    }

    private func sendClientEvent(_ message: JSONValue) {
        outbox.append(message)
        guard !draining else { return }
        draining = true
        Task { @MainActor in
            while !self.outbox.isEmpty {
                let next = self.outbox.removeFirst()
                do {
                    try await self.transport.sendClientEvent(next)
                } catch {
                    self.emit(ConversationEvent.Error(error: FishAgentError(.connectionFailed, "Failed to send to the agent", underlyingError: error)))
                }
            }
            self.draining = false
        }
    }

    private func setStatus(_ next: ConversationStatus) {
        guard status != next else { return }
        status = next
        emit(ConversationEvent.StatusChange(status: next))
        interruptIntoHold()
    }

    private func setMode(_ next: AgentMode) {
        guard mode != next else { return }
        mode = next
        emit(ConversationEvent.ModeChange(mode: next))
        interruptIntoHold()
    }

    /// The one interrupt of a hold that began while the call was not
    /// connected, sent when there is something to interrupt: the agent
    /// speaking, which the user would not hear.
    private func interruptIntoHold() {
        guard interruptOwed, held, status == .connected, mode == .speaking else { return }
        interruptOwed = false
        interrupt()
    }

    private func handleAgentPresent() {
        guard !agentPresent else { return }
        agentPresent = true
        agentJoined = true
        clearAgentTimers()
        let pending = pendingMessages
        pendingMessages = []
        pending.forEach(sendClientEvent)
    }

    private func handleAgentJoined() {
        guard !agentJoined else { return }
        agentJoined = true
        joinTimer?.cancel()
        joinTimer = nil
        if !agentPresent, status != .ended {
            readyFallbackTimer = scheduler.schedule(afterMilliseconds: agentReadyFallbackMs) { [weak self] in
                guard let self else { return }
                self.readyFallbackTimer = nil
                if self.status != .ended { self.handleAgentPresent() }
            }
        }
    }

    private func clearAgentTimers() {
        joinTimer?.cancel()
        joinTimer = nil
        readyFallbackTimer?.cancel()
        readyFallbackTimer = nil
    }

    private func abandonAgentWait() {
        guard status != .ended, !agentPresent, !agentJoined else { return }
        emit(ConversationEvent.Error(error: FishAgentError(.connectionFailed, "The agent did not join the session")))
        disconnectQuietly()
        finalize(.connectionLost)
    }

    /// Leaves the room without waiting and without reporting a failure: the session is ending anyway.
    private func disconnectQuietly() {
        Task { @MainActor [transport] in try? await transport.disconnect() }
    }

    private func finalize(_ reason: EndReason) {
        guard status != .ended else { return }
        clearAgentTimers()
        endedGraceTimer?.cancel()
        endedGraceTimer = nil
        tools.stop()
        endReason = reason
        setStatus(.ended)
        emit(ConversationEvent.Disconnect(reason: reason))
    }

    private func handleSessionEnded(_ reason: String?) {
        guard status != .ended, announcedEndReason == nil else { return }
        // A reason this SDK does not know voids the announcement; the transport's signals decide instead.
        guard let announced = EndReason.announced(reason) else { return }
        announcedEndReason = announced
        endedGraceTimer = scheduler.schedule(afterMilliseconds: sessionEndedGraceMs) { [weak self] in
            guard let self else { return }
            self.endedGraceTimer = nil
            self.disconnectQuietly()
            self.finalize(announced)
        }
    }

    private func toolSource(_ message: JSONValue) -> ToolCallSource {
        message["toolSource"]?.stringValue.map(ToolCallSource.init(rawValue:)) ?? .unknown
    }

    /// A known message without a field it cannot be handled without. The TypeScript client has no such check.
    private func dropped(_ message: JSONValue, missing: String) {
        sdkLog.debug("Dropped a \(message["type"]?.stringValue ?? "?", privacy: .public) message without `\(missing, privacy: .public)`")
    }

    private func recordSegment(role: MessageRole, segmentId: String, text: String, isFinal: Bool) {
        let key = "\(role.rawValue):\(segmentId)"
        let segment = TranscriptSegment(segmentId: segmentId, role: role, text: text, isFinal: isFinal)
        if let index = transcriptIndex[key] {
            transcript[index] = segment
        } else {
            transcriptIndex[key] = transcript.count
            transcript.append(segment)
        }
    }

    /// Typed messages are not echoed by the server; the sender shows its own message.
    private func recordTypedUserMessage(_ text: String) {
        typedMessageCount += 1
        let segmentId = "typed_\(typedMessageCount)"
        recordSegment(role: .user, segmentId: segmentId, text: text, isFinal: true)
        emit(ConversationEvent.UserTranscript(segmentId: segmentId, text: text, isFinal: true))
        emit(ConversationEvent.Message(role: .user, text: text))
    }

    // MARK: - TransportDelegate

    func transportDidSeeAgentReady() { handleAgentPresent() }

    // "listening" is the default mode; the agent's state supplies the thinking
    // edge; speaking follows the transcript segments.
    func transportDidSeeAgentState(_ state: String) {
        handleAgentJoined()
        if state == "thinking" { setMode(.thinking) }
    }

    func transportDidChangeConnectionState(_ state: TransportConnectionState, reason: String?) {
        guard status != .ended else { return }
        switch state {
        case .reconnecting:
            setStatus(.reconnecting)
        case .connected:
            if status == .reconnecting { setStatus(.connected) }
        case .disconnected:
            // In order of priority (docs/protocol.md, section 7): the user hung
            // up; the runtime announced why; otherwise a guess from the
            // transport. Without an announcement, an agent that left and a
            // deleted room cannot be told apart and both read as agent_hangup;
            // anything else is connection_lost.
            let ended: EndReason
            if endedByClient {
                ended = .userHangup
            } else if let announcedEndReason {
                ended = announcedEndReason
            } else if reason == DisconnectReasons.agentLeft || reason == DisconnectReasons.roomDeleted
                || reason == DisconnectReasons.roomClosed
            {
                ended = .agentHangup
            } else {
                ended = .connectionLost
            }
            finalize(ended)
        }
    }

    func transportDidReceiveTranscription(_ update: TranscriptionSegmentUpdate) {
        if update.role == .user {
            recordSegment(role: .user, segmentId: update.segmentId, text: update.text, isFinal: update.isFinal)
            emit(ConversationEvent.UserTranscript(segmentId: update.segmentId, text: update.text, isFinal: update.isFinal))
            if update.isFinal { emit(ConversationEvent.Message(role: .user, text: update.text)) }
            return
        }
        // Agent text follows playback, so streaming text means the agent is
        // audibly speaking, and the segment closing means it has finished.
        setMode(update.isFinal ? .listening : .speaking)
        recordSegment(role: .agent, segmentId: update.segmentId, text: update.text, isFinal: update.isFinal)
        let previous = agentSegments[update.segmentId] ?? ""
        let delta = update.text.hasPrefix(previous) ? String(update.text.dropFirst(previous.count)) : update.text
        agentSegments[update.segmentId] = update.text
        if !delta.isEmpty {
            emit(ConversationEvent.AgentResponseDelta(segmentId: update.segmentId, delta: delta, text: update.text))
        }
        if update.isFinal {
            agentSegments[update.segmentId] = nil
            emit(ConversationEvent.AgentResponse(segmentId: update.segmentId, text: update.text))
            emit(ConversationEvent.Message(role: .agent, text: update.text))
        }
    }

    func transportDidReceiveAgentEvent(_ message: JSONValue) {
        switch message["type"]?.stringValue {
        case "client_tool.call":
            guard let callId = message["callId"]?.stringValue else { return dropped(message, missing: "callId") }
            guard let toolName = message["toolName"]?.stringValue else { return dropped(message, missing: "toolName") }
            tools.dispatch(
                ClientToolCall(
                    callId: callId,
                    toolName: toolName,
                    params: message["params"]?.objectValue ?? [:],
                    expectsResponse: message["expectsResponse"]?.boolValue == true,
                    timeoutMs: message["timeoutMs"]?.numberValue
                )
            )
        case "tool.started":
            guard let callId = message["callId"]?.stringValue else { return dropped(message, missing: "callId") }
            guard let toolName = message["toolName"]?.stringValue else { return dropped(message, missing: "toolName") }
            emit(ConversationEvent.ToolCallStarted(
                callId: callId,
                toolName: toolName,
                source: toolSource(message),
                input: message["input"]?.stringValue ?? "",
                inputTruncated: message["inputTruncated"]?.boolValue == true
            ))
        case "tool.completed":
            guard let callId = message["callId"]?.stringValue else { return dropped(message, missing: "callId") }
            guard let toolName = message["toolName"]?.stringValue else { return dropped(message, missing: "toolName") }
            emit(ConversationEvent.ToolCallCompleted(
                callId: callId,
                toolName: toolName,
                source: toolSource(message),
                output: message["output"]?.stringValue ?? "",
                outputTruncated: message["outputTruncated"]?.boolValue == true
            ))
        case "tool.failed":
            guard let callId = message["callId"]?.stringValue else { return dropped(message, missing: "callId") }
            guard let toolName = message["toolName"]?.stringValue else { return dropped(message, missing: "toolName") }
            emit(ConversationEvent.ToolCallFailed(
                callId: callId,
                toolName: toolName,
                source: toolSource(message),
                error: message["error"]?.stringValue ?? "",
                httpStatus: message["httpStatus"]?.numberValue.map { Int($0) }
            ))
        case "session.ended":
            handleSessionEnded(message["reason"]?.stringValue)
        case "error":
            // The message carries a category only; the wording is the SDK's own.
            let provider = message["code"]?.stringValue == "provider_error"
            let recovered = message["recovered"]?.boolValue
            let base = provider ? "An upstream provider failed during the session" : "The agent runtime hit an internal error"
            emit(ConversationEvent.Error(error: FishAgentError(
                provider ? .providerError : .internalError,
                recovered == true ? "\(base), the agent is retrying this turn" : base,
                stage: FishAgentError.Stage.known(message["stage"]?.stringValue),
                recovered: recovered
            )))
        default:
            // Unknown message types are ignored by contract: the protocol only adds things.
            break
        }
    }
}
