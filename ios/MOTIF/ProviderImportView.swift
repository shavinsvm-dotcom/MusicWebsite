import SwiftUI

struct ProviderImportView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var isWorking = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("SoundCloud or YouTube link", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } footer: {
                    Text("SoundCloud is the reliable path. YouTube extraction is experimental and may fail when YouTube requires a browser session. The track downloads for personal offline listening.")
                }

                if let message {
                    Section {
                        Text(message)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        add()
                    } label: {
                        HStack(spacing: 8) {
                            if isWorking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(isWorking ? "Resolving…" : "Add and Download")
                        }
                    }
                    .disabled(isWorking || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Add from Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func add() {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalized), url.host != nil else {
            message = "That doesn’t look like a link."
            return
        }

        isWorking = true
        message = nil

        Task {
            do {
                let metadata = try await ProviderResolver.shared.metadata(for: url)
                // Prove a playable stream exists before creating a library row.
                // YouTube often refuses extraction; a dead row is worse than
                // an immediate error in this sheet.
                _ = try await ProviderResolver.shared.stream(for: metadata.track)
                _ = library.addProviderTrack(metadata)
                library.enqueueDownload(metadata.track)
                dismiss()
            } catch {
                message = error.localizedDescription
                isWorking = false
            }
        }
    }
}
