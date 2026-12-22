import AVFoundation
import Foundation

/// The loudness of one audio stream, for meters and animations. Audio threads
/// write to it, buffer by buffer; the main actor reads it whenever it draws.
///
/// The level is the root mean square of the newest buffer, in [0, 1], the
/// measure the web SDK's `getInputVolume()` and `getOutputVolume()` report.
final class AudioLevelMeter: @unchecked Sendable {
    /// A stream that stops delivering buffers (a muted microphone, an agent
    /// that left) would otherwise keep its last level for ever.
    static let staleAfterNanoseconds: UInt64 = 250_000_000

    private let lock = NSLock()
    private let now: @Sendable () -> UInt64
    private var value: Float = 0
    private var updatedAt: UInt64?

    /// - Parameter now: a clock that never goes back, in nanoseconds.
    init(now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.now = now
    }

    /// 0 when nothing arrived lately.
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        guard let updatedAt, now() &- updatedAt <= AudioLevelMeter.staleAfterNanoseconds else { return 0 }
        return value
    }

    func update(_ buffer: AVAudioPCMBuffer) {
        update(level: AudioLevelMeter.rootMeanSquare(of: buffer))
    }

    func update(level: Float) {
        let at = now()
        lock.lock()
        value = level
        updatedAt = at
        lock.unlock()
    }

    func reset() {
        lock.lock()
        value = 0
        updatedAt = nil
        lock.unlock()
    }

    /// Over every channel, with full scale as 1. A format this does not read counts as silence.
    static func rootMeanSquare(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return 0 }
        // Interleaved formats keep every channel in the first buffer.
        let interleaved = buffer.format.isInterleaved
        let buffers = interleaved ? 1 : channels
        let samplesPerBuffer = interleaved ? frames * channels : frames
        var sum: Double = 0
        if let data = buffer.floatChannelData {
            for index in 0 ..< buffers {
                let samples = UnsafeBufferPointer(start: data[index], count: samplesPerBuffer)
                for sample in samples { sum += Double(sample) * Double(sample) }
            }
        } else if let data = buffer.int16ChannelData {
            for index in 0 ..< buffers {
                let samples = UnsafeBufferPointer(start: data[index], count: samplesPerBuffer)
                for sample in samples {
                    let scaled = Double(sample) / 32768
                    sum += scaled * scaled
                }
            }
        } else if let data = buffer.int32ChannelData {
            for index in 0 ..< buffers {
                let samples = UnsafeBufferPointer(start: data[index], count: samplesPerBuffer)
                for sample in samples {
                    let scaled = Double(sample) / 2_147_483_648
                    sum += scaled * scaled
                }
            }
        } else {
            return 0
        }
        let level = (sum / Double(buffers * samplesPerBuffer)).squareRoot()
        return Float(min(1, max(0, level)))
    }
}
