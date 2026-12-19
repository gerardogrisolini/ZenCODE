//
//  SwiftFeatureScreenShare.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The state of the screen share `zen` receives from the `macos-tools` feature.
//

import FeatureKit
import Foundation
import Synchronization

/// The screen share of one `zen` runtime: the one share that may be open at a
/// time, who owns it, and the latest frame the `macos-tools` feature sent for
/// it, plus what each tool executor says about how its model takes images.
///
/// `macos.screen` does not serve a URL: the feature captures the screen and
/// sends every frame to `zen` as an event on the persistent channel
/// (``FeaturePersistentEvent``). ``SwiftFeatureRuntime`` routes the events of
/// that feature only (``sourceFeatureID``) to ``receive(_:)``; the backends read
/// the latest frame back with ``latestFrame(for:)`` and put it in front of the
/// model.
///
/// # Thread-safety
///
/// The class is `Sendable` and every method may be called from any thread or
/// task. All the state lives in one `Mutex`, and no method suspends, does I/O,
/// or calls out while holding it. ``receive(_:)`` is what the persistent
/// process calls synchronously on its own actor for every event, so it validates
/// the event before taking the lock and then only compares and stores; the
/// frame bytes are never copied (`Data` is copy-on-write).
///
/// # Ownership
///
/// At most one share is open. It belongs to an ``Owner``, the pair of the
/// executor that opened it and the session it runs for. ``begin(owner:awaitingStart:)`` opens
/// it only when no other owner has one, and only the owner can read its frame
/// (``latestFrame(for:)``) or close it (``end(owner:matching:)``). The owner of the same
/// pair may call ``begin(owner:awaitingStart:)`` again while its share is open, and that
/// changes nothing: the latest frame and the sequence stay, since the feature
/// does not restart the capture on a second start.
///
/// # Duration
///
/// The host keeps no clock. The share lasts until it is closed, and the one
/// deadline lives in the feature, which ends the capture after a fixed time
/// from the first start (a second start does not extend it) and tells the host
/// with `screen.ended` (`reason: expired`). Closing is the only way the share
/// ends host side: `screen.ended`, `.processEnded`, ``end(owner:matching:)``,
/// ``endAll()``, or ``forget(executorID:)``.
///
/// # Order of the events
///
/// The events of one feature process reach ``receive(_:)`` in the order that
/// process wrote them, and `.processEnded` is always the last one of a child.
/// The share must be opened with ``begin(owner:awaitingStart:)`` before the request
/// that starts the capture is sent to the feature: a frame that arrives while no
/// share is open belongs to nobody and is dropped. A fresh capture ID identifies
/// each opening, even for the same owner. Events must carry that ID: a late frame
/// or end notification cannot affect a new share while the old stop is in flight.
/// The share closes on `screen.ended` (whatever its `reason`), on
/// `.processEnded`, on ``end(owner:matching:)``, and on ``endAll()``. A frame is kept only
/// when its `sequence` is greater than the last one kept for the share (the
/// first one of a share may have any); a share that opens anew has no such
/// memory, because the feature numbers the frames of every capture from its own
/// start.
///
/// # Frames
///
/// `screen.frame` carries the JPEG in the event data and these attributes:
/// `sequence` (unsigned integer), `width` and `height` (positive integers),
/// `capturedAt` (ISO 8601, with or without fractional seconds), and
/// `contentType`, which must be `image/jpeg`. An event that lacks one of them,
/// is malformed, or carries no data, or more than ``maximumFrameBytes``, is
/// dropped; a bad frame never closes the share. The bytes are not decoded.
///
/// # Delivery and images
///
/// What a model can do with a frame is declared per executor
/// (``declare(_:executorID:)``) by whoever knows its backend, and defaults to
/// ``Delivery/unsupported``. When a backend finds out that its model does not
/// take images it calls ``markImagesUnsupported(_:)``; the mark is of the
/// ``Owner`` (executor and session), stays until the owner opens a new share
/// (a new model may take images; reopening a share that is still live is not a
/// new share) or the executor is forgotten (``forget(executorID:)``), and
/// survives the end of the share.
///
/// # Desktop actions
///
/// The feature sends a frame only when the screen changes, at most one per
/// second, so the latest frame may predate a `macos.run` action that just
/// ended. The executor records the end of each action that may change the
/// screen on the owner's confirmed share (``markDesktopAction(for:at:)``):
/// the sequence of the latest frame at that moment and the instant. The mark
/// belongs to the share: a later action replaces it, a new share starts
/// without one, and only the owner reads it (``desktopActionMarker(for:)``).
package final class SwiftFeatureScreenShare: Sendable {
    /// The ID of the only feature whose events ``SwiftFeatureRuntime`` routes
    /// here.
    package static let sourceFeatureID = "macos-tools"
    /// The event that carries one captured frame.
    package static let frameEventName = "screen.frame"
    /// The event that tells the share is over; its `reason` attribute is one of
    /// `stopped`, `expired`, `display_unavailable`, and `capture_failed`.
    package static let endedEventName = "screen.ended"
    /// The only `contentType` a frame may declare.
    package static let jpegContentType = "image/jpeg"
    /// The largest JPEG a frame may carry: 4 MiB.
    package static let maximumFrameBytes = 4 * 1024 * 1024

    /// How a model that backs an executor takes the frames of the share.
    package enum Delivery: String, Sendable, Equatable, Hashable {
        /// The provider takes a live video stream (a realtime session).
        case videoStream
        /// The turn carries the frame as an image item of its input.
        case imageItems
        /// The frame travels as an image attached to each request.
        case imagePerRequest
        /// The model takes no frames; also what an executor that declared
        /// nothing gets.
        case unsupported
    }

    /// Who a share belongs to: the tool executor that opened it and the
    /// session it runs for.
    package struct Owner: Sendable, Hashable {
        package let executorID: UUID
        package let sessionID: String

        package init(executorID: UUID, sessionID: String) {
            self.executorID = executorID
            self.sessionID = sessionID
        }
    }

    /// One captured frame of the share.
    package struct Frame: Sendable, Equatable {
        /// The number the feature gave the frame; grows within a share.
        package let sequence: UInt64
        /// The JPEG bytes, at most ``SwiftFeatureScreenShare/maximumFrameBytes``.
        package let jpeg: Data
        package let width: Int
        package let height: Int
        package let capturedAt: Date

        package init(sequence: UInt64, jpeg: Data, width: Int, height: Int, capturedAt: Date) {
            self.sequence = sequence
            self.jpeg = jpeg
            self.width = width
            self.height = height
            self.capturedAt = capturedAt
        }
    }

    /// An owner may open several successive captures. Keep the ID with its
    /// owner across awaits so even a late reply from the same owner is scoped.
    package struct Capture: Sendable, Equatable {
        let owner: Owner
        let id = UUID()
    }

    /// The end of the owner's last desktop action that may change the screen.
    package struct DesktopActionMarker: Sendable, Equatable {
        /// The sequence of the latest frame of the share when the action ended,
        /// `0` when the share had none: the feature numbers the frames of each
        /// capture from 1, so any frame received later has a greater one.
        package let frameSequence: UInt64
        /// When the action ended.
        package let endedAt: ContinuousClock.Instant

        package init(frameSequence: UInt64, endedAt: ContinuousClock.Instant) {
            self.frameSequence = frameSequence
            self.endedAt = endedAt
        }
    }

    private struct Share {
        let capture: Capture
        var awaitingStart: Bool
        var lastSequence: UInt64?
        var latestFrame: Frame?
        var desktopActionMarker: DesktopActionMarker?
    }

    private struct State {
        var deliveryByExecutorID: [UUID: Delivery] = [:]
        var share: Share?
        var imagesUnsupportedOwners: Set<Owner> = []
    }

    private let state = Mutex(State())

    package init() {}

    // MARK: - Delivery of each executor

    /// Records how the model of the executor `executorID` takes frames,
    /// replacing what it declared before.
    package func declare(_ delivery: Delivery, executorID: UUID) {
        state.withLock { $0.deliveryByExecutorID[executorID] = delivery }
    }

    /// What the executor declared, or ``Delivery/unsupported`` when it declared
    /// nothing or was forgotten.
    package func delivery(executorID: UUID) -> Delivery {
        state.withLock { $0.deliveryByExecutorID[executorID] ?? .unsupported }
    }

    /// Drops everything the share state holds for the executor, for when the
    /// executor is gone: its declared delivery, its ``markImagesUnsupported(_:)``
    /// marks, and the share it owns, if any. Returns the ID of the capture to
    /// stop, decided in the same step as the closing.
    @discardableResult
    package func forget(executorID: UUID) -> UUID? {
        state.withLock { state in
            state.deliveryByExecutorID[executorID] = nil
            state.imagesUnsupportedOwners = state.imagesUnsupportedOwners.filter {
                $0.executorID != executorID
            }
            guard let capture = state.share?.capture, capture.owner.executorID == executorID else {
                return nil
            }
            state.share = nil
            return capture.id
        }
    }

    // MARK: - Ownership

    /// A repeated start keeps the original ID, frame and sequence. A different
    /// owner cannot claim an active share.
    /// When reserving a capture before invoking the feature, buffer frames
    /// but do not expose them to the model until `start` confirms streaming.
    package func begin(owner: Owner, awaitingStart: Bool = false) -> Capture? {
        state.withLock { state in
            if let capture = state.share?.capture {
                return capture.owner == owner ? capture : nil
            }
            let capture = Capture(owner: owner)
            state.share = Share(capture: capture, awaitingStart: awaitingStart)
            state.imagesUnsupportedOwners.remove(owner)
            return capture
        }
    }

    /// A delayed reply cannot activate a share that ended or was replaced.
    func confirmStart(_ capture: Capture) -> Bool {
        state.withLock { state in
            guard state.share?.capture == capture else { return false }
            state.share?.awaitingStart = false
            return true
        }
    }

    /// The model-facing snapshot. Unlike ownership, streaming starts only
    /// after a successful reply, even if a frame arrived before that reply.
    func streamingCapture(for owner: Owner) -> (id: UUID, frame: Frame?)? {
        state.withLock { state in
            guard let share = state.share, share.capture.owner == owner, !share.awaitingStart else { return nil }
            return (share.capture.id, share.latestFrame)
        }
    }

    /// Pointer input is meaningful only for a confirmed capture with a frame
    /// usable by this owner. Check the generation and eligibility together.
    func pointerCaptureID(for owner: Owner) -> UUID? {
        state.withLock { state in
            guard let share = state.share, share.capture.owner == owner, !share.awaitingStart,
                  share.latestFrame != nil, !state.imagesUnsupportedOwners.contains(owner),
                  let delivery = state.deliveryByExecutorID[owner.executorID], delivery != .unsupported else { return nil }
            return share.capture.id
        }
    }

    /// A session release closes its current share. A tool response must also
    /// match the capture it was sent for, which may have since been replaced.
    @discardableResult
    package func end(owner: Owner, matching id: UUID? = nil) -> UUID? {
        state.withLock { state in
            guard let capture = state.share?.capture, capture.owner == owner,
                  id == nil || capture.id == id else { return nil }
            state.share = nil
            return capture.id
        }
    }

    /// Closes the share, whoever owns it.
    package func endAll() {
        state.withLock { $0.share = nil }
    }

    /// The owner of the share, if one is open.
    package func activeOwner() -> Owner? {
        activeCapture()?.owner
    }

    package func activeCapture() -> Capture? {
        state.withLock { $0.share?.capture }
    }

    // MARK: - Frames

    /// Takes one event of the persistent process of ``sourceFeatureID``.
    ///
    /// `screen.frame` replaces the latest frame when it is valid and newer than
    /// the last one of the open share; `screen.ended` and `.processEnded` close
    /// the share; any other event is ignored. Returns at once (see the type
    /// documentation for the order and the thread-safety).
    package func receive(_ event: FeaturePersistentProcessEvent) {
        switch event {
        case .processEnded:
            endAll()
        case let .event(event):
            guard let text = event.attributes["captureID"], let id = UUID(uuidString: text) else { return }
            switch event.event {
            case Self.frameEventName:
                guard let frame = Self.frame(from: event) else {
                    return
                }
                keep(frame, captureID: id)
            case Self.endedEventName:
                state.withLock { state in
                    if state.share?.capture.id == id { state.share = nil }
                }
            default:
                break
            }
        }
    }

    /// The latest frame of the share, only for its owner: `nil` for another
    /// owner, once the share closed, and before its first frame. Reading does not
    /// consume the frame; compare ``Frame/sequence`` to tell a new one.
    package func latestFrame(for owner: Owner) -> Frame? {
        state.withLock { state in
            guard let share = state.share, share.capture.owner == owner else { return nil }
            return share.latestFrame
        }
    }

    /// The frame and its generation are read together. A rapid restart can
    /// reuse both the sequence and the capture timestamp on a live connection.
    func currentFrame(for owner: Owner) -> (captureID: UUID, frame: Frame)? {
        guard let capture = streamingCapture(for: owner), let frame = capture.frame else { return nil }
        return (capture.id, frame)
    }

    // MARK: - Desktop actions

    /// Records that a desktop action of `owner` that may change the screen
    /// ended at `instant`, replacing the previous mark of the share. Nothing
    /// for another owner, a share still awaiting its start, or no share.
    /// Returns whether the mark was recorded.
    @discardableResult
    package func markDesktopAction(
        for owner: Owner,
        at instant: ContinuousClock.Instant = .now
    ) -> Bool {
        state.withLock { state in
            guard var share = state.share, share.capture.owner == owner, !share.awaitingStart else {
                return false
            }
            share.desktopActionMarker = DesktopActionMarker(
                frameSequence: share.latestFrame?.sequence ?? 0,
                endedAt: instant
            )
            state.share = share
            return true
        }
    }

    /// The mark of the last desktop action on the confirmed share of `owner`,
    /// or `nil` for another owner, a share awaiting its start, no share, or no
    /// action since the share opened.
    package func desktopActionMarker(for owner: Owner) -> DesktopActionMarker? {
        state.withLock { state in
            guard let share = state.share, share.capture.owner == owner, !share.awaitingStart else {
                return nil
            }
            return share.desktopActionMarker
        }
    }

    /// The latest frame of the confirmed share of `owner` and the mark of its
    /// last desktop action, read together; `nil` like ``currentFrame(for:)``.
    func currentFrameAndDesktopActionMarker(
        for owner: Owner
    ) -> (frame: Frame, marker: DesktopActionMarker?)? {
        state.withLock { state in
            guard let share = state.share, share.capture.owner == owner, !share.awaitingStart,
                  let frame = share.latestFrame else {
                return nil
            }
            return (frame, share.desktopActionMarker)
        }
    }

    // MARK: - Images

    /// Records that the model of `owner` does not take images.
    package func markImagesUnsupported(_ owner: Owner) {
        state.withLock { _ = $0.imagesUnsupportedOwners.insert(owner) }
    }

    /// Whether ``markImagesUnsupported(_:)`` was called for `owner` since its
    /// last new share (``begin(owner:awaitingStart:)``).
    package func imagesUnsupported(_ owner: Owner) -> Bool {
        state.withLock { $0.imagesUnsupportedOwners.contains(owner) }
    }

    // MARK: - Private

    private func keep(_ frame: Frame, captureID: UUID) {
        state.withLock { state in
            guard var share = state.share, share.capture.id == captureID else {
                return
            }
            if let lastSequence = share.lastSequence, frame.sequence <= lastSequence {
                return
            }
            share.lastSequence = frame.sequence
            share.latestFrame = frame
            state.share = share
        }
    }

    /// The frame an event describes, or `nil` when the event is not a valid
    /// `screen.frame`.
    private static func frame(from event: FeaturePersistentEvent) -> Frame? {
        let attributes = event.attributes
        guard attributes["contentType"] == jpegContentType,
              let jpeg = event.data,
              !jpeg.isEmpty,
              jpeg.count <= maximumFrameBytes,
              let sequence = attributes["sequence"].flatMap({ UInt64($0) }),
              let width = attributes["width"].flatMap({ Int($0) }), width > 0,
              let height = attributes["height"].flatMap({ Int($0) }), height > 0,
              let capturedAt = attributes["capturedAt"].flatMap(date(fromISO8601:))
        else {
            return nil
        }
        return Frame(sequence: sequence, jpeg: jpeg, width: width, height: height, capturedAt: capturedAt)
    }

    private static func date(fromISO8601 text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(text)
    }
}
