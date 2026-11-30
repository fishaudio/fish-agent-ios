import Foundation
import XCTest
@testable import FishAgent

/// Nothing replaced: a `Conversation` on the real environment and LiveKit's
/// real room, as an app gets them. No backend and no key are involved, so the
/// calls here cannot connect; what is checked is how a start fails and what
/// is left behind. Everything else tests with a fake room.
@MainActor
final class RealRoomTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { CallSlot.clearForTests() }
    }

    /// Without the microphone, so no permission dialog can come up in a test run.
    private func withoutMicrophone(_ options: inout SessionOptions) { options.microphone = false }

    private func token(expiresAt: String) throws -> SessionToken {
        try SessionToken(json: Data("""
        {"transport":"livekit","session_id":"real-room-test","expires_at":"\(expiresAt)",
         "livekit_url":"ws://127.0.0.1:9","token":"not-a-token"}
        """.utf8))
    }

    private func startFailure(_ conversation: Conversation, _ token: SessionToken) async -> FishAgentError? {
        do {
            try await conversation.startSession(.sessionToken(token), configure: withoutMicrophone)
            return nil
        } catch {
            return error as? FishAgentError
        }
    }

    func testAnExpiredTokenFailsTheStartBeforeAnyRoomIsMade() async throws {
        let conversation = Conversation()
        let error = await startFailure(conversation, try token(expiresAt: "2001-01-01T00:00:00Z"))
        XCTAssertEqual(error?.code, .sessionExpired)
        XCTAssertEqual(conversation.status, .idle)
    }

    func testARoomThatCannotBeReachedFailsTheStartAndTheNextStartCanRun() async throws {
        let conversation = Conversation()
        let first = await startFailure(conversation, try token(expiresAt: "2099-01-01T00:00:00Z"))
        XCTAssertEqual(first?.code, .connectionFailed)
        XCTAssertEqual(conversation.status, .idle)
        XCTAssertNil(conversation.endReason)
        // The call slot and the audio were given back: a second start gets as far as the first.
        let second = await startFailure(conversation, try token(expiresAt: "2099-01-01T00:00:00Z"))
        XCTAssertEqual(second?.code, .connectionFailed)
        XCTAssertEqual(conversation.status, .idle)
    }

    /// LiveKit's room keeps the handlers registered on it. One that held the
    /// room would keep every call's room, and what it owns, for good.
    func testTheRoomIsReleasedAfterTheCall() async throws {
        weak var room: AnyObject?
        weak var released: LiveKitRoomAdapter?
        do {
            let adapter = LiveKitRoomAdapter()
            released = adapter
            room = Mirror(reflecting: adapter).children.first { $0.label == "room" }?.value as AnyObject?
            XCTAssertNotNil(room, "the adapter no longer keeps its room in `room`; point this test at it")
            try? await adapter.connect(url: "ws://127.0.0.1:9", token: "not-a-token")
            await adapter.disconnect()
        }
        for _ in 0 ..< 50 where room != nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(released)
        XCTAssertNil(room, "the room outlived its adapter")
    }
}
