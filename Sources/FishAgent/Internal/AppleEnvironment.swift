import AVFoundation
import Foundation
import LiveKit
#if canImport(UIKit)
import UIKit
#endif

/// The real device. LiveKit and AVFoundation types stay in this file and the room adapter.
@MainActor
final class AppleEnvironment: ConversationEnvironment {
    let scheduler: Scheduler = TaskScheduler()

    let tokens = SessionTokenResolver(
        http: URLSessionHTTPClient(),
        now: { Int64((Date().timeIntervalSince1970 * 1000).rounded()) },
        clientTimezone: { TimeZone.current.identifier },
        sdkHeader: "agent-ios/\(FishAgentSDK.version)"
    )

    #if os(iOS) || os(tvOS) || os(visionOS)
    /// The app's audio session as it was before the call, put back when the call ends.
    private var audioBeforeCall: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    #endif
    /// The notifications the current call's audio is watched through.
    private var audioObservers: [NSObjectProtocol] = []

    func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func makeTransport() -> Transport {
        LiveKitTransport(
            room: LiveKitRoomAdapter(),
            scheduler: scheduler,
            now: { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
        )
    }

    // LiveKit configures, activates and deactivates the audio session by
    // itself as the call's audio starts and stops. The SDK does not touch
    // activation: two parties toggling it is what left the microphone silent
    // on a second call in the React Native SDK. It only states a preference.
    func callWillStart() {
        #if os(iOS) || os(tvOS) || os(visionOS)
        // Kept from the first call on if an earlier call's audio was never put back.
        guard audioBeforeCall == nil else { return }
        let session = AVAudioSession.sharedInstance()
        audioBeforeCall = (session.category, session.mode, session.categoryOptions)
        #endif
    }

    // Only an iPhone or iPad has more than one place to choose from.
    // Elsewhere the route is recorded and the system picks the output: tvOS
    // and visionOS have no receiver, and macOS has no AVAudioSession.
    //
    // A route is chosen through the preferred input, since a headset takes
    // the call's output with its microphone, and through the speaker
    // override. The system is left to pick among devices of one type.
    func applyAudioOutput(_ route: AudioOutputRoute, callActive: Bool) {
        #if os(iOS)
        // With the speaker preferred, a headset still takes over; without it, the receiver is the default.
        AudioManager.shared.audioSession.isSpeakerOutputPreferred = route != .earpiece
        guard callActive else { return }
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        func input(_ ports: Set<String>) -> AVAudioSessionPortDescription? {
            inputs.first { ports.contains($0.portType.rawValue) }
        }
        let builtInMic = input([AudioRoutes.builtInMic])
        let bluetooth = input([AudioRoutes.bluetoothHFP])
        let wired = input([AudioRoutes.headsetMic, AudioRoutes.usbAudio])
        let preferred: AVAudioSessionPortDescription?
        switch route {
        case .speaker, .earpiece:
            preferred = builtInMic
        case .bluetooth:
            // A headset that only plays (A2DP) has no input: it takes the output by itself.
            preferred = bluetooth
        case .wiredHeadset:
            // Headphones without a microphone take the output by themselves once nothing else is preferred.
            preferred = wired ?? builtInMic
        default:
            // auto, and a route this version does not know.
            preferred = bluetooth ?? wired
        }
        try? session.setPreferredInput(preferred)
        // "speaker" means the loudspeaker even with a headset connected.
        try? session.overrideOutputAudioPort(route == .speaker ? .speaker : .none)
        #endif
    }

    func currentAudioRoutes() -> AudioRouteState {
        #if os(iOS) || os(tvOS) || os(visionOS)
        let session = AVAudioSession.sharedInstance()
        #if os(iOS)
        let hasReceiver = UIDevice.current.userInterfaceIdiom == .phone
        let selectable = true
        #else
        let hasReceiver = false
        let selectable = false
        #endif
        return AudioRoutes.state(
            outputs: session.currentRoute.outputs.map(\.portType.rawValue),
            inputs: (session.availableInputs ?? []).map(\.portType.rawValue),
            hasReceiver: hasReceiver,
            selectable: selectable
        )
        #else
        return .none
        #endif
    }

    func startAudioMonitoring(_ handler: @escaping @MainActor (CallAudioSignal) -> Void) {
        stopAudioMonitoring()
        #if os(iOS) || os(tvOS) || os(visionOS)
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        audioObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { note in
            guard let signal = Self.interruptionSignal(note.userInfo) else { return }
            MainActor.assumeIsolated { handler(signal) }
        })
        audioObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            let devicesChanged = reason == .newDeviceAvailable || reason == .oldDeviceUnavailable
            MainActor.assumeIsolated { handler(.routeChanged(devicesChanged: devicesChanged)) }
        })
        audioObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { _ in
            MainActor.assumeIsolated { handler(.routeChanged(devicesChanged: true)) }
        })
        audioObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler(.appBecameActive) }
        })
        #endif
    }

    func stopAudioMonitoring() {
        audioObservers.forEach(NotificationCenter.default.removeObserver)
        audioObservers = []
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    /// An interruption's start or end. An iPad's built-in microphone muted by
    /// its closed cover is not an interruption of the call: it goes on with
    /// the microphone silent, as with any muted microphone.
    nonisolated private static func interruptionSignal(_ info: [AnyHashable: Any]?) -> CallAudioSignal? {
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began:
            #if os(iOS) || os(visionOS)
            // AVAudioSessionInterruptionReasonKey, and its value for a built-in
            // microphone that was muted. The constant is deprecated in the
            // 27 SDKs in favour of an API those systems do not have before.
            if info?["AVAudioSessionInterruptionReasonKey"] as? UInt == 2 { return nil }
            #endif
            return .interruptionBegan
        case .ended:
            return .interruptionEnded
        @unknown default:
            return nil
        }
    }
    #endif

    func callDidEnd() {
        // Also when the conversation went away with its call, and never said it stopped watching.
        stopAudioMonitoring()
        #if os(iOS) || os(tvOS) || os(visionOS)
        // LiveKit deactivates the session when the call's audio stops but
        // leaves the call category behind, which would make other audio in the
        // app quieter and ignore the silent switch. The category, mode and
        // options go back to what the app had before the call (the system
        // default, if that is unknown); activation stays LiveKit's.
        let before = audioBeforeCall ?? (.soloAmbient, .default, [])
        audioBeforeCall = nil
        try? AVAudioSession.sharedInstance().setCategory(before.category, mode: before.mode, options: before.options)
        #endif
    }
}
