import Foundation
import XCTest
import MeetSpaceCore
import MeetSpaceMedia
import MeetSpaceBroadcast
@preconcurrency import WebRTC

/// Hosted iOS tests load the actual M156 binary. They deliberately do not request camera/microphone
/// access, and therefore do not replace the required physical-device capture/interoperability tests.
@MainActor final class MediaIntegrationTests: XCTestCase {
    /// Проверяет, что согласованные неактивные видеосекции не объявляются входящими дорожками.
    func testInactiveVideoSectionsDoNotPublishRemoteTracks() async throws {
        let media = ConferenceMediaFactory.make()
        try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2, mediaPeerID: UUID()))
        do {
            let offer = try await media.makeOffer(iceRestart: false)
            let factory = RTCPeerConnectionFactory()
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let remote = try XCTUnwrap(factory.peerConnection(with: configuration, constraints: constraints, delegate: nil))
            defer { remote.close() }
            try await remote.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer.sdp))
            let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                remote.answer(for: constraints) { description, error in
                    if let description { continuation.resume(returning: description) }
                    else { continuation.resume(throwing: error ?? ConferenceMediaError.negotiation) }
                }
            }
            let videoSections = answer.sdp.components(separatedBy: "\r\nm=").filter { $0.hasPrefix("video ") }
            XCTAssertEqual(videoSections.count, 4)
            XCTAssertTrue(videoSections.allSatisfy { $0.contains("a=inactive") })
            try await media.applyAnswer(answer.sdp)
            await media.close()
            var receivedVideo = 0
            for await event in media.events {
                if case .videoTrackAdded(let track) = event, !track.isLocal { receivedVideo += 1 }
            }
            XCTAssertEqual(receivedVideo, 0)
        } catch { await media.close(); throw error }
    }

    /// Проверяет создание предложения и повторные циклы открытия и закрытия нативного WebRTC без захвата с устройств.
    func testNativePeerOfferAndCloseCyclesWithCaptureOff() async throws {
        for _ in 0..<50 {
            let media = ConferenceMediaFactory.make()
            do {
                try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 4, mediaPeerID: UUID()))
                // These operations must also work before a camera capturer/permission exists.
                try await media.setCameraEnabled(false)
                try await media.setMicrophoneEnabled(false)
                try await media.switchCamera()
                try await media.switchCamera()
                let offer = try await media.makeOffer(iceRestart: false)
                XCTAssertEqual(offer.publications.count, 0, "No publication exists before explicit capture enable")
                XCTAssertEqual(offer.sdp.components(separatedBy: "\r\nm=").count - 1, 16)
                XCTAssertTrue(offer.sdp.contains("opus/48000"))
                XCTAssertTrue(offer.sdp.contains("VP8/90000"))
                XCTAssertFalse(offer.sdp.contains("H264/90000"))
                XCTAssertFalse(offer.sdp.contains("VP9/90000"))
                XCTAssertFalse(offer.sdp.contains("AV1/90000"))
                XCTAssertFalse(offer.sdp.contains("a=sendrecv"))
                await media.close()
                await media.close()
                do {
                    _ = try await media.makeOffer(iceRestart: false)
                    XCTFail("A closed media engine accepted negotiation")
                } catch { XCTAssertEqual(error as? ConferenceMediaError, .notConfigured) }
                var closed = false
                for await event in media.events {
                    if case .connectionState(.closed) = event { closed = true }
                    if case .captureState(let microphone, let camera, _) = event {
                        XCTAssertFalse(microphone); XCTAssertFalse(camera)
                    }
                }
                XCTAssertTrue(closed)
            } catch {
                await media.close()
                throw error
            }
        }
    }

    /// Проверяет, что запрещённые микрофон и камера не запрашивают системных разрешений и не публикуются в SDP.
    func testBlockedSourcesNeverRequestPermissionsOrAppearInOffer() async throws {
        let media = ConferenceMediaFactory.make()
        do {
            try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2,
                mediaPeerID: UUID(), microphoneAllowed: false, cameraAllowed: false))
            do {
                try await media.setMicrophoneEnabled(true)
                XCTFail("Blocked microphone was enabled")
            } catch { XCTAssertEqual(error as? ConferenceMediaError, .publicationBlocked) }
            do {
                try await media.setCameraEnabled(true)
                XCTFail("Blocked camera was enabled")
            } catch { XCTAssertEqual(error as? ConferenceMediaError, .publicationBlocked) }
            try await media.setPublicationPermissions(microphone: true, camera: true, screen: false)
            let offer = try await media.makeOffer(iceRestart: false)
            XCTAssertTrue(offer.publications.isEmpty, "Unblocking must not silently enable capture")
            XCTAssertFalse(offer.sdp.contains("a=sendrecv"))
            XCTAssertFalse(WebRTCLibrary.licenseText.isEmpty)
            await media.close()
        } catch {
            await media.close()
            throw error
        }
    }

    /// Проверяет, что скрытие видео участников сохраняет входящий звук и возможность публиковать собственный экран.
    func testHidingParticipantVideoPreservesIncomingAudioAndOwnScreenSharing() async throws {
        let media = ConferenceMediaFactory.make()
        do {
            try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2, mediaPeerID: UUID(),
                screenAllowed: true, receiveVideo: false))
            let offer = try await media.makeOffer(iceRestart: false)
            let sections = offer.sdp.components(separatedBy: "\r\nm=").dropFirst()
            let audio = sections.filter { $0.hasPrefix("audio ") }
            let video = sections.filter { $0.hasPrefix("video ") }
            XCTAssertEqual(audio.count, 4)
            XCTAssertTrue(audio.allSatisfy { $0.contains("a=recvonly") })
            XCTAssertEqual(video.count, 4)
            XCTAssertTrue(video.allSatisfy { $0.contains("a=inactive") })
            try await media.rollbackLocalOffer()
            try await media.setScreenEnabled(true)
            let sharing = try await media.makeOffer(iceRestart: false)
            XCTAssertEqual(sharing.publications.map(\.source), ["video/screen"])
            let sharingVideo = sharing.sdp.components(separatedBy: "\r\nm=").filter { $0.hasPrefix("video ") }
            XCTAssertEqual(sharingVideo.filter { $0.contains("a=sendonly") }.count, 1)
            XCTAssertEqual(sharingVideo.filter { $0.contains("a=inactive") }.count, 3)
            await media.close()
        } catch { await media.close(); throw error }
    }

    /// Проверяет повторную публикацию экрана после отката предложения и применение запрета на демонстрацию.
    func testScreenGenerationRollbackAndPolicyWithCaptureOff() async throws {
        let media = ConferenceMediaFactory.make()
        do {
            try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2,
                mediaPeerID: UUID(), screenAllowed: true))
            var generations = Set<String>()
            for _ in 0..<3 {
                try await media.setScreenEnabled(true)
                let trackID = media.localScreenVideoTrackID
                XCTAssertTrue(generations.insert(trackID).inserted, "A restarted capture must have a new generation")
                let offer = try await media.makeOffer(iceRestart: false)
                XCTAssertEqual(offer.publications.count, 1)
                XCTAssertEqual(offer.publications.first?.source, "video/screen")
                XCTAssertEqual(offer.publications.first?.trackId, trackID)
                XCTAssertEqual(offer.sdp.components(separatedBy: "\r\nm=").count - 1, 8)
                // Screen conflict is rejected before server SetRemoteDescription: rollback locally.
                try await media.rollbackLocalOffer()
                try await media.setScreenEnabled(false)
                let withoutScreen = try await media.makeOffer(iceRestart: false)
                XCTAssertTrue(withoutScreen.publications.isEmpty)
                XCTAssertFalse(withoutScreen.sdp.contains("a=sendrecv"))
                XCTAssertEqual(withoutScreen.sdp.components(separatedBy: "\r\nm=").count - 1, 8)
                try await media.rollbackLocalOffer()
            }
            try await media.setPublicationPermissions(microphone: true, camera: false, screen: true)
            do { try await media.setScreenEnabled(true); XCTFail("Camera policy must also block screen video") }
            catch { XCTAssertEqual(error as? ConferenceMediaError, .publicationBlocked) }
            try await media.setPublicationPermissions(microphone: true, camera: true, screen: false)
            do { try await media.setScreenEnabled(true); XCTFail("Screen policy was ignored") }
            catch { XCTAssertEqual(error as? ConferenceMediaError, .publicationBlocked) }
            await media.close()
        } catch { await media.close(); throw error }
    }

    /// Проверяет отклонение повреждённого кадра и кадра от предыдущего сеанса демонстрации.
    func testScreenRejectsInvalidAndStaleFrameSession() async throws {
        let media = ConferenceMediaFactory.make()
        do {
            try await media.configure(ConferenceMediaConfiguration(iceServers: [], maxPeers: 2,
                mediaPeerID: UUID(), screenAllowed: true))
            try await media.setScreenEnabled(true)
            let id = UUID()
            let valid = ScreenBroadcastFrame(sessionID: id, width: 2, height: 2, rowBytes: 8,
                timestampNs: 1, pixels: Data(repeating: 0, count: 16))
            try media.pushScreenFrame(valid)
            do {
                try media.pushScreenFrame(ScreenBroadcastFrame(sessionID: UUID(), width: 2, height: 2,
                    rowBytes: 8, timestampNs: 100_000_001, pixels: Data(repeating: 0, count: 16)))
                XCTFail("A different IPC session crossed the active screen generation")
            } catch { XCTAssertEqual(error as? ConferenceMediaError, .invalidScreenFrame) }
            do {
                try media.pushScreenFrame(ScreenBroadcastFrame(sessionID: id, width: 2, height: 2,
                    rowBytes: 8, timestampNs: 100_000_001, pixels: Data(repeating: 0, count: 15)))
                XCTFail("A truncated frame was accepted")
            } catch { XCTAssertEqual(error as? ConferenceMediaError, .invalidScreenFrame) }
            try await media.setScreenEnabled(false)
            do { try media.pushScreenFrame(valid); XCTFail("A stopped screen accepted another frame") }
            catch { XCTAssertEqual(error as? ConferenceMediaError, .screenUnavailable) }
            await media.close()
        } catch { await media.close(); throw error }
    }
}
