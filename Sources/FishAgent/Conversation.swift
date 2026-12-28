import Combine
import Foundation

/// A voice conversation with a Fish Audio agent, and what a phone needs around
/// it: the microphone permission and audio routing.
///
/// Create one and keep it (as a `@StateObject`, for example). It can make any
/// number of calls, one at a time. Read state from the published properties;
/// `events()` tells what happened.
///
/// ```swift
/// @StateObject private var conversation = Conversation()
///
/// let token = try SessionToken(json: responseBody)
/// try await conversation.startSession(.sessionToken(token))
/// ```
///
/// Add `NSMicrophoneUsageDescription` to the app's Info.plist, and the `audio`
/// background mode for calls that continue in the background.
///
/// Only one call can run in an app at a time, whichever `Conversation` makes it.
@MainActor
public final class Conversation: ObservableObject {
    /// `idle` before the first call and after a start that failed. Stays `ended` after a call until the next one starts.
    @Published public private(set) var status: ConversationStatus = .idle
    @Published public private(set) var mode: AgentMode = .listening
    @Published public private(set) var micMuted = false
    /// The route that was asked for. Where the agent's voice plays right now is `activeAudioOutput`.
    @Published public private(set) var audioOutput: AudioOutputRoute
    /// Where the agent's voice plays in the current call: never `auto`. `nil`
    /// when there is no call.
    ///
    /// It differs from `audioOutput` when that is `auto`, and when the route
    /// that was asked for is not there: a call always plays somewhere. Besides
    /// the routes an app can ask for, it can be one the user chose outside the
    /// app: `airPlay`, `carAudio`, `hdmi`, `lineOut` or `other`.
    @Published public private(set) var activeAudioOutput: AudioOutputRoute?
    /// The routes the current call can play on, for a picker: what
    /// `setAudioOutput(_:)` takes right now besides `auto`, in the order `auto`
    /// prefers them. A headset is in it while it is connected, `earpiece` on an
    /// iPhone with no wired headset plugged in. Empty when there is no call,
    /// and on tvOS, visionOS and macOS, where the system chooses the output.
    @Published public private(set) var availableAudioOutputs: [AudioOutputRoute] = []
    /// The call is held while something else has the audio for a while. See `ConversationOptions.holdOnInterruption`.
    @Published public private(set) var onHold = false
    /// How loud the agent plays, from 0 (silent) to 1 (as its audio arrives). Change it with `setOutputVolume(_:)`.
    @Published public private(set) var outputVolume: Float = 1
    /// The chat log of the current call, streaming entries included (see
    /// `ChatMessage.isFinal`). It stays after the call ends and is emptied when
    /// the next call starts. For finished messages only, take
    /// `ConversationEvent.message` from `events()`.
    @Published public private(set) var messages: [ChatMessage] = []
    /// Why the last call ended. `nil` during a call and before the first one.
    @Published public private(set) var endReason: EndReason?

    public var isSpeaking: Bool { mode == .speaking }

    /// How loud the microphone is right now, from 0 to 1, to show the user that
    /// they are heard. It is the RMS of the newest audio: silence reads 0 and a
    /// full-scale sine wave 0.71. Speech stays far below full scale, so a meter
    /// usually magnifies the value.
    ///
    /// It is not published, because it changes with every audio buffer, about
    /// 100 times a second. Read it each time you draw, from a `TimelineView` or
    /// a display link.
    ///
    /// It is 0 while the microphone is muted and when there is no call.
    public var inputLevel: Float { liveSession?.inputLevel ?? 0 }

    /// How loud the agent's voice is right now, for a waveform or an orb. It is
    /// measured and read like `inputLevel`.
    ///
    /// It is the level of the agent's voice as it arrives, before the device's
    /// volume. Background sound the agent plays is not counted. It is 0 while
    /// the agent is silent and when there is no call.
    public var outputLevel: Float { liveSession?.outputLevel ?? 0 }

    /// The ID of the current or last call's session.
    public var sessionId: String? { session?.sessionId }

