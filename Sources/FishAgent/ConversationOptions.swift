import Foundation

/// Where the agent's voice plays.
///
/// The known routes are static members, and `rawValue` is the name the other
/// SDKs use (`"speaker"`). A route this SDK version does not know is played
/// as `auto`. New routes arrive in minor releases: compare with the members
/// and keep a `default`.
public struct AudioOutputRoute: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    /// A connected Bluetooth or wired headset wins; otherwise the loudspeaker.
    public static let auto = AudioOutputRoute(rawValue: "auto")
    /// The loudspeaker, even with a headset connected.
    public static let speaker = AudioOutputRoute(rawValue: "speaker")
    /// The phone's receiver, held to the ear.
    public static let earpiece = AudioOutputRoute(rawValue: "earpiece")
}

/// What the phone needs around calls, on top of `SessionOptions`.
public struct ConversationOptions: Sendable {
    /// Where the agent's voice plays when a call starts. Change it during a call with `Conversation.setAudioOutput(_:)`.
    public var audioOutput: AudioOutputRoute

    /// Whether the SDK listens for speech into a muted microphone and emits
    /// `ConversationEvent.MutedSpeech`, so that an app can tell its user "you
    /// are muted". Off by default.
    ///
    /// With it on, mute works in another way. The microphone goes on being
    /// captured and sent, and the SDK replaces its audio with silence: nothing
    /// the user says leaves the phone, and the agent receives silence instead
    /// of a muted microphone. The system's microphone indicator stays on while
    /// muted. With it off, mute is the transport's own.
    public var mutedSpeechDetection = false

    public init(audioOutput: AudioOutputRoute = .auto) {
        self.audioOutput = audioOutput
    }
}

/// Using a `Conversation` in a way it does not allow. The known cases are
/// static members; compare with them (`error == .callAlreadyActive`).
public struct ConversationUsageError: Error, LocalizedError, RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Another `Conversation` has a call in progress. Only one call can run in an app at a time.
    public static let callAlreadyActive = ConversationUsageError(rawValue: "call_already_active")

    public var errorDescription: String? {
        self == .callAlreadyActive
            ? "Another Conversation has a call in progress. Only one call can run in an app at a time."
            : rawValue
    }
}
