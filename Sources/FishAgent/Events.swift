import Foundation

// What happens in a conversation, and the values that describe it.
//
// Sets that will get new members are not enums. An enum's new case breaks
// every `switch` in an app that listed the cases, so `EndReason`,
// `ToolCallSource` and the events are shaped to make an app write a `default`
// from the start. `ConversationStatus`, `AgentMode` and `MessageRole` are
// enums: they are closed sets, and no minor release adds a case to them.

/// Where a conversation is in its life. `idle` is before the first call and after a failed start.
///
/// A closed set: no case is added in a minor release.
public enum ConversationStatus: String, Sendable, CaseIterable {
    case idle
    case connecting
    case connected
    /// The network dropped and the connection is being restored. Nothing flows until it is back.
    case reconnecting
    case ended
}

/// What the agent is doing.
///
/// A closed set: no case is added in a minor release.
public enum AgentMode: String, Sendable, CaseIterable {
    case listening
    case thinking
    case speaking
}

/// Who said something.
///
/// A closed set: no case is added in a minor release.
public enum MessageRole: String, Sendable, CaseIterable {
    case user
    case agent
}

/// Why the call ended. `connectionLost` is worked out by the SDK (the
/// connection could not be restored, the agent never joined, or the call
/// dropped before the runtime could say why). Every other value is the
/// runtime's own reason, the same one the session record on your backend shows.
///
/// The known reasons are static members, and `rawValue` is the text the API
/// and the other SDKs use (`"user_hangup"`). New reasons arrive in minor
/// releases: compare with the members and keep a `default`.
public struct EndReason: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let userHangup = EndReason(rawValue: "user_hangup")
    public static let agentHangup = EndReason(rawValue: "agent_hangup")
    public static let conversationTimeout = EndReason(rawValue: "conversation_timeout")
    public static let escalated = EndReason(rawValue: "escalated")
    /// The agent's custom LLM endpoint failed repeatedly and the runtime closed the session.
    public static let llmEndpointFailure = EndReason(rawValue: "llm_endpoint_failure")
    /// The runtime itself failed and closed the session.
    public static let internalError = EndReason(rawValue: "internal_error")
    public static let connectionLost = EndReason(rawValue: "connection_lost")

    /// The reasons a runtime can announce. `connection_lost` is never
    /// announced, and a reason this SDK does not know is not taken over.
    private static let announcedReasons: Set<EndReason> = [
        .userHangup, .agentHangup, .conversationTimeout, .escalated, .llmEndpointFailure, .internalError,
    ]

    static func announced(_ value: String?) -> EndReason? {
        guard let value else { return nil }
        let reason = EndReason(rawValue: value)
        return announcedReasons.contains(reason) ? reason : nil
    }
}

/// Where a tool call runs. The known values are static members; a runtime
/// newer than this SDK may send others, which are passed through.
public struct ToolCallSource: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    /// A tool the app registered with this SDK.
    public static let client = ToolCallSource(rawValue: "client")
    public static let webhook = ToolCallSource(rawValue: "webhook")
    public static let mcp = ToolCallSource(rawValue: "mcp")
    public static let builtin = ToolCallSource(rawValue: "builtin")
    /// A call the agent handed to a background task.
    public static let background = ToolCallSource(rawValue: "background")
    /// A call the runtime could not resolve; it is reported as a failure.
    public static let unknown = ToolCallSource(rawValue: "unknown")
}

/// One transcript segment. `text` is the whole segment so far and is refined in place.
public struct TranscriptSegment: Sendable, Hashable {
    public let segmentId: String
    public let role: MessageRole
    public let text: String
    public let isFinal: Bool
}

/// One entry of a chat log. Streaming entries are refined in place under the same `id`.
public struct ChatMessage: Sendable, Hashable, Identifiable {
    /// Stable for one segment.
    public let id: String
    public let role: MessageRole
    public let text: String
    /// False while the segment is still streaming.
    public let isFinal: Bool
}

/// Something that happened in a conversation. State (status, mode, mute) is
/// better read from the conversation's published properties.
///
/// Each kind of event is a subclass, nested here. Match on the ones you want
/// and keep a `default`: new kinds arrive in minor releases, and an event can
/// gain a property.
///
/// ```swift
/// for await event in conversation.events() {
///     switch event {
///     case let event as ConversationEvent.Message:
///         print(event.role, event.text)
///     case let event as ConversationEvent.Error:
///         print(event.error)
///     default:
///         break
///     }
/// }
/// ```
///
/// Events are made by the SDK only.
public class ConversationEvent: @unchecked Sendable, CustomStringConvertible {
    init() {}

    /// The event's name and what it carries, for logs.
    public var description: String {
        let fields = Mirror(reflecting: self).children.map { "\($0.label ?? "_"): \($0.value)" }
        return "\(type(of: self))(\(fields.joined(separator: ", ")))"
    }
}

public extension ConversationEvent {
    /// The call is connected. The agent may still be joining.
    final class Connect: ConversationEvent, @unchecked Sendable {
        public let sessionId: String

        init(sessionId: String) {
            self.sessionId = sessionId
        }
    }

