import CryptoKit
import Foundation
import SwiftUI
import UIKit

// MARK: - Disk image cache (batch 27)
//
// Two-level image cache beside the JSON snapshot cache (DiskCache,
// batch 25): an in-memory NSCache plus raw image bytes on disk, so a
// cold start no longer re-downloads every cover. Batch 25 cached only
// the JSON data — the titles came back instantly while every cover
// popped in one by one over the network, which is what this fixes.
//
// Keys are the SHA-256 hex of the image URL, so any http(s) URL maps
// to one flat file and can never escape the directory. Nothing here
// is account-scoped: covers, avatars and banners are public
// catalogue data, and the same bytes are shared by every view that
// shows them (home cards, player cover, mini player, history,
// library, comments, anchor, lock-screen artwork, ambient colour).
// Failures are silent — a miss just falls through to the network,
// and a bad or stale file is deleted and re-fetched, never surfaced.

enum DiskImageCache {
    /// Cap for the whole image directory. Covers are ~50–200 KB, so
    /// this holds several hundred albums; the least-recently-used
    /// files go first when the cap is hit.
    private static let maxTotalBytes: Int64 = 200 * 1024 * 1024
    /// A cached file older than this is treated as a miss and
    /// re-downloaded (covers do change when an album is re-issued).
    private static let maxAge: TimeInterval = 30 * 24 * 3600

    private static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    /// Serial queue for disk writes, touches and pruning, so a
    /// concurrent read can never race a delete.
    private static let ioQueue = DispatchQueue(
        label: "xmgo.image-cache", qos: .utility)

    private static var directory: URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("xmgo-image-cache", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(for url: URL) -> URL? {
        guard let dir = directory else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    private static func cost(of image: UIImage) -> Int {
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        let scale = image.scale
        return Int(image.size.width * scale * image.size.height * scale * 4)
    }

    /// True when the file exists and is younger than maxAge; a stale
    /// file is removed opportunistically.
    private static func fresh(_ file: URL) -> Bool {
        guard let mtime = try? FileManager.default.attributesOfItem(
            atPath: file.path)[.modificationDate] as? Date else { return false }
        if Date().timeIntervalSince(mtime) > maxAge {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        return true
    }

    /// Bump the modification date so a file that is still being
    /// shown is not evicted as the oldest (LRU approximation).
    private static func touch(_ file: URL) {
        ioQueue.async {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: file.path)
        }
    }

    /// Synchronous memory hit only, for view init / task start.
    /// Batch 63: the disk read + full-size decode used to run
    /// here, on the main thread, inside view init — anchor
    /// avatars are large originals, so scrolling the
    /// following list decoded a big bitmap per row on the
    /// render path and dropped frames (device, 2026-12-15;
    /// subscriptions stayed smooth because album covers are
    /// small API thumbnails, mostly pre-cached). Disk work
    /// now happens in load(), downsampled off the main
    /// thread; a memory miss here just shows the placeholder
    /// until load() lands.
    static func cachedImage(for url: URL?, maxPixel: Int = 512) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: memoryKey(url, maxPixel))
    }

    private static func memoryKey(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(url.absoluteString)#\(maxPixel)" as NSString
    }

    /// Decodes image data downsampled to maxPixel on the long
    /// edge, with the bitmap decoded immediately (so first
    /// display never pays the decode). Falls back to a plain
    /// decode when the thumbnail path fails.
    private static func downsampledImage(from data: Data,
                                         maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return UIImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }

    /// Raw bytes, memory/disk first, network otherwise. Shared by
    /// the ambient-colour extractor and the lock-screen artwork,
    /// which need Data rather than a UIImage.
    static func data(for url: URL?) async -> Data? {
        guard let url else { return nil }
        if let file = fileURL(for: url),
           let data = try? Data(contentsOf: file),
           fresh(file) {
            touch(file)
            return data
        }
        return await fetchData(url)
    }

    /// Memory → disk → network, in that order, decoded
    /// downsampled to maxPixel off the main thread. Returns
    /// nil when the URL is nil, the download fails, the
    /// status is not 2xx, or the bytes do not decode.
    static func load(url: URL?, maxPixel: Int = 512) async -> UIImage? {
        guard let url else { return nil }
        if let hit = cachedImage(for: url, maxPixel: maxPixel) { return hit }
        let data: Data?
        if let file = fileURL(for: url),
           let disk = try? Data(contentsOf: file),
           fresh(file) {
            touch(file)
            data = disk
        } else {
            data = await fetchData(url)
        }
        guard let data else { return nil }
        let image = await Task.detached(priority: .userInitiated) {
            downsampledImage(from: data, maxPixel: maxPixel)
        }.value
        guard let image else { return nil }
        memory.setObject(
            image, forKey: memoryKey(url, maxPixel), cost: cost(of: image))
        return image
    }

    /// Downloads, validates and stores. Only decodable 2xx images
    /// reach the disk, so an error page can never poison the cache.
    private static func fetchData(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              UIImage(data: data) != nil else { return nil }
        ioQueue.async { store(data, for: url) }
        return data
    }

    private static func store(_ data: Data, for url: URL) {
        guard let file = fileURL(for: url) else { return }
        try? data.write(to: file, options: [.atomic])
        prune()
    }

    /// Batch 31: total bytes of the image files (0 when the
    /// directory is missing), for the account page's storage rows.
    static func totalSize() -> Int64 {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return 0 }
        var total: Int64 = 0
        for name in names {
            let file = dir.appendingPathComponent(name)
            if let size = try? FileManager.default.attributesOfItem(
                atPath: file.path)[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    /// Batch 31: drops every image file and empties the memory
    /// cache. Only touches this cache's own directory — never the
    /// Keychain and never UserDefaults settings. Callers run this
    /// off the main thread (the directory can hold hundreds of
    /// files under its 200 MB cap).
    static func clearAll() {
        memory.removeAllObjects()
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
        for name in names {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Drops expired files, then the least-recently-used files until
    /// the directory is back under the cap. Runs on ioQueue only.
    private static func prune() {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: dir.path) else { return }
        let now = Date()
        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var total: Int64 = 0
        for name in names {
            let file = dir.appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(
                    atPath: file.path),
                  let size = attrs[.size] as? NSNumber,
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            if now.timeIntervalSince(mtime) > maxAge {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            total += size.int64Value
            entries.append((file, size.int64Value, mtime))
        }
        guard total > maxTotalBytes else { return }
        for entry in entries.sorted(by: { $0.mtime < $1.mtime }) {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
            if total <= maxTotalBytes { break }
        }
    }
}

// MARK: - Cached image view

/// Drop-in replacement for the AsyncImage cover pattern used across
/// the app: the cached image shows synchronously when it is already
/// on disk (cold start), otherwise the caller's placeholder stands
/// in while the download runs — same placeholder, same frame, same
/// corner radius as before, only the source changes.
struct CachedImage<Placeholder: View>: View {
    let url: URL?
    let contentMode: ContentMode
    /// Long-edge decode cap (batch 63): rows pass a small
    /// value so scrolling never decodes full-size originals.
    let maxPixel: Int
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL?, contentMode: ContentMode = .fill,
         maxPixel: Int = 512,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.contentMode = contentMode
        self.maxPixel = maxPixel
        self.placeholder = placeholder
        _image = State(initialValue: DiskImageCache.cachedImage(for: url, maxPixel: maxPixel))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            if let hit = DiskImageCache.cachedImage(for: url, maxPixel: maxPixel) {
                image = hit
                return
            }
            image = nil
            image = await DiskImageCache.load(url: url, maxPixel: maxPixel)
        }
    }
}
