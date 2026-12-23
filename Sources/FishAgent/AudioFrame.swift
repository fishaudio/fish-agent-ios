import Foundation

/// A short piece of one side of a call's audio, 10 ms as a rule.
///
/// It is valid only until the listener returns: the memory is used again for
/// the audio that follows. Copy what you need (`data` makes a copy) and do
/// not keep the frame or `samples`.
public struct AudioFrame {
    /// 16-bit signed PCM, with the channels interleaved. Valid only until the listener returns.
    public let samples: UnsafeBufferPointer<Int16>
    public let sampleRate: Int
    public let channelCount: Int

    /// The number of samples per channel.
    public var sampleCount: Int { channelCount > 0 ? samples.count / channelCount : 0 }

    /// A copy of `samples`, in the byte order of the device (little-endian on every Apple device).
    public var data: Data { Data(buffer: samples) }

    init(samples: UnsafeBufferPointer<Int16>, sampleRate: Int, channelCount: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// Receives one side of a call's audio, frame by frame.
///
/// It runs on a background queue of the SDK's, about 100 times a second and
/// one frame at a time. Frames queue up behind a slow listener: copy the
/// samples and return; do the work on a thread of your own.
public typealias AudioFrameListener = @Sendable (AudioFrame) -> Void
