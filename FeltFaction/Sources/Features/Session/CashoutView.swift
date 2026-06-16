import SwiftUI
import PhotosUI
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
    @State private var selectedItem: PhotosPickerItem?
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
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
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
                PhotosPicker(
                    selection: $selectedItem,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label("Choose from Library", systemImage: "photo.on.rectangle")
                }
                Button {
                    showCamera = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            } header: {
                Text("Capture")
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
                        LabeledContent("Detected value") {
                            Text("\(value) CC")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.gold)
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
        .onChange(of: selectedItem) { _, newItem in
            Task {
                if let newItem, let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    self.capturedImage = image
                }
            }
        }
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
