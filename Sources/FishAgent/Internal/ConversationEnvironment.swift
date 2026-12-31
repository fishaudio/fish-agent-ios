import Foundation

/// Everything `Conversation` needs from the device. Tests replace it; the app
/// gets `AppleEnvironment`.
@MainActor
protocol ConversationEnvironment: AnyObject, Sendable {
    var scheduler: Scheduler { get }
    var tokens: SessionTokenResolver { get }

    /// Whether the app may use the microphone, asking the user first if they have not been asked yet.
    func requestMicrophonePermission() async -> Bool
    /// A fresh transport for one call.
    func makeTransport() -> Transport
    /// A call is about to start and will take over the app's audio. Called once per call, before any routing.
    func callWillStart()
    /// Routes call audio. `callActive` says whether a call is running right now.
    func applyAudioOutput(_ route: AudioOutputRoute, callActive: Bool)
    /// The call is over and its room is gone: put the app's audio back the way it was.
    func callDidEnd()
    /// Where call audio plays now, and where it can. `.none` where the device does not tell.
    func currentAudioRoutes() -> AudioRouteState
    /// Starts telling `handler` what happens to the call's audio, until `stopAudioMonitoring`. A second start replaces the first.
    func startAudioMonitoring(_ handler: @escaping @MainActor (CallAudioSignal) -> Void)
    func stopAudioMonitoring()
}

/// One call per process. The audio session is process-wide: two calls at once
/// would reset each other's audio.
@MainActor
enum CallSlot {
    /// What holds the slot. One per conversation, alive for as long as the
    /// conversation or its call is.
    final class Claim: Sendable {}

    private static var owner: Claim?

    /// True when `candidate` holds the slot afterwards (it was free, or already theirs).
    static func claim(_ candidate: Claim) -> Bool {
        if owner == nil || owner === candidate {
            owner = candidate
            return true
        }
        return false
    }

    static func release(_ candidate: Claim) {
        if owner === candidate { owner = nil }
    }

    /// For tests: the slot is process-wide and would otherwise leak from one test into the next.
    static func clearForTests() { owner = nil }
}