    private let defaults: SessionOptions
    private let environment: ConversationEnvironment

    /// One call to `startSession` that is still on its way.
    @MainActor
    private final class PendingStart {
        var task: Task<String, Error>?
        /// `endSession` ran while this was starting.
        var cancelled = false
        /// This start's session became the conversation's session.
        var published = false
        var result: Result<String, Error>?
        var waiters: [UUID: CheckedContinuation<String, Error>] = [:]
        /// The tools of this start's call, from before the call exists.
        var registry = ClientToolRegistry()
    }

    private var session: AgentSession?
    private var sessionStart: PendingStart?
    private var starting: PendingStart?
    /// The start whose call holds the audio route.
    private var platformOwner: PendingStart?
    /// This conversation's claim on the one call an app can have. Not the
    /// conversation itself: its call is still ending after it is released,
    /// and a new conversation can then be given the same address.
    private let slot = CallSlot.Claim()
    private var tools: [String: ClientToolHandler]
    /// Each side's audio on its way to the app's frame listener. They outlive calls.
    private let agentTap = AudioTap()
    private let microphoneTap = AudioTap()
    private var fallbackTool: ClientToolHandler?
    private let mutedSpeechDetection: Bool
    private let holdOnInterruption: Bool
    /// The call's routes can be chosen on this device. Known once the call has told its routes.
    private var audioOutputSelectable = false
    private var streams: [UUID: AsyncStream<ConversationEvent>.Continuation] = [:]

    private var liveSession: AgentSession? {
        guard let session, session.status != .ended else { return nil }
        return session
    }

    /// - Parameters:
    ///   - defaults: options for every call. `startSession` can adjust them per call.
    ///   - options: what the phone needs around calls.
    public convenience init(defaults: SessionOptions = SessionOptions(), options: ConversationOptions = ConversationOptions()) {
        self.init(defaults: defaults, options: options, environment: AppleEnvironment())
    }

    init(defaults: SessionOptions, options: ConversationOptions, environment: ConversationEnvironment) {
        self.defaults = defaults
        self.environment = environment
        audioOutput = options.audioOutput
        mutedSpeechDetection = options.mutedSpeechDetection
        holdOnInterruption = options.holdOnInterruption
        tools = defaults.clientTools
        fallbackTool = defaults.fallbackClientTool
    }

    deinit {
        // Releasing the conversation ends its call. Best effort: call endSession() to wait for it.
        // A stream does not end because its continuation goes away, so each one is ended here.
        for stream in streams.values { stream.finish() }
        let session = session
        let environment = environment
        let slot = slot
        Task { @MainActor in
            // Without a live call nothing else frees the slot: a start that
            // has not run yet finds the conversation gone and frees it too.
            guard let session, session.status != .ended else { return CallSlot.release(slot) }
            try? await session.end()
            environment.callDidEnd()
            CallSlot.release(slot)
        }
    }

