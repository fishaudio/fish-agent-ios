import AVFoundation
import XCTest
@testable import FishAgent

final class AudioRoutesTests: XCTestCase {
    func testEachOutputPortHasItsRoute() {
        let routes: [String: AudioOutputRoute] = [
            "Speaker": .speaker,
            "Receiver": .earpiece,
            "Headphones": .wiredHeadset,
            "MicrophoneWired": .wiredHeadset,
            "USBAudio": .wiredHeadset,
            "BluetoothHFP": .bluetooth,
            "BluetoothA2DPOutput": .bluetooth,
            "BluetoothLE": .bluetooth,
            "AirPlay": .airPlay,
            "CarAudio": .carAudio,
            "HDMIOutput": .hdmi,
            "LineOut": .lineOut,
            "DisplayPort": .other,
            "Thunderbolt": .other,
            "Virtual": .other,
        ]
        for (port, route) in routes {
            XCTAssertEqual(AudioRoutes.route(forOutputPort: port), route, port)
        }
    }

    func testTheRawValuesAreTheOtherSDKsNames() {
        XCTAssertEqual(AudioOutputRoute.wiredHeadset.rawValue, "wired_headset")
        XCTAssertEqual(AudioOutputRoute.bluetooth.rawValue, "bluetooth")
    }

    func testAPhoneOnItsLoudspeakerCanAlsoUseItsReceiver() {
        let state = AudioRoutes.state(outputs: ["Speaker"], inputs: ["MicrophoneBuiltIn"], hasReceiver: true, selectable: true)
        XCTAssertEqual(state, AudioRouteState(active: .speaker, available: [.speaker, .earpiece], selectable: true))
    }

    func testATabletHasNoReceiverToChoose() {
        let state = AudioRoutes.state(outputs: ["Speaker"], inputs: ["MicrophoneBuiltIn"], hasReceiver: false, selectable: true)
        XCTAssertEqual(state.available, [.speaker])
    }

    func testAHeadsetIsAvailableWhileConnectedInTheOrderAutoPrefers() {
        let state = AudioRoutes.state(
            outputs: ["Headphones"],
            inputs: ["MicrophoneBuiltIn", "MicrophoneWired", "BluetoothHFP"],
            hasReceiver: true,
            selectable: true
        )
        XCTAssertEqual(state.active, .wiredHeadset)
        XCTAssertEqual(state.available, [.bluetooth, .wiredHeadset, .speaker], "no receiver while a wired headset is plugged in")
    }

    func testAHeadsetThatOnlyPlaysIsAvailableWhileItPlays() {
        let state = AudioRoutes.state(outputs: ["BluetoothA2DPOutput"], inputs: ["MicrophoneBuiltIn"], hasReceiver: true, selectable: true)
        XCTAssertEqual(state.active, .bluetooth)
        XCTAssertEqual(state.available, [.bluetooth, .speaker, .earpiece])
    }

    func testAnOutputTheUserChoseElsewhereIsActiveButNotAChoice() {
        let state = AudioRoutes.state(outputs: ["AirPlay"], inputs: ["MicrophoneBuiltIn"], hasReceiver: true, selectable: true)
        XCTAssertEqual(state.active, .airPlay)
        XCTAssertEqual(state.available, [.speaker, .earpiece])
    }

    func testWhereTheSystemChoosesNothingIsAChoice() {
        let state = AudioRoutes.state(outputs: ["HDMIOutput"], inputs: [], hasReceiver: false, selectable: false)
        XCTAssertEqual(state, AudioRouteState(active: .hdmi, available: [], selectable: false))
    }

    func testARouteWithoutOutputsHasNoActiveRoute() {
        let state = AudioRoutes.state(outputs: [], inputs: [], hasReceiver: true, selectable: true)
        XCTAssertNil(state.active)
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    /// The port types are kept as strings: they have to be the system's.
    func testThePortTypesAreTheSystems() {
        XCTAssertEqual(AudioRoutes.builtInSpeaker, AVAudioSession.Port.builtInSpeaker.rawValue)
        XCTAssertEqual(AudioRoutes.builtInReceiver, AVAudioSession.Port.builtInReceiver.rawValue)
        XCTAssertEqual(AudioRoutes.builtInMic, AVAudioSession.Port.builtInMic.rawValue)
        XCTAssertEqual(AudioRoutes.headphones, AVAudioSession.Port.headphones.rawValue)
        XCTAssertEqual(AudioRoutes.headsetMic, AVAudioSession.Port.headsetMic.rawValue)
        XCTAssertEqual(AudioRoutes.usbAudio, AVAudioSession.Port.usbAudio.rawValue)
        XCTAssertEqual(AudioRoutes.bluetoothHFP, AVAudioSession.Port.bluetoothHFP.rawValue)
        XCTAssertEqual(AudioRoutes.bluetoothA2DP, AVAudioSession.Port.bluetoothA2DP.rawValue)
        XCTAssertEqual(AudioRoutes.bluetoothLE, AVAudioSession.Port.bluetoothLE.rawValue)
        XCTAssertEqual(AudioRoutes.airPlay, AVAudioSession.Port.airPlay.rawValue)
        XCTAssertEqual(AudioRoutes.carAudio, AVAudioSession.Port.carAudio.rawValue)
        XCTAssertEqual(AudioRoutes.hdmi, AVAudioSession.Port.HDMI.rawValue)
        XCTAssertEqual(AudioRoutes.lineOut, AVAudioSession.Port.lineOut.rawValue)
    }
    #endif

    #if os(iOS) || os(visionOS)
    /// AppleEnvironment reads the interruption's reason by these names, not the deprecated constants.
    @available(iOS, deprecated: 27.0)
    @available(visionOS, deprecated: 27.0)
    func testTheInterruptionReasonIsReadByTheSystemsNames() {
        XCTAssertEqual(AVAudioSessionInterruptionReasonKey, "AVAudioSessionInterruptionReasonKey")
        XCTAssertEqual(AVAudioSession.InterruptionReason.builtInMicMuted.rawValue, 2)
    }
    #endif
}
