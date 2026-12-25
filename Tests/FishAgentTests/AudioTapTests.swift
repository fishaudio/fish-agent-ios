import AVFoundation
@testable import FishAgent
import XCTest

final class AudioTapTests: XCTestCase {
    private final class Collected: @unchecked Sendable {
        var frames: [(samples: [Int16], sampleRate: Int, channelCount: Int, sampleCount: Int)] = []
        var data: [Data] = []
    }

    private func floatBuffer(_ samples: [[Float]], interleaved: Bool = false, sampleRate: Double = 48000) -> AVAudioPCMBuffer {
        let channels = samples.count
        let frames = samples[0].count
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: interleaved)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1)))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0 ..< channels {
            for frame in 0 ..< frames {
                if interleaved {
                    buffer.floatChannelData![0][frame * channels + channel] = samples[channel][frame]
                } else {
                    buffer.floatChannelData![channel][frame] = samples[channel][frame]
                }
            }
        }
        return buffer
    }

    private func int16Buffer(_ samples: [Int16]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { buffer.int16ChannelData![0][index] = sample }
        return buffer
    }

    private func converted(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        var out: [Int16] = []
        let count = AudioTap.interleavedInt16(from: buffer, into: &out)
        return Array(out[0 ..< count])
    }

    private func collecting(_ tap: AudioTap) -> Collected {
        let collected = Collected()
        tap.setListener { frame in
            collected.frames.append((Array(frame.samples), frame.sampleRate, frame.channelCount, frame.sampleCount))
            collected.data.append(frame.data)
        }
        return collected
    }

    func testFloatSamplesBecome16BitWithFullScaleAtOne() {
        XCTAssertEqual(converted(floatBuffer([[0, 0.5, -0.5, 0.25]])), [0, 16384, -16384, 8192])
    }

    func testSamplesOutOfRangeAreClippedAndNotANumberIsSilence() {
        XCTAssertEqual(converted(floatBuffer([[1, -1, 3, -3, .nan, .infinity]])), [32767, -32768, 32767, -32768, 0, 32767])
    }

    func testChannelsAreInterleavedWhateverTheBufferLayout() {
        let left: [Float] = [0.5, 0.25]
        let right: [Float] = [-0.5, -0.25]
        let expected: [Int16] = [16384, -16384, 8192, -8192]
        XCTAssertEqual(converted(floatBuffer([left, right])), expected)
        XCTAssertEqual(converted(floatBuffer([left, right], interleaved: true)), expected)
    }

    func test16BitSamplesPassThrough() {
        XCTAssertEqual(converted(int16Buffer([0, 1, -1, 32767, -32768])), [0, 1, -1, 32767, -32768])
    }

    func testAnEmptyBufferIsNothing() {
        var out: [Int16] = [7]
        XCTAssertEqual(AudioTap.interleavedInt16(from: floatBuffer([[]]), into: &out), 0)
    }

    func testAShorterBufferAfterALongerOneCarriesOnlyItsOwnSamples() {
        let tap = AudioTap()
        let collected = collecting(tap)
        tap.deliver(floatBuffer([[0.5, 0.5, 0.5, 0.5]]))
        tap.deliver(floatBuffer([[0.25, 0.25]]))
        XCTAssertEqual(collected.frames.map(\.samples), [[16384, 16384, 16384, 16384], [8192, 8192]])
    }

    func testAFrameSaysHowToReadIt() {
        let tap = AudioTap()
        let collected = collecting(tap)
        tap.deliver(floatBuffer([[0.5, 0.25, 0], [-0.5, -0.25, 0]], sampleRate: 24000))
        XCTAssertEqual(collected.frames.count, 1)
        XCTAssertEqual(collected.frames[0].sampleRate, 24000)
        XCTAssertEqual(collected.frames[0].channelCount, 2)
        XCTAssertEqual(collected.frames[0].sampleCount, 3)
        XCTAssertEqual(collected.frames[0].samples.count, 6)
        XCTAssertEqual(collected.data[0].count, 12, "two bytes a sample")
        XCTAssertEqual(collected.data[0].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }, collected.frames[0].samples)
    }

    func testWithoutAListenerNothingHappensAndARemovedListenerIsNotCalledAgain() {
        let tap = AudioTap()
        tap.deliver(floatBuffer([[0.5]]))
        let collected = collecting(tap)
        tap.deliver(floatBuffer([[0.5]]))
        tap.setListener(nil)
        tap.deliver(floatBuffer([[0.5]]))
        XCTAssertEqual(collected.frames.count, 1)
    }

    func testAListenerCanRemoveItselfFromInsideItsCallback() {
        let tap = AudioTap()
        let calls = Collected()
        tap.setListener { [weak tap] frame in
            calls.frames.append((Array(frame.samples), frame.sampleRate, frame.channelCount, frame.sampleCount))
            tap?.setListener(nil)
        }
        tap.deliver(floatBuffer([[0.5]]))
        tap.deliver(floatBuffer([[0.5]]))
        XCTAssertEqual(calls.frames.count, 1)
    }

    func testReplacingTheListenerWaitsForTheOneAtWork() {
        let tap = AudioTap()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let order = Collected()
        let lock = NSLock()
        func note(_ value: Int16) { lock.lock(); order.frames.append(([value], 0, 0, 0)); lock.unlock() }
        tap.setListener { _ in
            entered.signal()
            release.wait()
            note(1)
        }
        let buffer = floatBuffer([[0.5]])
        let audio = Thread { tap.deliver(buffer) }
        audio.start()
        entered.wait()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { release.signal() }
        tap.setListener(nil)
        note(2)
        XCTAssertEqual(order.frames.map(\.samples), [[1], [2]], "the setter returned after the listener had")
    }
}
