import XCTest
@testable import FishAgent

final class MutedSpeechDetectorTests: XCTestCase {
    /// 10 ms of mono audio at 48 kHz, every sample at `level`.
    private func heard(_ detector: inout MutedSpeechDetector, _ level: Double) -> Float? {
        detector.heard(sumOfSquares: level * level * 480, samples: 480, durationMs: 10)
    }

    func testTheThresholdIsMinus35Decibels() {
        XCTAssertEqual(MutedSpeechDetector.threshold, 0.017783, accuracy: 0.000001)
    }

    func testSpeechIsFourLoudBuffersInARow() {
        var detector = MutedSpeechDetector()
        XCTAssertNil(heard(&detector, 0.2))
        XCTAssertNil(heard(&detector, 0.2))
        XCTAssertNil(heard(&detector, 0.2))
        XCTAssertEqual(heard(&detector, 0.2) ?? 0, 0.2, accuracy: 0.0001)
    }

    func testAQuietBufferStartsTheCountAgain() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.2)) }
        XCTAssertNil(heard(&detector, 0.001), "a click is three loud buffers, not four")
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.2)) }
        XCTAssertNotNil(heard(&detector, 0.2))
    }

    func testSoundAtTheThresholdOrBelowIsNotSpeech() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 50 { XCTAssertNil(heard(&detector, Double(MutedSpeechDetector.threshold) * 0.99)) }
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.02)) }
        XCTAssertNotNil(heard(&detector, 0.02))
    }

    func testTheLevelIsThatOfTheLoudBuffersTogether() {
        var detector = MutedSpeechDetector()
        XCTAssertNil(heard(&detector, 0.1))
        XCTAssertNil(heard(&detector, 0.1))
        XCTAssertNil(heard(&detector, 0.3))
        let level: Float = heard(&detector, 0.3) ?? 0
        let meanSquare: Double = (0.01 + 0.09) / 2
        XCTAssertEqual(level, Float(meanSquare.squareRoot()), accuracy: 0.0001)
    }

    func testTheLevelNeverPassesOne() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 4)) }
        XCTAssertEqual(heard(&detector, 4), 1)
    }

    func testAUserWhoGoesOnTalkingIsOneReportEveryThreeSeconds() {
        var detector = MutedSpeechDetector()
        var reportsAt: [Int] = []
        // 7 seconds of speech, in 10 ms buffers.
        for buffer in 1 ... 700 where heard(&detector, 0.2) != nil { reportsAt.append(buffer * 10) }
        XCTAssertEqual(reportsAt, [40, 3040, 6040])
    }

    func testTheIntervalCountsAudioThatWasNotMutedToo() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 4 { _ = heard(&detector, 0.2) }
        // Unmuted for 3 seconds, then muted again and speaking.
        for _ in 0 ..< 300 { detector.passed(durationMs: 10) }
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.2)) }
        XCTAssertNotNil(heard(&detector, 0.2))
    }

    func testUnmutingForgetsTheSpeechSoFar() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.2)) }
        detector.passed(durationMs: 10)
        XCTAssertNil(heard(&detector, 0.2), "three buffers before the unmute do not count with this one")
    }

    func testABufferThatCannotBeMeasuredIsNotSpeech() {
        var detector = MutedSpeechDetector()
        for _ in 0 ..< 3 { XCTAssertNil(heard(&detector, 0.2)) }
        XCTAssertNil(detector.heard(sumOfSquares: 0, samples: 0, durationMs: 10))
        XCTAssertNil(detector.heard(sumOfSquares: .nan, samples: 480, durationMs: 10))
        XCTAssertNil(heard(&detector, 0.2))
    }
}
