import Foundation
import Supabase
import UIKit

/// Service for the chip-stack submission flow. Members take a
/// photo of their end-of-night stack; the iOS app POSTs the
/// photo + member identity to the `submit-stack-upload`
/// Supabase Edge Function. The function uploads the JPEG to
/// the `cashouts` Storage bucket (via service role, bypassing
/// Storage RLS) and inserts a `stack_submissions` row (also
/// via service role, bypassing table RLS). The
/// `invoke_process_stack_vision` AFTER INSERT trigger
/// (defined in migration 20260628_0012) then kicks off the
/// MiniMax vision call, which populates `detected_chips`,
/// `calculated_value`, `confidence_score`, and updates
/// `status` to 'processed'. The iOS app subscribes via
/// Supabase Realtime (Phase 1.4) for sub-100ms updates on
/// the live board.
struct StackSubmissionService {
    let client: SupabaseClient

    init(client: SupabaseClient = AppSupabase.client) {
        self.client = client
    }

    // MARK: - Upload + insert (single round-trip via Edge Function)

    /// Submit a chip-stack photo for vision processing.
    /// Single round-trip to the `submit-stack-upload` Edge
    /// Function, which uploads the JPEG to Storage AND
    /// inserts the `stack_submissions` row via service role.
    /// Returns the initial submission (status = 'pending').
    /// The caller subscribes via Realtime (or the polling
    /// helper below) for the vision result.
    ///
    /// **2026-06-30 unified write path.** Previously the
    /// iOS app did two round-trips: (a)
    /// `client.storage.from("cashouts").upload(...)` then
    /// (b) `POST /functions/v1/submit-stack`. The first
    /// call hit "new row violates row-level security
    /// policy" inside Storage RLS because
    /// `auth.uid()` is NULL for iOS-SDK client calls
    /// (per `concepts/diag-full-jwt-empty-jwt-context-
    /// confirmed`). The new path: iOS posts the raw
    /// JPEG bytes to one Edge Function; the function
    /// uploads + inserts in two DB calls (Storage API
    /// + from(...).insert()) both with the service
    /// role key, bypassing both RLS gates.
    func submit(
        image: UIImage,
        memberId: UUID,
        eventId: UUID?
    ) async throws -> StackSubmission {
        // 1. Compress to JPEG (the vision system accepts JPEG)
        guard let imageData = image.jpegData(compressionQuality: 0.85) else {
            throw StackSubmissionError.imageEncodingFailed
        }

        // 2. Get the user's access token (persisted to Keychain
        //    by the iOS SDK; used by the Edge Function to
        //    identify the member via the JWT `sub` claim)
        let session = try await client.auth.session

        // 3. Build the POST body: base64-encoded JPEG + member
        //    identity + optional event. Base64 inflates by
        //    ~33% but cashout JPEGs at q=0.85 are well under
        //    the 6MB Edge Function request body limit.
        var requestBody: [String: String] = [
            "image_bytes": imageData.base64EncodedString(),
            "status": "pending",
            "access_token": session.accessToken,
        ]
        if let eventId {
            requestBody["event_id"] = eventId.uuidString
        }

        // 4. POST to the Edge Function
        let supabaseURL = BuildConfig.supabaseURL
        guard let url = URL(string: "\(supabaseURL)/functions/v1/submit-stack-upload") else {
            throw StackSubmissionError.edgeFunctionURLInvalid
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The Supabase Edge Function gateway parses the Authorization
        // header strictly — it must be "Bearer <token>", not bare "<token>".
        // Without the scheme, the platform returns
        // `code: UNAUTHORIZED_INVALID_JWT_FORMAT` ("Auth header is not
        // 'Bearer {token}'") and never invokes the function body.
        // The same Bearer-prefixed token is sent in the JSON body as
        // `access_token` for the function's own JWT decode.
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        // The apikey header is required for Supabase Edge Functions
        // (per the Supabase docs — it's the platform-level auth token)
        request.setValue(BuildConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw StackSubmissionError.edgeFunctionInvalidResponse
        }
        if httpResponse.statusCode != 200 {
            let bodyText = String(data: data, encoding: .utf8) ?? "<no body>"
            throw StackSubmissionError.edgeFunctionHTTPError(
                statusCode: httpResponse.statusCode,
                body: bodyText
            )
        }

        // 5. Parse the response and fetch the inserted row. The
        //    function returns the submission_id and image_url;
        //    we fetch the full row by image_url so the caller
        //    gets the full StackSubmission struct (matches the
        //    prior contract).
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let submissionIdString = parsed["submission_id"] as? String,
              let submissionId = UUID(uuidString: submissionIdString)
        else {
            throw StackSubmissionError.edgeFunctionInvalidResponse
        }

        let submissions: [StackSubmission] = try await client
            .from("stack_submissions")
            .select()
            .eq("id", value: submissionId.uuidString)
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

// MARK: - Errors

/// Errors thrown by the stack submission flow.
enum StackSubmissionError: Error, LocalizedError {
    case imageEncodingFailed
    case insertSucceededButRowMissing
    case submissionNotFound
    case timeout
    case edgeFunctionURLInvalid
    case edgeFunctionInvalidResponse
    case edgeFunctionHTTPError(statusCode: Int, body: String)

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
        case .edgeFunctionURLInvalid:
            return "The Edge Function URL is malformed."
        case .edgeFunctionInvalidResponse:
            return "The Edge Function returned an invalid response."
        case .edgeFunctionHTTPError(let statusCode, let body):
            return "Edge Function returned HTTP \(statusCode): \(body)"
        }
    }
}
