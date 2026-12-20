import SwiftUI

/// Bottone + avanzamento per i segnaposto remoti, isolato in vista propria così
/// solo il badge si ridisegna ai tick di avanzamento e non tutta la cella.
#if !os(tvOS)
struct RemoteDownloadControl: View {
    @ObservedObject var comic: ComicEntity
    @ObservedObject private var downloads = DownloadManager.shared
    /// Briefly true when the download that was running here has just finished.
    @State private var showsDoneTick = false

    var body: some View {
        Group {
            if showsDoneTick {
                downloadBadge(image: "checkmark.circle.fill")
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
            if comic.isRemotePlaceholder, let key = comic.sourceRelativePath {
                if let item = downloads.item(forKey: key) {
                    LiveDownloadProgress(item: item)
                } else {
                    Button(action: startDownload) {
                        downloadBadge(image: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Scarica senza aprire")
                }
            } else if let url = cloudURL, LibraryStorage.isPendingDownload(url) {
                // Stessa UX per iCloud: prima l'avanzamento viveva solo nella
                // schermata Download, sulla copertina restava l'icona statica.
                if let item = downloads.item(forKey: url.path) {
                    LiveDownloadProgress(item: item)
                } else {
                    Button(action: startCloudDownload) {
                        downloadBadge(image: "icloud.and.arrow.down")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Scarica da iCloud senza aprire")
                }
            }
        }
        .animation(SafeComicResults.changeAnimation, value: comic.isRemotePlaceholder)
        .animation(SafeComicResults.changeAnimation, value: isDownloading)
        .animation(SafeComicResults.changeAnimation, value: showsDoneTick)
        // Remote comic: the placeholder turns into the real file once the download is over.
        .onChange(of: comic.isRemotePlaceholder) { wasPlaceholder, isPlaceholder in
            if wasPlaceholder, !isPlaceholder { flashDoneTick() }
        }
    }

    private var isDownloading: Bool {
        if let key = comic.sourceRelativePath, downloads.item(forKey: key) != nil { return true }
        if let url = cloudURL, downloads.item(forKey: url.path) != nil { return true }
        return false
    }

    private func flashDoneTick() {
        showsDoneTick = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            showsDoneTick = false
        }
    }

    private var cloudURL: URL? {
        guard !comic.isRemotePlaceholder, comic.relativePath != nil else { return nil }
        return comic.fileURL
    }

    private func downloadBadge(image: String) -> some View {
        Image(systemName: image)
            .font(.title2)
            .foregroundColor(.white)
            .padding(6)
            .background(Color.black.opacity(0.6))
            .clipShape(Circle())
            .padding(6)
    }

    private func startDownload() {
        ComicDownloadService.downloadIfNeeded(comic: comic)
    }

    private func startCloudDownload() {
        guard let url = cloudURL else { return }
        ComicDownloadService.downloadIfNeeded(title: comic.title ?? "Fumetto", at: url)
    }
}

struct LiveDownloadProgress: View {
    @ObservedObject var item: DownloadItem

    var body: some View {
        Group {
            if item.fractionCompleted > 0 {
                ProgressView(value: item.fractionCompleted)
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.circular)
        .tint(.white)
        .padding(8)
        .background(Color.black.opacity(0.6))
        .clipShape(Circle())
        .padding(6)
        .animation(.linear(duration: 0.25), value: item.fractionCompleted)
        .transition(.scale(scale: 0.3).combined(with: .opacity))
        .accessibilityLabel("Download in corso")
    }
}
#endif
