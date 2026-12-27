import SwiftUI
import UIKit

/// Plate thumbnails of 3MF projects (Home's recent projects), read off the main thread with a
/// coordinated read and cached by path and modification date.
@MainActor
final class ProjectThumbnails {
    static let shared = ProjectThumbnails()
    private let cache = NSCache<NSString, UIImage>()
    private var misses: Set<String> = []

    func image(for url: URL) async -> UIImage? {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(date)"
        if let image = cache.object(forKey: key as NSString) { return image }
        if misses.contains(key) { return nil }
        // A project iCloud hasn't downloaded keeps its icon (a thumbnail is no reason to download it),
        // and isn't recorded as a miss: it gets its thumbnail once it is downloaded.
        if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           status != .current { return nil }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            var data: Data?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &error) { data = ThreeMFThumbnail.png(at: $0) }
            return data.flatMap { UIImage(data: $0) }
        }.value
        if let image { cache.setObject(image, forKey: key as NSString) } else { misses.insert(key) }
        return image
    }
}

/// A project's plate thumbnail, or the cube icon while loading and for files without one.
struct ProjectThumbnailView: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(6)
                    .accessibilityIdentifier("project-thumbnail")
            } else {
                Image(systemName: "cube.transparent").font(.system(size: 30)).foregroundStyle(Theme.accent.opacity(0.7))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: url) {
            image = nil
            if let url { image = await ProjectThumbnails.shared.image(for: url) }
        }
    }
}
