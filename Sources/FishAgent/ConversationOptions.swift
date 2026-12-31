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

    /// A connected Bluetooth headset, otherwise a wired one, otherwise the
    /// loudspeaker. Connecting or removing a headset during a call moves the call.
    public static let auto = AudioOutputRoute(rawValue: "auto")
    /// The loudspeaker, even with a headset connected.
    public static let speaker = AudioOutputRoute(rawValue: "speaker")
    /// The phone's receiver, held to the ear.
    public static let earpiece = AudioOutputRoute(rawValue: "earpiece")
    /// A headset on a cable, or by USB.
    public static let wiredHeadset = AudioOutputRoute(rawValue: "wired_headset")
    /// A Bluetooth headset, hearing aid or speaker. A route is a type of
    /// place, not one device: with two connected, the system chooses.
    public static let bluetooth = AudioOutputRoute(rawValue: "bluetooth")

    // Where audio can play that the SDK cannot send it to. They appear in
    // `Conversation.activeAudioOutput` only, never in `availableAudioOutputs`,
    // and `setAudioOutput(_:)` does not take them during a call.

    /// An AirPlay device. The user picks one in Control Center.
    public static let airPlay = AudioOutputRoute(rawValue: "airplay")
    /// A car's audio system, over CarPlay.
    public static let carAudio = AudioOutputRoute(rawValue: "car_audio")
    /// A display or receiver over HDMI, as on an Apple TV.
    public static let hdmi = AudioOutputRoute(rawValue: "hdmi")
    /// A line-level output, a dock connector's for one.
    public static let lineOut = AudioOutputRoute(rawValue: "line_out")
    /// Any other output, DisplayPort or Thunderbolt audio for one.
    public static let other = AudioOutputRoute(rawValue: "other")
}

/// What the device needs around calls, on top of `SessionOptions`.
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

    /// Whether a call is held while the system gives the audio to something
    /// else for a while: an incoming phone call, Siri, an alarm, another app
    /// that starts playing. On by default.
    ///
    /// While held, the microphone is muted for the agent, the agent is
    /// silent, and what it was saying is interrupted; the connection is kept.
    /// The call resumes by itself when the interruption ends, or when the app
    /// comes back to the foreground. `Conversation.onHold` is the state, and
    /// `ConversationEvent.HoldChange` reports each start and end. Off, a call
    /// takes no notice of interruptions, as before 1.2.0.
    public var holdOnInterruption = true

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
