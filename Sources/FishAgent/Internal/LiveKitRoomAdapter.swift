import AVFoundation
import Foundation
import LiveKit

/// The real room: LiveKit's Swift SDK behind `RoomAdapter`. It holds no logic
/// of its own, only translation, because nothing here runs in unit tests.
/// LiveKit types must not leave this file.
///
/// One adapter serves one call and is not reused after `disconnect()`.
@MainActor
final class LiveKitRoomAdapter: NSObject, RoomAdapter {
    weak var listener: RoomListener?

    private let room = Room()
    /// LiveKit calls its delegate and stream handlers from its own threads.
    /// Everything goes through this one stream to the main actor, so the
    /// order LiveKit delivered things in is the order the listener sees.
    private let facts: AsyncStream<@MainActor @Sendable (RoomListener) -> Void>
    private let post: AsyncStream<@MainActor @Sendable (RoomListener) -> Void>.Continuation
    private var pump: Task<Void, Never>?
    private var handlerRegistered = false
    private let inputMeter = LevelRenderer()
    private let outputMeter = LevelRenderer()
    /// LiveKit taps the microphone for the whole process, not per room.
    private var inputTapped = false
    /// Read from LiveKit's threads when a track arrives.
    private let outputVolume = OutputVolume()

    override init() {
        (facts, post) = AsyncStream.makeStream()
        super.init()
        room.add(delegate: self)
        pump = Task { @MainActor [weak self, facts] in
            for await fact in facts {
                guard let self, let listener = self.listener else { continue }
                fact(listener)
            }
        }
    }

    deinit {
        // A stream does not end because its continuation goes away. Ending it lets the pump task finish.
        post.finish()
        AudioManager.shared.remove(localAudioRenderer: inputMeter)
    }

    func setAudioTaps(agent: AudioTap, microphone: AudioTap) {
        outputMeter.tap = agent
        inputMeter.tap = microphone
    }

    var inputLevel: Float { inputMeter.meter.level }
    var outputLevel: Float { outputMeter.meter.level }

    var state: RoomState {
        switch room.connectionState {
        case .connecting: return .connecting
        case .connected: return .connected
        case .reconnecting: return .reconnecting
        case .disconnected, .disconnecting: return .disconnected
        @unknown default: return .disconnected
        }
    }

    var remoteParticipantCount: Int { room.remoteParticipants.count }

    func remoteParticipantAttributes() -> [[String: String]] {
        room.remoteParticipants.values.map(\.attributes)
    }

    func connect(url: String, token: String) async throws {
        if !handlerRegistered {
            handlerRegistered = true
            let post = post
            // Weak: the room keeps this handler for as long as it lives, so a
            // strong reference here would keep every call's room alive for good.
            try await room.registerTextStreamHandler(for: WireProtocol.transcriptionTopic) { [weak room] reader, sender in
                let streamId = reader.info.id
                let topic = reader.info.topic
                let attributes = reader.info.attributes
                let fromLocal = sender == room?.localParticipant.identity
                sdkLog.debug("text stream opened on \(topic, privacy: .public), from the local identity: \(fromLocal)")
                post.yield { $0.roomTextStreamDidOpen(streamId: streamId, topic: topic, fromLocalIdentity: fromLocal, attributes: attributes) }
                var aborted = false
                do {
                    for try await chunk in reader {
                        post.yield { $0.roomTextStreamDidReceive(streamId: streamId, text: chunk) }
                    }
                } catch {
                    // Ended abnormally; what arrived is what was spoken.
                    aborted = true
                }
                let wasAborted = aborted
                post.yield { $0.roomTextStreamDidClose(streamId: streamId, aborted: wasAborted) }
            }
        }
        try await room.connect(url: url, token: token)
    }

    func disconnect() async {
        if inputTapped {
            inputTapped = false
            AudioManager.shared.remove(localAudioRenderer: inputMeter)
        }
        inputMeter.stop()
        outputMeter.stop()
        await room.disconnect()
    }

    func setLocalAttributes(_ attributes: [String: String]) async throws {
        try await room.localParticipant.set(attributes: attributes)
    }

    func publishData(_ payload: Data, topic: String) async throws {
        try await room.localParticipant.publish(data: payload, options: DataPublishOptions(topic: topic, reliable: true))
    }

    func setMicrophoneEnabled(_ enabled: Bool) async throws {
        do {
            try await room.localParticipant.setMicrophone(enabled: enabled)
            if enabled, !inputTapped {
                inputTapped = true
                AudioManager.shared.add(localAudioRenderer: inputMeter)
            }
            // A muted microphone may keep delivering what it hears.
            inputMeter.muted = !enabled
        } catch let error as LiveKitError where error.type == .deviceAccessDenied {
            throw FishAgentError(.micPermissionDenied, "The microphone permission is not granted", underlyingError: error)
        }
    }