    /// The call ended.
    final class Disconnect: ConversationEvent, @unchecked Sendable {
        public let reason: EndReason

        init(reason: EndReason) {
            self.reason = reason
        }
    }

    final class StatusChange: ConversationEvent, @unchecked Sendable {
        public let status: ConversationStatus

        init(status: ConversationStatus) {
            self.status = status
        }
    }

    final class ModeChange: ConversationEvent, @unchecked Sendable {
        public let mode: AgentMode

        init(mode: AgentMode) {
            self.mode = mode
        }
    }

    /// The user's speech as recognized so far. Updates for one `segmentId` replace each other.
    final class UserTranscript: ConversationEvent, @unchecked Sendable {
        public let segmentId: String
        public let text: String
        public let isFinal: Bool

        init(segmentId: String, text: String, isFinal: Bool) {
            self.segmentId = segmentId
            self.text = text
            self.isFinal = isFinal
        }
    }

    /// A piece of the agent's reply. `text` is the segment so far, `delta` what this update added.
    final class AgentResponseDelta: ConversationEvent, @unchecked Sendable {
        public let segmentId: String
        public let delta: String
        public let text: String

        init(segmentId: String, delta: String, text: String) {
            self.segmentId = segmentId
            self.delta = delta
            self.text = text
        }
    }

    /// The agent finished a reply. If it was interrupted, `text` is what was spoken.
    final class AgentResponse: ConversationEvent, @unchecked Sendable {
        public let segmentId: String
        public let text: String

        init(segmentId: String, text: String) {
            self.segmentId = segmentId
            self.text = text
        }
    }

    /// A finished message from either side, in conversation order. Enough for a chat log.
    final class Message: ConversationEvent, @unchecked Sendable {
        public let role: MessageRole
        public let text: String

        init(role: MessageRole, text: String) {
            self.role = role
            self.text = text
        }
    }

    /// The agent started a tool call. `callId` pairs it with one
    /// `ToolCallCompleted` or `ToolCallFailed`. `input` is the arguments as a
    /// JSON string; parse it only when `inputTruncated` is false.
    final class ToolCallStarted: ConversationEvent, @unchecked Sendable {
        public let callId: String
        public let toolName: String
        public let source: ToolCallSource
        public let input: String
        public let inputTruncated: Bool

        init(callId: String, toolName: String, source: ToolCallSource, input: String, inputTruncated: Bool) {
            self.callId = callId
            self.toolName = toolName
            self.source = source
            self.input = input
            self.inputTruncated = inputTruncated
        }
    }

    /// `output` is the result as a JSON string; parse it only when `outputTruncated` is false.
    final class ToolCallCompleted: ConversationEvent, @unchecked Sendable {
        public let callId: String
        public let toolName: String
        public let source: ToolCallSource
        public let output: String
        public let outputTruncated: Bool

        init(callId: String, toolName: String, source: ToolCallSource, output: String, outputTruncated: Bool) {
            self.callId = callId
            self.toolName = toolName
            self.source = source
            self.output = output
            self.outputTruncated = outputTruncated
        }
    }

    /// `httpStatus` is set when the tool's endpoint answered with a failing status.
    final class ToolCallFailed: ConversationEvent, @unchecked Sendable {
        public let callId: String
        public let toolName: String
        public let source: ToolCallSource
        public let error: String
        public let httpStatus: Int?

        init(callId: String, toolName: String, source: ToolCallSource, error: String, httpStatus: Int?) {
            self.callId = callId
            self.toolName = toolName
            self.source = source
            self.error = error
            self.httpStatus = httpStatus
        }
    }

    /// Where the agent's voice plays, or where it can, changed: a headset was
    /// connected or removed, for one. One event for each change of either,
    /// with both values. See `Conversation.activeAudioOutput` and
    /// `Conversation.availableAudioOutputs`.
    final class AudioOutputChange: ConversationEvent, @unchecked Sendable {
        public let activeAudioOutput: AudioOutputRoute?
        public let availableAudioOutputs: [AudioOutputRoute]

        init(activeAudioOutput: AudioOutputRoute?, availableAudioOutputs: [AudioOutputRoute]) {
            self.activeAudioOutput = activeAudioOutput
            self.availableAudioOutputs = availableAudioOutputs
        }
    }

    /// A hold started or ended. See `ConversationOptions.holdOnInterruption`.
    final class HoldChange: ConversationEvent, @unchecked Sendable {
        public let onHold: Bool

        init(onHold: Bool) {
            self.onHold = onHold
        }
    }

    /// The user spoke while the microphone was muted. Emitted only with
    /// `ConversationOptions.mutedSpeechDetection` on, and at most once every
    /// 3 seconds. `level` is how loud the speech was, on the scale of
    /// `Conversation.inputLevel`.
    final class MutedSpeech: ConversationEvent, @unchecked Sendable {
        public let level: Float

        init(level: Float) {
            self.level = level
        }
    }

    /// Something failed. It does not by itself mean the call ended; `Disconnect` says that.
    final class Error: ConversationEvent, @unchecked Sendable {
        public let error: FishAgentError

        init(error: FishAgentError) {
            self.error = error
        }
    }
}
