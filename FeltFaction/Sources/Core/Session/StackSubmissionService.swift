import Foundation
import Supabase
import UIKit

/// Service for the chip-stack submission flow. Members take a
/// photo of their end-of-night stack; the iOS app uploads it to
/// Supabase Storage and inserts a `stack_submissions` row. The
/// server-side vision (already in production per the existing
/// schema) processes the photo and updates `detected_chips`,
/// `calculated_value`, `confidence_score`, and `status` to
/// 'processed'. The iOS app polls (or subscribes via realtime)
/// for the result.
struct StackSubmissionService {
    let client: SupabaseClient
    let bucketName = "cashouts"

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    // MARK: - Upload + insert

    /// Upload a chip-stack photo and create the submission row.
    /// Returns the initial submission (status = 'pending'). The
    /// caller polls (or subscribes via realtime) for the vision
    /// result.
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
        try await client.storage
            .from(bucketName)
            .upload(
                path: path,
                file: imageData,
                options: .init(contentType: "image/jpeg")
            )

        // 4. Get the public URL
        let publicURL = try client.storage
            .from(bucketName)
            .getPublicURL(path: path)

        // 5. Insert the stack_submissions row (status = 'pending')
        let payload: [String: AnyJSON] = [
            "member_id": .string(memberId.uuidString),
            "event_id": eventId.map { .string($0.uuidString) } ?? .null,
            "image_url": .string(publicURL.absoluteString),
            "status": .string("pending"),
        ]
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

    // MARK: - Poll for vision result

    /// Poll the submission until status is no longer 'pending'.
    /// Returns the final submission with detected_chips and
    /// calculated_value populated.
    func pollUntilProcessed(
        submissionId: UUID,
        pollInterval: TimeInterval = 2.0,
        timeout: TimeInterval = 60.0
    ) async throws -> StackSubmission {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let submissions: [StackSubmission] = try await client
                .from("stack_submissions")
                .select()
                .eq("id", value: submissionId.uuidString)
                .limit(1)
                .execute()
                .value
            guard let submission = submissions.first else {
                throw StackSubmissionError.submissionNotFound
            }
            if submission.status != .pending {
                return submission
            }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        throw StackSubmissionError.timeout
    }

    // MARK: - Realtime subscription (preferred over polling)

    /// Subscribe to changes on the `stack_submissions` table for
    /// a specific event. Returns an `AsyncStream` of `StackSubmission`
    /// values. The caller can use this for the live settlement board
    /// instead of polling.
    func subscribeToEvent(
        eventId: UUID
    ) -> AsyncStream<StackSubmission> {
        // The actual subscription wiring uses Supabase's realtime
        // channel API. This is the v1 entry point; the full
        // implementation lands in Phase 1.4 (live settlement board).
        AsyncStream { continuation in
            // Stub: poll every 3s as a fallback
            let task = Task {
                var lastSeenIds: Set<UUID> = []
                while !Task.isCancelled {
                    do {
                        let submissions = try await client
                            .from("stack_submissions")
                            .select()
                            .eq("event_id", value: eventId.uuidString)
                            .order("created_at", ascending: true)
                            .execute()
                            .value as [StackSubmission]
                        for s in submissions where !lastSeenIds.contains(s.id) {
                            lastSeenIds.insert(s.id)
                            continuation.yield(s)
                        }
                    } catch {
                        // Log and continue
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

// MARK: - Errors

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
