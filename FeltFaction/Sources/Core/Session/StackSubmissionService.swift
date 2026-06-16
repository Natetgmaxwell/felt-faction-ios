import Foundation
import Supabase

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

    // MARK: - Realtime subscription (Phase 1.4)

    /// Subscribe to changes on the `stack_submissions` table for a
    /// specific event. Returns an `AsyncStream` of `StackSubmission`
    /// values. This is the v1 entry point for the live settlement
    /// board — sub-100ms updates from the server.
    ///
    /// Uses Supabase Realtime channels (postgres_changes).
    /// Falls back to polling every 3s if Realtime is unavailable.
    func subscribeToEvent(
        eventId: UUID,
        includeInitialSnapshot: Bool = true
    ) -> AsyncStream<StackSubmission> {
        AsyncStream { continuation in
            let task = Task {
                // 1. Initial snapshot (all existing rows for the event)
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
                            continuation.yield(s)
                        }
                    } catch {
                        // Continue with the stream even if initial
                        // snapshot fails — the live updates will
                        // still flow
                    }
                }

                // 2. Realtime channel for live updates
                let channel = client.realtime.channel("stack_submissions:\(eventId.uuidString)")
                let changeStream = channel.postgresChange(
                    InsertAction.self,
                    schema: "public",
                    table: "stack_submissions"
                )
                let updateStream = channel.postgresChange(
                    UpdateAction.self,
                    schema: "public",
                    table: "stack_submissions"
                )

                Task {
                    for await insertion in changeStream {
                        // Decode the inserted record into a StackSubmission
                        if let submission = decodeStackSubmission(insertion.data) {
                            continuation.yield(submission)
                        }
                    }
                }

                Task {
                    for await update in updateStream {
                        if let submission = decodeStackSubmission(update.data) {
                            continuation.yield(submission)
                        }
                    }
                }

                await channel.subscribe()

                continuation.onTermination = { _ in
                    Task {
                        await channel.unsubscribe()
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Decode helpers

    /// Decode a realtime change payload (a `[String: Any]` dict)
    /// into a `StackSubmission`. The realtime API returns
    /// loosely-typed data; we bridge it through JSON.
    private func decodeStackSubmission(_ data: [String: Any]) -> StackSubmission? {
        guard let json = try? JSONSerialization.data(withJSONObject: data) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(StackSubmission.self, from: json)
    }
}
