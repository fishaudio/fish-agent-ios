import Foundation

/// An ear for whoever speaks into a muted microphone: it is told about every
/// captured buffer and says when the muted ones add up to speech.
///
/// Speech is a few buffers in a row louder than a fixed level, and is reported
/// at most once in an interval, so a user who goes on talking is one report
/// every few seconds. The same rule and numbers as the Android SDK's.
///
/// Not thread safe: the audio thread that captures is its only caller.
struct MutedSpeechDetector {
    /// How loud a buffer must be to count as speech: -35 dB of full scale, as a root mean square.
    static let threshold = Float(pow(10.0, -35.0 / 20.0))
    /// How many buffers in a row must be that loud. 40 ms with WebRTC's 10 ms buffers: longer than a click.
    static let loudBuffers = 4
    /// The least audio between two reports, in ms.
    static let minimumIntervalMs = 3000.0

    private var loudInARow = 0
    private var loudSumOfSquares = 0.0
    private var loudSamples = 0
    /// Audio that has passed since the last report, in ms. Starts past the interval: the first speech is reported.
    private var sinceReportMs = MutedSpeechDetector.minimumIntervalMs

    /// One buffer that was captured while the microphone was not muted.
    mutating func passed(durationMs: Double) {
        advance(durationMs)
        forgetSpeech()
    }

    /// One buffer that was captured while muted.
    ///
    /// - Parameters:
    ///   - sumOfSquares: over every sample of the buffer, with full scale as 1.
    ///   - samples: how many samples that was, over every channel.
    /// - Returns: how loud the speech was, in [0, 1], when this buffer completes a report.
    mutating func heard(sumOfSquares: Double, samples: Int, durationMs: Double) -> Float? {
        advance(durationMs)
        guard samples > 0, sumOfSquares.isFinite else {
            forgetSpeech()
            return nil
        }
        guard Float((sumOfSquares / Double(samples)).squareRoot()) > MutedSpeechDetector.threshold else {
            forgetSpeech()
            return nil
        }
        loudInARow += 1
        loudSumOfSquares += sumOfSquares
        loudSamples += samples
        guard loudInARow >= MutedSpeechDetector.loudBuffers, sinceReportMs >= MutedSpeechDetector.minimumIntervalMs else { return nil }
        let level = Float(min(1, (loudSumOfSquares / Double(loudSamples)).squareRoot()))
        forgetSpeech()
        sinceReportMs = 0
        return level
    }

    private mutating func advance(_ durationMs: Double) {
        guard durationMs.isFinite, durationMs > 0 else { return }
        sinceReportMs = min(MutedSpeechDetector.minimumIntervalMs, sinceReportMs + durationMs)
    }

    private mutating func forgetSpeech() {
        loudInARow = 0
        loudSumOfSquares = 0
        loudSamples = 0
    }
}
