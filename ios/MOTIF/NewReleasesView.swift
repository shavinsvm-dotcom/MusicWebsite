import SwiftUI

/// New albums pulled from Deezer's public catalogue. Tapping one opens the
/// catalog search for that release.
struct NewReleasesView: View {
    var onSearch: (String) -> Void

    @State private var releases: [NewRelease] = []
    @State private var isLoading = true

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if isLoading && releases.isEmpty {
                    CatalogLoadingView()
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                } else if releases.isEmpty {
                    Text("New releases are unavailable right now. Pull to refresh.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(releases) { release in
                            Button {
                                onSearch("\(release.artist) \(release.title)")
                            } label: {
                                NewReleaseTile(release: release)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97))
                            .accessibilityLabel("\(release.title), \(release.artist)")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 120)
                }
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .refreshable {
                await load()
            }
            .navigationTitle("New releases")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .task {
                await load()
            }
        }
    }

    private func load() async {
        let next = await NewReleasesStore.shared.releases()
        releases = next
        isLoading = false
    }
}

private struct NewReleaseTile: View {
    let release: NewRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    MotifCover(
                        title: release.title,
                        artist: release.artist,
                        album: release.title,
                        card: true,
                        suppliedArtwork: release.artworkURL
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)

            Text(release.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(release.artist)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
