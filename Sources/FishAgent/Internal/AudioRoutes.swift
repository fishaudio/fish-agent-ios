import Foundation

/// Where a call's audio plays, and where it can.
struct AudioRouteState: Equatable, Sendable {
    /// The route the call plays on. `nil` when it is not known.
    var active: AudioOutputRoute?
    /// The routes `setAudioOutput` takes now, besides `auto`, in the order `auto` prefers them.
    var available: [AudioOutputRoute]
    /// Whether the SDK moves the call between routes on this device. When it
    /// does not, any route is taken and the system chooses where audio plays.
    var selectable: Bool

    static let none = AudioRouteState(active: nil, available: [], selectable: false)
}

/// What the device tells about a call's audio while the call runs.
enum CallAudioSignal: Equatable, Sendable {
    /// The route changed. `devicesChanged`: a device was connected or removed,
    /// so the route that was asked for is applied again.
    case routeChanged(devicesChanged: Bool)
    /// Something else took the audio: a phone call, Siri, an alarm, another app.
    case interruptionBegan
    case interruptionEnded
    /// The app came to the foreground. An interruption whose end was never told is over by then.
    case appBecameActive
}

/// Port types to routes. The port types are `AVAudioSession.Port` raw values,
/// kept as strings so that this runs, and is tested, where `AVAudioSession`
/// does not exist.
enum AudioRoutes {
    static let builtInSpeaker = "Speaker"
    static let builtInReceiver = "Receiver"
    static let builtInMic = "MicrophoneBuiltIn"
    static let headphones = "Headphones"
    static let headsetMic = "MicrophoneWired"
    static let usbAudio = "USBAudio"
    static let bluetoothHFP = "BluetoothHFP"
    static let bluetoothA2DP = "BluetoothA2DPOutput"
    static let bluetoothLE = "BluetoothLE"
    static let airPlay = "AirPlay"
    static let carAudio = "CarAudio"
    static let hdmi = "HDMIOutput"
    static let lineOut = "LineOut"

    static let wiredPorts: Set<String> = [headphones, headsetMic, usbAudio]
    static let bluetoothPorts: Set<String> = [bluetoothHFP, bluetoothA2DP, bluetoothLE]

    /// The route an output port belongs to.
    static func route(forOutputPort port: String) -> AudioOutputRoute {
        switch port {
        case builtInSpeaker: return .speaker
        case builtInReceiver: return .earpiece
        case _ where wiredPorts.contains(port): return .wiredHeadset
        case _ where bluetoothPorts.contains(port): return .bluetooth
        case airPlay: return .airPlay
        case carAudio: return .carAudio
        case hdmi: return .hdmi
        case lineOut: return .lineOut
        default: return .other
        }
    }

    /// - Parameters:
    ///   - outputs: the current route's output ports, the first one first.
    ///   - inputs: the input ports that can be chosen. A headset with a
    ///     microphone is one of them while it is connected, also when the
    ///     call plays somewhere else.
    ///   - hasReceiver: the device is a phone.
    ///   - selectable: the SDK moves the call between routes on this device.
    static func state(outputs: [String], inputs: [String], hasReceiver: Bool, selectable: Bool) -> AudioRouteState {
        let active = outputs.first.map(route(forOutputPort:))
        guard selectable else { return AudioRouteState(active: active, available: [], selectable: false) }
        let ports = Set(outputs).union(inputs)
        let bluetooth = !ports.isDisjoint(with: bluetoothPorts)
        let wired = !ports.isDisjoint(with: wiredPorts)
        var available: [AudioOutputRoute] = []
        if bluetooth { available.append(.bluetooth) }
        if wired { available.append(.wiredHeadset) }
        available.append(.speaker)
        // A call plays on a wired headset that is plugged in, as a phone call does.
        if hasReceiver, !wired { available.append(.earpiece) }
        return AudioRouteState(active: active, available: available, selectable: true)
    }
}
