import SwiftUI

/// Connor's live settlement board. Shows all `stack_submissions`
/// for the active session. Connor can see each member's photo,
/// the detected value, the confidence score, and mark each
/// as confirmed / disputed / overridden.
///
/// The board is the heart of the post-settle experience —
/// it's where Felty narrates the outcomes in real time, and
/// where the final standings are computed.
struct LiveSettlementBoard: View {
    let session: Session
    @State private var submissions: [StackSubmission] = []
    @State private var members: [UUID: Member] = [:]
    @State private var isLoading = true
    @State private var subscriptionTask: Task<Void, Never>?

    private let stackService = StackSubmissionService()
    private let adminService = AdminService()

    var body: some View {
        List {
            Section {
                if isLoading {
                    HStack { ProgressView().controlSize(.small); Text("Loading…") }
                } else if submissions.isEmpty {
                    Text("No submissions yet. The House awaits.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Stack submissions")
            }

            ForEach(submissions) { submission in
                SubmissionRow(
                    submission: submission,
                    member: members[submission.memberId]
                )
            }

            if !submissions.isEmpty {
                Section {
                    let totalDetected = submissions.compactMap { $0.calculatedValue }.reduce(0, +)
                    HStack {
                        Text("Total CC at the table")
                        Spacer()
                        Text("\(totalDetected) CC")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.gold)
                    }
                } header: {
                    Text("Settlement totals")
                }
            }
        }
        .navigationTitle("Live Settlement")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadMembers()
            startSubscription()
        }
        .onDisappear {
            subscriptionTask?.cancel()
        }
    }

    private func loadMembers() async {
        do {
            let allMembers = try await adminService.listMembers()
            members = Dictionary(uniqueKeysWithValues: allMembers.map { ($0.id, $0) })
        } catch {
            // Best effort
        }
    }

    private func startSubscription() {
        subscriptionTask?.cancel()
        subscriptionTask = Task {
            for await submission in stackService.subscribeToEvent(eventId: session.id) {
                if !submissions.contains(where: { $0.id == submission.id }) {
                    submissions.append(submission)
                } else {
                    if let idx = submissions.firstIndex(where: { $0.id == submission.id }) {
                        submissions[idx] = submission
                    }
                }
                isLoading = false
            }
        }
    }
}

/// A single row in the settlement board.
struct SubmissionRow: View {
    let submission: StackSubmission
    let member: Member?

    var body: some View {
        HStack(spacing: 12) {
            // Photo thumbnail
            if let url = submission.imageURL, let imageURL = URL(string: url) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .empty:
                        ProgressView()
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    @unknown default:
                        EmptyView()
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "photo")
                    .frame(width: 56, height: 56)
                    .foregroundStyle(.secondary)
                    .background(.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(member?.name ?? "Unknown")
                    .font(.headline)
                HStack(spacing: 8) {
                    statusBadge
                    if let conf = submission.confidenceScore {
                        Text("\(Int(conf * 100))%")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let value = submission.calculatedValue {
                    Text("\(value) CC")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.gold)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusBadge: some View {
        let (label, color): (String, Color) = {
            switch submission.status {
            case .pending: return ("Pending", .orange)
            case .processed: return ("Confirmed", .green)
            case .disputed: return ("Disputed", .red)
            case .overridden: return ("Overridden", .yellow)
            }
        }()
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
