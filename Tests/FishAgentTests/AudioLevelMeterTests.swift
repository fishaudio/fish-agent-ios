import AVFoundation
@testable import FishAgent
import XCTest

final class AudioLevelMeterTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var nanoseconds: UInt64 = 1_000_000_000
    }

    private func floatBuffer(_ samples: [[Float]], interleaved: Bool = false) -> AVAudioPCMBuffer {
        let channels = samples.count
        let frames = samples[0].count
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: AVAudioChannelCount(channels), interleaved: interleaved)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        if interleaved {
            for frame in 0 ..< frames {
                for channel in 0 ..< channels { buffer.floatChannelData![0][frame * channels + channel] = samples[channel][frame] }
            }
        } else {
            for channel in 0 ..< channels {
                for frame in 0 ..< frames { buffer.floatChannelData![channel][frame] = samples[channel][frame] }
            }
        }
        return buffer
    }

    private func int16Buffer(_ samples: [Int16]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { buffer.int16ChannelData![0][index] = sample }
        return buffer
    }

    func testSilenceIsZero() {
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: floatBuffer([[0, 0, 0, 0]])), 0)
    }

    func testAFullScaleSquareWaveIsOne() {
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: floatBuffer([[1, -1, 1, -1]])), 1, accuracy: 0.0001)
    }

    func testASineWaveIsItsAmplitudeOverRootTwo() {
        let sine = (0 ..< 480).map { Float(0.5 * sin(2 * Double.pi * Double($0) / 48)) }
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: floatBuffer([sine])), 0.5 / Float(2).squareRoot(), accuracy: 0.001)
    }

    func testSixteenBitSamplesAreScaledToFullScale() {
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: int16Buffer([16384, -16384, 16384, -16384])), 0.5, accuracy: 0.0001)
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: int16Buffer([.min, .min])), 1, accuracy: 0.0001)
    }

    func testEveryChannelCounts() {
        // One channel at full scale, one silent: the mean square is a half.
        let expected = Float(0.5).squareRoot()
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: floatBuffer([[1, -1], [0, 0]])), expected, accuracy: 0.0001)
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: floatBuffer([[1, -1], [0, 0]], interleaved: true)), expected, accuracy: 0.0001)
    }

    func testAnEmptyBufferIsZero() {
        let buffer = floatBuffer([[1, 1]])
        buffer.frameLength = 0
        XCTAssertEqual(AudioLevelMeter.rootMeanSquare(of: buffer), 0)
    }

    func testTheLevelIsTheNewestBuffer() {
        let meter = AudioLevelMeter()
        XCTAssertEqual(meter.level, 0)
        meter.update(floatBuffer([[1, -1]]))
        XCTAssertEqual(meter.level, 1, accuracy: 0.0001)
        meter.update(floatBuffer([[0.25, -0.25]]))
        XCTAssertEqual(meter.level, 0.25, accuracy: 0.0001)
    }

    func testAStreamThatStoppedReadsZero() {
        let clock = Clock()
        let meter = AudioLevelMeter(now: { clock.nanoseconds })
        meter.update(level: 0.8)
        clock.nanoseconds += AudioLevelMeter.staleAfterNanoseconds
        XCTAssertEqual(meter.level, 0.8)
        clock.nanoseconds += 1
        XCTAssertEqual(meter.level, 0)
        meter.update(level: 0.3)
        XCTAssertEqual(meter.level, 0.3)
    }

    func testResetReadsZero() {
        let meter = AudioLevelMeter()
        meter.update(level: 0.8)
        meter.reset()
        XCTAssertEqual(meter.level, 0)
    }
}