    /// What happens during calls, as a new stream for each caller. Nothing is
    /// replayed: an event from before the stream was made is gone, so read
    /// state from the published properties. A consumer that falls more than
    /// 256 events behind loses the oldest ones.
    public func events() -> AsyncStream<ConversationEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            streams[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.streams[id] = nil }
            }
        }
    }

    // MARK: - Starting

    /// Starts a call and returns its session ID once it is connected. The agent
    /// may still be joining then; messages sent early are held until it is ready.
    ///
    /// Asks for the microphone permission if the user has not been asked yet.
    ///
    /// Calling this again while a start is on its way, or while a call is live,
    /// joins that call and returns its ID. The start belongs to the
    /// conversation, not to the caller: cancelling the calling task stops the
    /// wait, not the call. Use `endSession()` to hang up.
    ///
    /// - Parameter configure: adjusts `SessionOptions` for this call, starting from the conversation's defaults.
    /// - Throws: `FishAgentError` when the call cannot be set up (`status` goes
    ///   back to `idle`); `CancellationError` when `endSession()` ran while
    ///   this was starting, or the calling task was cancelled;
    ///   `ConversationUsageError.callAlreadyActive` when another `Conversation` has a call in progress.
    @discardableResult
    public func startSession(_ auth: SessionAuth, configure: ((inout SessionOptions) -> Void)? = nil) async throws -> String {
        if let live = liveSession { return live.sessionId }
        let pending: PendingStart
        if let existing = starting, !existing.cancelled {
            pending = existing
        } else {
            pending = try beginStart(auth, configure: configure, after: starting)
        }
        return try await wait(for: pending)
    }

    private func beginStart(_ auth: SessionAuth, configure: ((inout SessionOptions) -> Void)?, after previous: PendingStart?) throws -> PendingStart {
        guard CallSlot.claim(slot) else { throw ConversationUsageError.callAlreadyActive }
        var options = defaults
        // The conversation's tools are the defaults' and what was registered,
        // removed or replaced since. The per-call options go on top and win.
        options.clientTools = [:]
        options.fallbackClientTool = fallbackTool
        configure?(&options)
        options.clientTools = tools.merging(options.clientTools) { _, perCall in perCall }

        let pending = PendingStart()
        pending.registry = ClientToolRegistry(tools: options.clientTools, fallback: options.fallbackClientTool)
        starting = pending
        messages = []
        endReason = nil
        status = .connecting
        let finalOptions = options
        pending.task = Task { @MainActor [weak self, slot] in
            // A start that was hung up on releases what it holds before the next one begins.
            _ = await previous?.task?.result
            guard let self else {
                // Released before this start ran: nobody is left to free the slot it claimed.
                CallSlot.release(slot)
                throw CancellationError()
            }
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await self.runStart(pending, auth, finalOptions))
            } catch {
                // A start that was hung up on ends as a cancellation, whatever
                // it was doing: a cancelled session request fails with a
                // network error, which is not what happened.
                outcome = .failure(pending.cancelled ? CancellationError() : error)
            }
            pending.result = outcome
            let waiters = pending.waiters
            pending.waiters = [:]
            waiters.values.forEach { $0.resume(with: outcome) }
            return try outcome.get()
        }
        return pending
    }

    /// Waits for a start. A cancelled caller stops waiting; the start goes on.
    private func wait(for pending: PendingStart) async throws -> String {
        if let result = pending.result { return try result.get() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                if let result = pending.result {
                    continuation.resume(with: result)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    pending.waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in
                pending.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    private func runStart(_ pending: PendingStart, _ auth: SessionAuth, _ options: SessionOptions) async throws -> String {
        defer { if starting === pending { starting = nil } }
        do {
            if pending.cancelled { throw CancellationError() }
            // Before the session request: a refusal must not cost a server session.
            if options.microphone {
                guard await environment.requestMicrophonePermission() else {
                    throw FishAgentError(
                        .micPermissionDenied,
                        "The microphone permission is not granted. The user can turn it on in Settings."
                    )
                }
                if pending.cancelled { throw CancellationError() }
            }
            platformOwner = pending
            environment.callWillStart()
            environment.applyAudioOutput(audioOutput, callActive: false)
            let started = try await AgentSession.start(
                auth,
                options: options,
                dependencies: SessionDependencies(
                    // Created only once a session token is in hand: a failed session request costs no room.
                    makeTransport: { [environment, agentTap, microphoneTap, mutedSpeechDetection, weak self] in
                        let transport = environment.makeTransport()
                        transport.setAudioTaps(agent: agentTap, microphone: microphoneTap)
                        if mutedSpeechDetection {
                            transport.setMutedSpeechHandler { [weak self] level in self?.heardMutedSpeech(level, from: pending) }
                        }
                        // From the first sound: the agent can speak before the start returns.
                        if let volume = self?.outputVolume, volume != 1 { transport.setOutputVolume(volume) }
                        return transport
                    },
                    tokens: environment.tokens,
                    scheduler: environment.scheduler,
                    onEvent: { [weak self] event in self?.handle(event, from: pending) }
                ),
                registry: pending.registry
            )
            // endSession may have run while the session was being set up.
            // That late session never becomes the conversation's: it is closed
            // before it can keep the microphone or the connection.
            if pending.cancelled {
                try? await started.end()
                throw CancellationError()
            }
            session = started
            sessionStart = pending
            // The volume may have changed while the call was starting.
            started.setOutputVolume(outputVolume)
            pending.published = true
            // Mirror, do not assume: a start without the microphone joins muted.
            micMuted = started.micMuted
            mode = started.mode
            status = started.status
            if started.status == .ended {
                // It ended while connecting.
                endReason = started.endReason
                releasePlatform(pending)
            } else if platformOwner === pending {
                // The audio session is live now; a forced speaker route only applies to a live session.
                environment.applyAudioOutput(audioOutput, callActive: true)
                environment.startAudioMonitoring { [weak self] signal in self?.callAudio(signal, from: pending) }
                showAudioRoutes(environment.currentAudioRoutes())
            }
            return started.sessionId
        } catch {
            releasePlatform(pending)
            if !pending.cancelled { status = .idle }
            throw error
        }
    }

    private func handle(_ event: ConversationEvent, from pending: PendingStart) {
        // A start that was hung up on shows nothing of what it still does.
        if pending.cancelled { return }
        switch event {
        case let event as ConversationEvent.StatusChange:
            // What the call showed of its audio is gone before its end is told.
            if event.status == .ended, pending.published, sessionStart === pending { stopShowingCallAudio() }
            // Before the session is published, an end is a failed start; runStart reports that as idle.
            if pending.published || event.status != .ended {
                status = event.status
                // A call can also end from the other side or the network.
                if event.status == .ended { releasePlatform(pending) }
            }
        case let event as ConversationEvent.Disconnect:
            if pending.published { endReason = event.reason }
        case let event as ConversationEvent.ModeChange:
            mode = event.mode
        case let event as ConversationEvent.UserTranscript:
            upsert(ChatMessage(id: "user-\(event.segmentId)", role: .user, text: event.text, isFinal: event.isFinal))
        case let event as ConversationEvent.AgentResponseDelta:
            upsert(ChatMessage(id: "agent-\(event.segmentId)", role: .agent, text: event.text, isFinal: false))
        case let event as ConversationEvent.AgentResponse:
            upsert(ChatMessage(id: "agent-\(event.segmentId)", role: .agent, text: event.text, isFinal: true))
        default:
            break
        }
        publish(event)
    }

    private func publish(_ event: ConversationEvent) {
        for stream in streams.values { stream.yield(event) }
    }

    private func heardMutedSpeech(_ level: Float, from pending: PendingStart) {
        // Only for the call that is live, and only while it is muted: a report
        // that was on its way when the user unmuted or hung up says nothing.
        // A held call's microphone is off for the agent, whatever the app chose.
        guard !pending.cancelled, sessionStart === pending, liveSession != nil, micMuted, !onHold else { return }
        publish(ConversationEvent.MutedSpeech(level: level))
    }

    // MARK: - The call's audio

    /// What the device tells about the call's audio. Only for the call that is
    /// live and holds the audio: a report on its way when it ended says nothing.
    private func callAudio(_ signal: CallAudioSignal, from pending: PendingStart) {
        guard !pending.cancelled, sessionStart === pending, platformOwner === pending, let live = liveSession else { return }
        switch signal {
        case let .routeChanged(devicesChanged):
            // A headset that came or went: the route that was asked for is chosen again among what is there now.
            if devicesChanged { environment.applyAudioOutput(audioOutput, callActive: true) }
            showAudioRoutes(environment.currentAudioRoutes())
        case .interruptionBegan:
            guard holdOnInterruption else { return }
            setHeld(true, live)
        case .interruptionEnded, .appBecameActive:
            setHeld(false, live)
        }
    }

    private func setHeld(_ held: Bool, _ live: AgentSession) {
        guard onHold != held else { return }
        live.setHeld(held)
        onHold = held
        publish(ConversationEvent.HoldChange(onHold: held))
    }

    private func showAudioRoutes(_ routes: AudioRouteState) {
        audioOutputSelectable = routes.selectable
        guard routes.active != activeAudioOutput || routes.available != availableAudioOutputs else { return }
        activeAudioOutput = routes.active
        availableAudioOutputs = routes.available
        publish(ConversationEvent.AudioOutputChange(activeAudioOutput: routes.active, availableAudioOutputs: routes.available))
    }

    /// The call is ending: it is not held anymore, and it plays nowhere.
    private func stopShowingCallAudio() {
        environment.stopAudioMonitoring()
        if onHold {
            onHold = false
            publish(ConversationEvent.HoldChange(onHold: false))
        }
        showAudioRoutes(.none)
    }

    private func upsert(_ message: ChatMessage) {
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            messages[index] = message
        } else {
            messages.append(message)
        }
    }

    /// Puts the app's audio back, if `owner`'s call still holds it, and frees the call slot.
    private func releasePlatform(_ owner: PendingStart) {
        if platformOwner === owner {
            platformOwner = nil
            environment.callDidEnd()
        }
        // The slot stays claimed while a newer start of this conversation is on its way.
        if starting == nil || starting === owner, liveSession == nil {
            CallSlot.release(slot)
        }
    }

    // MARK: - Ending

    /// Hangs up. Safe to call at any time, also while a call is still starting:
    /// that start stops where it is, before the microphone is captured if it
    /// had not got that far, and fails with `CancellationError`. Its session,
    /// if one was created, is closed. Does nothing when there is no call.
    public func endSession() async throws {
        let pending = starting
        let current = liveSession
        // The call this hangup is for. Read now: by the time the hangup is
        // done, the next call may have taken its place.
        let owner = sessionStart
        if let pending {
            pending.cancelled = true
            pending.task?.cancel()
            status = .ended
        }
        defer { if let owner { releasePlatform(owner) } }
        do {
            try await current?.end()
        } catch {
            // The cancelled start releases what it holds as it finishes; its failure is its caller's to see.
            _ = await pending?.task?.result
            throw error
        }
        _ = await pending?.task?.result
    }

    // MARK: - During a call

    /// After a start without the microphone, the first unmute captures it and
    /// asks for the permission if needed. Does nothing when there is no call.
    public func setMicMuted(_ muted: Bool) async throws {
        guard let current = liveSession else { return }
        if !muted {
            guard await environment.requestMicrophonePermission() else {
                throw FishAgentError(
                    .micPermissionDenied,
                    "The microphone permission is not granted. The user can turn it on in Settings."
                )
            }
        }
        try await current.setMicMuted(muted)
        micMuted = muted
    }

    /// Sends a typed message. The agent answers in text only unless `audio` is true. Does nothing when there is no call.
    public func sendUserMessage(_ text: String, audio: Bool = false) {
        liveSession?.sendUserMessage(text, audio: audio)
    }

    /// Tells the agent the user is active (typing, for one), so silence is not taken for idleness.
    public func sendUserActivity() {
        liveSession?.sendUserActivity()
    }

    /// Stops the agent's current reply.
    public func interrupt() {
        liveSession?.interrupt()
    }

    /// Sets how loud the agent plays, from 0 (silent) to 1 (as its audio
    /// arrives), for the current call and every later one. A value outside
    /// that range is brought into it, and a value that is not a number is
    /// ignored. `outputVolume` has the new value when this returns.
    ///
    /// It is a gain on the agent's audio in this conversation's calls and
    /// nothing else: the phone's volume setting and other apps' audio stay as
    /// they are, and the phone's volume buttons work on top of it.
    public func setOutputVolume(_ volume: Float) {
        guard !volume.isNaN else { return }
        outputVolume = min(max(volume, 0), 1)
        liveSession?.setOutputVolume(outputVolume)
    }

    /// Changes where the agent's voice plays, now and for later calls.
    ///
    /// During a call, a route that is not in `availableAudioOutputs` is not
    /// taken: `audioOutput` and `activeAudioOutput` stay as they are, and
    /// `events()` has a `ConversationEvent.Error` with the code
    /// `deviceChangeFailed`. `auto` is always taken. On tvOS, visionOS and
    /// macOS any route is taken and the system chooses the output.
    ///
    /// Without a call any route is taken, for the next call. A call that
    /// starts with a route the device does not have then, a headset that is
    /// not connected for one, plays where it can and moves to that route when
    /// it comes.
    public func setAudioOutput(_ route: AudioOutputRoute) {
        let inCall = liveSession != nil && activeAudioOutput != nil
        if inCall, audioOutputSelectable, route != .auto, !availableAudioOutputs.contains(route) {
            let choices = availableAudioOutputs.map(\.rawValue).joined(separator: ", ")
            publish(ConversationEvent.Error(error: FishAgentError(
                .deviceChangeFailed,
                "The call cannot play on \(route) right now. It can play on: \(choices)"
            )))
            return
        }
        audioOutput = route
        if platformOwner != nil {
            environment.applyAudioOutput(route, callActive: liveSession != nil)
            if inCall { showAudioRoutes(environment.currentAudioRoutes()) }
        }
    }

    /// Hands the agent's audio to `listener` as PCM, frame by frame, to record
    /// it, draw a waveform from the samples or analyse it. `nil` removes the
    /// listener. It can be set at any time, also before the first call, and
    /// stays for every later call.
    ///
    /// The frames are the agent's voice as it arrives. **The listener runs on
    /// a background queue**, and frames queue up behind a slow one: copy the
    /// samples and return. See `AudioFrameListener` and `AudioFrame`.
    ///
    /// Once this has returned, the listener it replaced is not called again.
    public func setAgentAudioFrameListener(_ listener: AudioFrameListener?) {
        agentTap.setListener(listener)
    }

    /// Hands the microphone's audio to `listener`, like
    /// `setAgentAudioFrameListener(_:)` does for the agent's. The listener is
    /// not called while the microphone is muted, nor during a call started
    /// without the microphone until the first unmute.
    public func setMicrophoneAudioFrameListener(_ listener: AudioFrameListener?) {
        microphoneTap.setListener(listener)
    }

    /// Registers a client tool for the current call and every later one. A
    /// call that is still starting gets it too.
    public func registerClientTool(_ name: String, handler: @escaping ClientToolHandler) {
        tools[name] = handler
        callRegistries.forEach { $0.tools[name] = handler }
    }

    /// Removes a client tool, for the current call and every later one. A name
    /// that is not registered does nothing. A call to the tool that is already
    /// running finishes and sends its result; later calls to that name go to
    /// the fallback tool, or fail as "not registered".
    public func unregisterClientTool(_ name: String) {
        tools[name] = nil
        callRegistries.forEach { $0.tools[name] = nil }
    }

    /// Sets the tool that answers every call to a tool with no handler of its
    /// own, for the current call and every later one. `nil` removes it. See
    /// `SessionOptions.fallbackClientTool`.
    public func registerFallbackClientTool(_ handler: ClientToolHandler?) {
        fallbackTool = handler
        callRegistries.forEach { $0.fallback = handler }
    }

    /// The tools of the call in progress and of a call that is starting.
    private var callRegistries: [ClientToolRegistry] {
        var registries: [ClientToolRegistry] = []
        if liveSession != nil, let sessionStart { registries.append(sessionStart.registry) }
        if let starting, starting !== sessionStart { registries.append(starting.registry) }
        return registries
    }

    /// Every transcript segment of the current or last call, in conversation
    /// order. A snapshot: later segments are not added to it.
    public var transcript: [TranscriptSegment] {
        session?.transcript ?? []
    }
}
