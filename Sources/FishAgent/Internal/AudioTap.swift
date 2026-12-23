import AVFoundation
import Foundation

/// One side of a call's audio on its way to the app's listener. The
/// conversation owns it and changes the listener; LiveKit's renderer queues deliver to it.
/// It outlives calls, so a listener set once serves every later call.
final class AudioTap: @unchecked Sendable {
    // Recursive: a listener may replace or remove itself from inside its callback.
    private let lock = NSRecursiveLock()
    private var listener: AudioFrameListener?
    /// Reused from buffer to buffer, so that delivering allocates nothing once it has its size.
    private var scratch: [Int16] = []

    /// Returns once the listener it replaces is no longer running: called
    /// while that one is at work on another thread, it waits.
    func setListener(_ listener: AudioFrameListener?) {
        lock.lock()
        self.listener = listener
        lock.unlock()
    }

    /// Hands the buffer to the listener, if there is one. Without one, the audio is not touched.
    func deliver(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let listener else { return }
        let sampleCount = AudioTap.interleavedInt16(from: buffer, into: &scratch)
        guard sampleCount > 0 else { return }
        scratch.withUnsafeBufferPointer { all in
            listener(
                AudioFrame(
                    samples: UnsafeBufferPointer(rebasing: all[0 ..< sampleCount]),
                    sampleRate: Int(buffer.format.sampleRate),
                    channelCount: Int(buffer.format.channelCount)
                )
            )
        }
    }

    /// Writes the buffer as 16-bit samples with the channels interleaved, and
    /// returns how many samples that is (frames times channels). 0 for an
    /// empty buffer and for a format this does not read. `out` only grows.
    static func interleavedInt16(from buffer: AVAudioPCMBuffer, into out: inout [Int16]) -> Int {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return 0 }
        let count = frames * channels
        if out.count < count { out = [Int16](repeating: 0, count: count) }
        // Interleaved formats keep every channel in the first buffer.
        let interleaved = buffer.format.isInterleaved
        func source<T>(_ data: UnsafePointer<UnsafeMutablePointer<T>>, _ frame: Int, _ channel: Int) -> T {
            interleaved ? data[0][frame * channels + channel] : data[channel][frame]
        }
        if let data = buffer.floatChannelData {
            for frame in 0 ..< frames {
                for channel in 0 ..< channels {
                    let sample = source(data, frame, channel)
                    // Full scale is 1. Out of range, and not-a-number, must not trap.
                    let scaled = (sample.isNaN ? 0 : sample) * 32768
                    out[frame * channels + channel] = Int16(max(-32768, min(32767, scaled.rounded())))
                }
            }
        } else if let data = buffer.int16ChannelData {
            for frame in 0 ..< frames {
                for channel in 0 ..< channels { out[frame * channels + channel] = source(data, frame, channel) }
            }
        } else if let data = buffer.int32ChannelData {
            for frame in 0 ..< frames {
                for channel in 0 ..< channels { out[frame * channels + channel] = Int16(truncatingIfNeeded: source(data, frame, channel) >> 16) }
            }
        } else {
            return 0
        }
        return count
    }
}
