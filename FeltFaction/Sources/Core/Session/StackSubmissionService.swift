import Foundation
import Supabase
import UIKit

/// Service for the chip-stack submission flow. Members take a
/// photo of their end-of-night stack; the iOS app uploads it to
/// Supabase Storage and inserts a `stack_submissions` row. The
/// server-side vision (already in production per the existing
/// schema) processes the photo and updates `detected_chips`,
/// `calculated_value`, `confidence_score`, and `status` to
/// 'processed'. The iOS app subscribes via Supabase Realtime
/// (Phase 1.4) for sub-100ms updates on the live board.
struct StackSubmissionService {
    let client: SupabaseClient
    let bucketName = "cashouts"

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    // MARK: - Upload + insert

    /// Upload a chip-stack photo and create the submission row.
    /// Returns the initial submission (status = 'pending'). The
    /// caller subscribes via Realtime for the vision result.
    func submit(
        image: UIImage,
        memberId: UUID,
        eventId: UUID?
    ) async throws -> StackSubmission {
        // 1. Compress to JPEG (the vision system can handle JPEG)
        guard let imageData = image.jpegData(compressionQuality: 0.85) else {
            throw StackSubmissionError.imageEncodingFailed
        }

        // 2. Build a storage path: cashouts/<event-or-solo>/<member>/<timestamp>.jpg
        let timestamp = Int(Date().timeIntervalSince1970)
        let path: String
        if let eventId {
            path = "cashouts/\(eventId.uuidString)/\(memberId.uuidString)/\(timestamp).jpg"
        } else {
            path = "cashouts/solo/\(memberId.uuidString)/\(timestamp).jpg"
        }

        // 3. Upload to Supabase Storage
        // 2026-06-18 fix: supabase-swift v2 renamed
        // `upload(path:file:options:)` to
        // `upload(_:data:options:)` (the trailing
        // closure form). The first param is unlabeled
        // (`_ path`), the second is `data:` (not
        // `file:`), the third is `options:`. The
        // call shape: `.upload(path, data: imageData,
        // options: ...)`. The fix is the `data:` label.
        try await client.storage
            .from(bucketName)
            .upload(
                path,
                data: imageData,
                options: .init(contentType: "image/jpeg")
            )

        // 4. Get the public URL
        let publicURL = try client.storage
            .from(bucketName)
            .getPublicURL(path: path)

        // 5. Insert the stack_submissions row (status = 'pending')
        let payload = StackSubmissionInsert(
            memberId: memberId.uuidString,
            eventId: eventId?.uuidString,
            imageURL: publicURL.absoluteString,
            status: "pending"
        )
        try await client
            .from("stack_submissions")
            .insert(payload)
            .execute()

        // 6. Fetch the inserted row to return the full StackSubmission
        let submissions: [StackSubmission] = try await client
            .from("stack_submissions")
            .select()
            .eq("image_url", value: publicURL.absoluteString)
            .limit(1)
            .execute()
            .value
        guard let submission = submissions.first else {
            throw StackSubmissionError.insertSucceededButRowMissing
        }
        return submission
    }

    // MARK: - One-shot fetch

    /// Fetch a single submission by id.
    func fetch(submissionId: UUID) async throws -> StackSubmission? {
        let submissions: [StackSubmission] = try await client
            .from("stack_submissions")
            .select()
            .eq("id", value: submissionId.uuidString)
            .limit(1)
            .execute()
            .value
        return submissions.first
    }

    /// Poll the submission until status is no longer 'pending'.
    /// Returns the final submission with detected_chips and
    /// calculated_value populated. Use this when Realtime isn't
    /// available (e.g., background fetch, testing).
    func pollUntilProcessed(
        submissionId: UUID,
        pollInterval: TimeInterval = 2.0,
        timeout: TimeInterval = 60.0
    ) async throws -> StackSubmission {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let submission = try await fetch(submissionId: submissionId),
               submission.status != .pending {
                return submission
            }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        throw StackSubmissionError.timeout
    }