    func setOutputVolume(_ volume: Float) {
        outputVolume.value = volume
        for participant in room.remoteParticipants.values {
            for publication in participant.audioTracks {
                // WebRTC's gain on the track. Setting it waits for WebRTC's signaling thread.
                (publication.track as? RemoteAudioTrack)?.volume = Double(volume)
            }
        }
    }

    /// LiveKit's reason for a disconnect, as the names the session acts on where one applies.
    fileprivate nonisolated static func reason(for error: LiveKitError?) -> String {
        guard let error else { return "CLIENT_INITIATED" }
        switch error.type {
        case .roomDeleted: return DisconnectReasons.roomDeleted
        default: return String(describing: error.type)
        }
    }
}

extension LiveKitRoomAdapter: RoomDelegate {
    nonisolated func room(_: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        // Reconnects have their own callbacks; this one is only for the first connection.
        if connectionState == .connected, oldConnectionState == .connecting {
            post.yield { $0.roomDidConnect() }
        }
    }

    nonisolated func room(_: Room, didStartReconnectWithMode _: ReconnectMode) {
        post.yield { $0.roomDidStartReconnecting() }
    }

    nonisolated func room(_: Room, didCompleteReconnectWithMode _: ReconnectMode) {
        post.yield { $0.roomDidReconnect() }
    }

    nonisolated func room(_: Room, didDisconnectWithError error: LiveKitError?) {
        let reason = LiveKitRoomAdapter.reason(for: error)
        post.yield { $0.roomDidDisconnect(reason: reason) }
    }

    nonisolated func room(_: Room, participantDidConnect participant: RemoteParticipant) {
        let attributes = participant.attributes
        post.yield { $0.roomParticipantDidConnect(attributes: attributes) }
    }

    nonisolated func room(_: Room, participantDidDisconnect _: RemoteParticipant) {
        post.yield { $0.roomParticipantDidDisconnect() }
    }

    nonisolated func room(_: Room, participant: Participant, didUpdateAttributes attributes: [String: String]) {
        let isLocal = participant is LocalParticipant
        post.yield { $0.roomAttributesDidChange(isLocal: isLocal, attributes: attributes) }
    }

    nonisolated func room(_: Room, participant _: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        guard publication.kind == .audio else { return }
        // A track starts at full volume, also the one a reconnect brings.
        let volume = outputVolume.value
        if volume != 1, let track = publication.track as? RemoteAudioTrack {
            track.volume = Double(volume)
        }
        let isMicrophone = publication.source == .microphone
        // The agent's speech. Background sound it plays comes as another source and is not metered.
        if isMicrophone, let track = publication.track as? RemoteAudioTrack {
            track.add(audioRenderer: outputMeter)
        }
        post.yield { $0.roomDidSubscribeAudioTrack(isMicrophoneSource: isMicrophone) }
    }

    nonisolated func room(_: Room, participant _: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        guard publication.kind == .audio, publication.source == .microphone else { return }
        (publication.track as? RemoteAudioTrack)?.remove(audioRenderer: outputMeter)
        outputMeter.meter.reset()
    }

    nonisolated func room(_: Room, participant _: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType _: EncryptionType) {
        post.yield { $0.roomDidReceiveData(topic: topic, payload: data) }
    }
}

/// One side of the call's audio, on LiveKit's audio threads: it feeds the
/// level meter, and the app's frame listener when there is one.
private final class LevelRenderer: NSObject, AudioRenderer, @unchecked Sendable {
    let meter = AudioLevelMeter()
    // Held while a buffer is handled, so that `muted`, `tap` and `stop()`
    // take effect only between buffers: once one of them has returned, no
    // listener is at work on audio it should not get. Recursive, because a
    // listener may call back into the conversation.
    private let lock = NSRecursiveLock()
    private var isMuted = false
    private var stopped = false
    private var currentTap: AudioTap?

    var muted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isMuted }
        set {
            lock.lock(); isMuted = newValue; lock.unlock()
            if newValue { meter.reset() }
        }
    }

    var tap: AudioTap? {
        get { lock.lock(); defer { lock.unlock() }; return currentTap }
        set { lock.lock(); currentTap = newValue; lock.unlock() }
    }

    /// The call is over. LiveKit may still deliver a buffer or two; they go nowhere.
    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        meter.reset()
    }

    func render(pcmBuffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if isMuted || stopped { return }
        meter.update(pcmBuffer)
        currentTap?.deliver(pcmBuffer)
    }
}

/// The volume for remote audio, shared between the main actor and LiveKit's threads.
private final class OutputVolume: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Float = 1

    var value: Float {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
