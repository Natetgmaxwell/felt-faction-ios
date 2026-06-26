import SwiftUI
import UIKit

/// The cashout view. Members photo their end-of-night chip stack;
/// the photo is uploaded to Supabase Storage and submitted as a
/// `stack_submissions` row. The server-side vision (existing in
/// production) processes the photo and populates detected_chips +
/// calculated_value + confidence_score. The iOS app polls for
/// the result and shows the final P&L.
struct CashoutView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: SessionViewModel
    @State private var capturedImage: UIImage?
    @State private var showCamera = false
    @Environment(\.dismiss) private var dismiss

    init(member: Member, session: Session) {
        _viewModel = State(initialValue: SessionViewModel(member: member, session: session))
    }

    var body: some View {
        Form {
            Section {
                if let image = capturedImage {
                    // 2026-06-18 v13: the chips-stacking
                    // micro-interaction. When the photo
                    // is captured, 5 chip icons appear
                    // one by one with a staggered scale
                    // + opacity transition. The visual
                    // metaphor is "the chips are being
                    // dispensed to the House for
                    // counting". The animation runs once
                    // on photo capture (triggered by
                    // `image != nil` going from false
                    // to true via the .animation
                    // modifier).
                    VStack(spacing: 8) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 300)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        HStack(spacing: 4) {
                            ForEach(0..<5, id: \.self) { i in
                                Image(systemName: "circle.hexagongrid.fill")
                                    .font(.title3)
                                    .foregroundStyle(.gold)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .animation(
                            .spring(response: 0.3, dampingFraction: 0.6).delay(0.05),
                            value: image
                        )
                    }
                } else {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 48))
                                .foregroundStyle(.gold)
                            Text("Photo your chip stack")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 40)
                        Spacer()
                    }
                }
            } header: {
                Text("End-of-night stack")
            } footer: {
                Text("The House counts. The vision system computes your P&L. You can dispute the result before finalize.")
            }

            Section {
                Button {
                    showCamera = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            } header: {
                Text("Capture")
            } footer: {
                Text("Live camera only — pick a fresh photo each time. Center the stack in the frame, make sure all chips are visible, and avoid shadows on the chip faces. The House counts.")
            }

            if let error = viewModel.lastError {
                Section {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }

            if let submission = viewModel.latestSubmission {
                Section {
                    LabeledContent("Status") {
                        statusBadge(submission.status)
                    }
                    if let value = submission.calculatedValue {
                        // 2026-06-18 v13: the "Settle the
                        // Table" micro-interaction. When
                        // the vision returns the calculated
                        // value, the number does a
                        // satisfying spring bounce
                        // (the user's design: "playful
                        // and encouraging animations").
                        // On transition to .processed, a
                        // .heavy haptic burst fires (the
                        // "the chips are counted"
                        // confirmation).
                        LabeledContent("Detected value") {
                            HStack(spacing: 2) {
                                Text("\(value)")
                                    .font(.system(.title2, design: .rounded).weight(.bold))
                                    .foregroundStyle(.gold)
                                    // Codified house spring (Layer 0).
                                    // Was `.spring(response: 0.5,
                                    // dampingFraction: 0.55)` — that's
                                    // the *standings* spring, not the
                                    // "value landed" spring. A vision
                                    // result reveal is a value-landed
                                    // beat; chipSettle matches the
                                    // buy-in counter and settlement
                                    // reveal (same house language).
                                    .contentTransition(.numericText())
                                    .animation(FeltMotion.chipSettle, value: value)
                                Text("CC")
                                    .font(.headline)
                                    .foregroundStyle(.gold.opacity(0.7))
                            }
                            .onAppear {
                                // P1: `cashConfirm` on the vision
                                // result reveal. The heavy, clean
                                // thunk that says "the chips are
                                // counted." The same pattern the
                                // buy-in confirm and the settlement
                                // reveal use — one vocabulary across
                                // the whole "value landed" family.
                                if submission.status == .processed {
                                    FeltHaptics.shared.play(.cashConfirm)
                                }
                            }
                        }
                    }
                    if let conf = submission.confidenceScore {
                        LabeledContent("Confidence") {
                            Text("\(Int(conf * 100))%")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if submission.status == .processed {
                        Button(role: .destructive) {
                            Task { await viewModel.disputeCashout() }
                        } label: {
                            Label("Dispute", systemImage: "exclamationmark.bubble")
                        }
                    }
                } header: {
                    Text("Vision result")
                }
            }

            if let message = viewModel.feltyMessage {
                Section {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.gold)
                        .padding(.vertical, 4)
                } header: {
                    Text("Felty")
                }
            }

            if capturedImage != nil && viewModel.latestSubmission == nil {
                Section {
                    Button {
                        Task {
                            guard let image = capturedImage else { return }
                            await viewModel.submitCashout(image: image)
                        }
                    } label: {
                        if viewModel.isSubmitting {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(viewModel.phase == .awaitingVision ? "The House is counting…" : "Submitting…")
                            }
                        } else {
                            Label("Submit for Vision", systemImage: "paperplane")
                        }
                    }
                    .disabled(viewModel.isSubmitting)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Cash Out")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showCamera) {
            ImagePicker(sourceType: .camera) { image in
                self.capturedImage = image
            }
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: StackSubmission.Status) -> some View {
        let (label, color): (String, Color) = {
            switch status {
            case .pending: return ("Pending", .orange)
            case .processed: return ("Confirmed", .green)
            case .disputed: return ("Disputed", .red)
            case .overridden: return ("Overridden", .yellow)
            }
        }()
        Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - UIImagePickerController wrapper for camera

struct ImagePicker: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onImage: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = sourceType
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onImage: onImage) }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onImage: (UIImage) -> Void
        init(onImage: @escaping (UIImage) -> Void) { self.onImage = onImage }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            if let image = info[.originalImage] as? UIImage {
                onImage(image)
            }
            picker.dismiss(animated: true)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}