    // MARK: - Subscription (polling-based, free-tier compatible)

    /// Subscribe to changes on the `stack_submissions` table for a
    /// specific event. Returns an `AsyncStream` of `StackSubmission`
    /// values.
    ///
    /// **Polling-based, not Realtime.** Polls every `pollInterval`
    /// seconds (default 3s). For a 6-player table the 3-second
    /// latency is imperceptible — the trade-off is no requirement
    /// for Supabase Realtime (which is a paid-tier feature on
    /// hosted Supabase). When/if the user upgrades, this method
    /// can be swapped to a Supabase Realtime channel for sub-100ms
    /// updates; the AsyncStream interface is the same.
    func subscribeToEvent(
        eventId: UUID,
        includeInitialSnapshot: Bool = true,
        pollInterval: TimeInterval = 3.0
    ) -> AsyncStream<StackSubmission> {
        AsyncStream { continuation in
            let task = Task {
                // Track the last-known state per submission so we
                // can detect changes (inserts, status changes,
                // vision-completed updates) and yield them to the
                // stream. This is how polling handles the same
                // insert + update events the Realtime channel
                // would.
                var lastKnown: [UUID: StackSubmission] = [:]

                // 1. Initial snapshot
                if includeInitialSnapshot {
                    do {
                        let initial: [StackSubmission] = try await client
                            .from("stack_submissions")
                            .select()
                            .eq("event_id", value: eventId.uuidString)
                            .order("created_at", ascending: true)
                            .execute()
                            .value
                        for s in initial {
                            lastKnown[s.id] = s
                            continuation.yield(s)
                        }
                    } catch {
                        // Continue with the stream even if initial
                        // snapshot fails
                    }
                }

                // 2. Polling loop
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                    do {
                        let all: [StackSubmission] = try await client
                            .from("stack_submissions")
                            .select()
                            .eq("event_id", value: eventId.uuidString)
                            .order("created_at", ascending: true)
                            .execute()
                            .value

                        for s in all {
                            if let previous = lastKnown[s.id] {
                                // Detect a meaningful change (status
                                // transition, vision-completed update,
                                // admin override)
                                if previous.status != s.status
                                    || previous.calculatedValue != s.calculatedValue
                                    || previous.detectedChips != s.detectedChips
                                    || previous.adminNotes != s.adminNotes {
                                    continuation.yield(s)
                                }
                            } else {
                                // New row
                                continuation.yield(s)
                            }
                            lastKnown[s.id] = s
                        }

                        // Drop rows that no longer exist (e.g., admin
                        // deleted a submission) from the cache.
                        let currentIds = Set(all.map { $0.id })
                        for id in lastKnown.keys where !currentIds.contains(id) {
                            lastKnown.removeValue(forKey: id)
                        }
                    } catch {
                        // Log and continue; the next poll will retry
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

// MARK: - Supabase payload structs

/// Payload for inserting a new `stack_submissions` row.
struct StackSubmissionInsert: Encodable {
    let memberId: String
    let eventId: String?
    let imageURL: String
    let status: String

    enum CodingKeys: String, CodingKey {
        case memberId = "member_id"
        case eventId = "event_id"
        case imageURL = "image_url"
        case status
    }
}

// MARK: - Errors

/// Errors thrown by the stack submission flow.
enum StackSubmissionError: Error, LocalizedError {
    case imageEncodingFailed
    case insertSucceededButRowMissing
    case submissionNotFound
    case timeout

    var errorDescription: String? {
        switch self {
        case .imageEncodingFailed:
            return "Failed to encode the photo."
        case .insertSucceededButRowMissing:
            return "Submission inserted but couldn't be read back."
        case .submissionNotFound:
            return "Submission not found."
        case .timeout:
            return "Vision is taking longer than expected. The House is patient."
        }
    }
}
