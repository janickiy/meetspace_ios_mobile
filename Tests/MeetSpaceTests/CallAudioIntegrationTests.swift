import Foundation
import XCTest
@testable import MeetSpaceMedia
@preconcurrency import AVFoundation
@preconcurrency import WebRTC

/// Actual iOS WebRTC binary. Tests do not start a system call or request capture permissions.
@MainActor final class CallAudioIntegrationTests: XCTestCase {
    /// Проверяет сброс провайдера между звонками, пока старый движок ещё не успел закрыться.
    func testProviderResetForgetsOldAudioOwnerBeforeNextActivation() async throws {
        let old = ConferenceMediaFactory.make(), next = UUID()
        let session = AVAudioSession.sharedInstance()
        let audio = RTCAudioSession.sharedInstance()
        CallAudioSessionBridge.reset()
        defer {
            CallAudioSessionBridge.release(next)
            CallAudioSessionBridge.didDeactivate(session)
            CallAudioSessionBridge.reset()
        }
        try await old.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2,
            mediaPeerID: UUID(), audioActivation: .callKit))
        CallAudioSessionBridge.didActivate(session)
        XCTAssertTrue(audio.isAudioEnabled)
        CallAudioSessionBridge.reset()
        XCTAssertFalse(audio.isAudioEnabled)
        XCTAssertFalse(AudioSessionUse.systemAudioActive)
        CallAudioSessionBridge.didActivate(session)
        XCTAssertFalse(audio.isAudioEnabled, "A new activation must not revive the reset call")
        CallAudioSessionBridge.acquire(next)
        XCTAssertTrue(audio.isAudioEnabled)
        await old.suspend()
        XCTAssertTrue(audio.isAudioEnabled, "An interruption on the reset engine muted its successor")
        await old.close()
        XCTAssertTrue(audio.isAudioEnabled, "Closing the reset engine muted its successor")
        CallAudioSessionBridge.didDeactivate(session)
        XCTAssertFalse(audio.isAudioEnabled)
        CallAudioSessionBridge.didActivate(session)
        XCTAssertTrue(audio.isAudioEnabled)
    }

    /// Проверяет, что нативный WebRTC формирует предложение личного звонка до активации звука CallKit при выключенном захвате.
    func testDirectCallCanNegotiateBeforeCallKitActivatesAudio() async throws {
        CallAudioSessionBridge.reset()
        let engine = ConferenceMediaFactory.make()
        do {
            try await engine.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2,
                mediaPeerID: UUID(), audioActivation: .callKit))
            XCTAssertFalse(CallAudioSessionBridge.isActive)
            let offer = try await engine.makeOffer(iceRestart: false)
            XCTAssertTrue(offer.publications.isEmpty)
            XCTAssertTrue(offer.sdp.contains("opus/48000"))
            XCTAssertFalse(CallAudioSessionBridge.isActive)
            await engine.close()
        } catch {
            await engine.close(); throw error
        }
    }
}
