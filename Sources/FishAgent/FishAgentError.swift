import Foundation

/// Every failure the SDK reports, thrown from calls or delivered as `ConversationEvent.Error`.
public struct FishAgentError: Error, LocalizedError, Sendable {
    /// What went wrong. The known codes are static members, and `rawValue` is
    /// the code the Web and React Native SDKs and the documentation use
    /// (`"mic_permission_denied"`).
    ///
    /// New codes arrive in minor releases: compare with the members and keep a `default`.
    public struct Code: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public var description: String { rawValue }

        /// The session request failed: no response, or a status this SDK has no narrower code for.
        public static let sessionRequestFailed = Code(rawValue: "session_request_failed")
        /// The agent does not accept sessions without an API key.
        public static let agentNotPublic = Code(rawValue: "agent_not_public")
        /// The agent restricts origins and the request's origin is not on its list.
        public static let originForbidden = Code(rawValue: "origin_forbidden")
        /// The agent owner's account has no Agent credit left (HTTP 402).
        public static let insufficientCredit = Code(rawValue: "insufficient_credit")
        /// The session uses a transport this SDK version does not support. Upgrade the SDK.
        public static let unsupportedTransport = Code(rawValue: "unsupported_transport")
        /// The microphone permission is not granted.
        public static let micPermissionDenied = Code(rawValue: "mic_permission_denied")
        /// A route asked for during a call is not one the call can play on right now. See ``Conversation/setAudioOutput(_:)``.
        public static let deviceChangeFailed = Code(rawValue: "device_change_failed")
        /// The realtime connection could not be set up, or a message could not be sent.
        public static let connectionFailed = Code(rawValue: "connection_failed")
        /// The session token's join deadline has passed. Request a new one.
        public static let sessionExpired = Code(rawValue: "session_expired")
        /// A client tool failed, is not registered, or its result could not be sent.
        public static let toolFailed = Code(rawValue: "tool_failed")
        /// A client tool did not return in time.
        public static let toolTimeout = Code(rawValue: "tool_timeout")
        /// An upstream model or speech provider failed during the session.
        public static let providerError = Code(rawValue: "provider_error")
        /// The agent runtime hit an internal error.
        public static let internalError = Code(rawValue: "internal_error")
    }

    /// Pipeline stage a `providerError` or `internalError` came from. The
    /// known stages are static members; keep a `default` when comparing.
    public struct Stage: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public var description: String { rawValue }

        public static let llm = Stage(rawValue: "llm")
        public static let stt = Stage(rawValue: "stt")
        public static let tts = Stage(rawValue: "tts")
        public static let runtime = Stage(rawValue: "runtime")

        /// The stage the runtime named, when this SDK knows it. One it does not know is dropped.
        static func known(_ value: String?) -> Stage? {
            guard let value else { return nil }
            let stage = Stage(rawValue: value)
            return [Stage.llm, .stt, .tts, .runtime].contains(stage) ? stage : nil
        }
    }

    public let code: Code
    public let message: String
    /// HTTP status of the failing session request, when the error came from there.
    public let statusCode: Int?
    /// Which stage failed, when the runtime said. Only on provider and internal errors.
    public let stage: Stage?
    /// Only on provider and internal errors. `true`: the runtime is still going
    /// to answer this turn by itself, so a light hint is enough. `false`: the
    /// turn is lost. `nil`: the runtime did not say. Never means the session ended.
    public let recovered: Bool?
    /// The error underneath, when there is one.
    public let underlyingError: (any Error)?

    init(
        _ code: Code,
        _ message: String,
        statusCode: Int? = nil,
        stage: Stage? = nil,
        recovered: Bool? = nil,
        underlyingError: (any Error)? = nil
    ) {
        self.code = code
        self.message = message
        self.statusCode = statusCode
        self.stage = stage
        self.recovered = recovered
        self.underlyingError = underlyingError
    }

    public var errorDescription: String? { message }
}
