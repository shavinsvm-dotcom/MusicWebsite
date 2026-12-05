import SwiftUI

/// The small circle in the top corner opens this: who is listening, what this
/// device has collected, and one optional Google account.
struct ProfileView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = ProfileStore.shared

    @State private var isWorking = false
    @State private var errorMessage: String?

    private var plays: Int {
        library.playCounts.values.reduce(0, +)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    identity
                    stats
                    googleSection
                    privacyNote
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Identity

    private var identity: some View {
        HStack(spacing: 16) {
            avatar
                .frame(width: 76, height: 76)

            VStack(alignment: .leading, spacing: 4) {
                Text(profile.account?.name ?? "Listener")
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.5)
                    .lineLimit(1)

                Text(profile.account?.email ?? "Not signed in")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let account = profile.account {
                    Text("Signed in \(account.signedInAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("Your library lives on this device.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let pictureURL = profile.account?.pictureURL {
            AsyncImage(url: pictureURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    avatarFallback
                }
            }
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
            .accessibilityLabel(profile.account?.name ?? "Listener")
        } else {
            avatarFallback
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                }
        }
    }

    private var avatarFallback: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.primary.opacity(0.86),
                    Color.primary.opacity(0.52)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Text(profile.account?.initial ?? "L")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Color(uiColor: .systemBackground))
        }
    }

    // MARK: - Stats

    private var stats: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Listening")

            HStack(spacing: 10) {
                statTile(value: library.tracks.count, label: "Songs")
                statTile(value: library.playlists.count, label: "Playlists")
                statTile(value: plays, label: "Plays")
            }
        }
    }

    private func statTile(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value.formatted())
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(value) \(label)")
    }

    // MARK: - Google

    private var googleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Account")

            if profile.isSignedIn {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Text("Connected with Google")
                            .font(.system(size: 13, weight: .medium))
                    }

                    GlassActionButton(
                        title: "Sign Out",
                        systemImage: "rectangle.portrait.and.arrow.right",
                        accessibilityLabel: "Sign out of Google"
                    ) {
                        profile.signOut()
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                }
            } else if GoogleAuth.isConfigured {
                VStack(alignment: .leading, spacing: 12) {
                    LiltPrimaryButton(
                        title: isWorking ? "Opening Google…" : "Sign in with Google",
                        systemImage: "person.crop.circle",
                        isEnabled: !isWorking,
                        accessibilityLabel: "Sign in with Google"
                    ) {
                        signIn()
                    }

                    Text("Signing in is optional. Your library, downloads and listening history stay on this device.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                setupNote
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var setupNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Google sign-in needs one setup step.")
                .font(.system(size: 13, weight: .semibold))

            Text("Create an iOS OAuth client in Google Cloud Console, add its client ID as MOTIFGoogleClientID in ios/Support/Info.plist, and add the reversed client ID as a CFBundleURLSchemes entry. The app never ships a client secret.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        }
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)

            Text("Google is used only for your name, email and photo. The identity token is stored in this device’s Keychain and can be removed at any time by signing out.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @MainActor
    private func signIn() {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil

        Task {
            defer { isWorking = false }
            do {
                let result = try await GoogleAuth.signIn()
                profile.save(account: result.account, idToken: result.idToken)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
