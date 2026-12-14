import Foundation
import Observation

// MARK: - Update check (batch 35)
//
// Checks the public fork's GitHub Releases for a newer build and
// downloads its IPA. iOS never lets a sideloaded app install its own
// update, so this stops at "download + hand the file to the signing
// tool via the share sheet" — the signing step stays with LcSign /
// SideKite. Everything here is best-effort: GitHub is unreachable
// from some networks, and a failed check must never nag.

/// One published release, reduced to what the update page shows.
struct AppRelease: Codable, Equatable {
    /// Marketing version from the tag, e.g. "0.6.3".
    var version: String
    /// CI run number from the tag, e.g. 97.
    var build: Int
    /// Full tag, e.g. "v0.6.3-97".
    var tag: String
    var publishedAt: Date?
    /// Release notes; empty until CI starts writing them.
    var notes: String
    var pageURL: URL
    /// Direct IPA asset URL, nil if the release carries no IPA.
    var ipaURL: URL?
    var ipaSize: Int64?

    var displayText: String { "\(version) (\(build))" }
}

@MainActor
@Observable
final class UpdateStore {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        case failed(String)
    }

    enum DownloadPhase: Equatable {
        case idle
        case downloading(progress: Double)
        case finished(URL)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var downloadPhase: DownloadPhase = .idle

    /// The newest release the last successful check saw, restored
    /// from disk at launch so the account row can flag an update
    /// before the first network round-trip finishes.
    private(set) var latestRelease: AppRelease?

    private let downloader = IPADownloader()
    private static let lastCheckKey = "xmgo.update.lastCheck.v1"
    private static let lastReleaseKey = "xmgo.update.lastRelease.v1"
    private static let autoCheckInterval: TimeInterval = 6 * 3600

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.lastReleaseKey),
           let release = try? JSONDecoder().decode(AppRelease.self, from: data) {
            latestRelease = release
            phase = Self.isNewer(release) ? .available(release) : .upToDate
        }
        downloader.onProgress = { [weak self] progress in
            Task { @MainActor in
                guard let self, case .downloading = self.downloadPhase else { return }
                self.downloadPhase = .downloading(progress: progress)
            }
        }
        downloader.onFinish = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let url):
                    self.downloadPhase = .finished(url)
                case .failure(let error):
                    if (error as? URLError)?.code == .cancelled {
                        self.downloadPhase = .idle
                    } else {
                        self.downloadPhase = .failed("下载失败，请检查网络后重试。")
                    }
                }
            }
        }
    }

    // MARK: - Current build

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    static var currentDisplayText: String { "\(currentVersion) (\(currentBuild))" }

    private static func isNewer(_ release: AppRelease) -> Bool {
        let remote = release.version.split(separator: ".").map { Int($0) ?? 0 }
        let local = currentVersion.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(remote.count, local.count) {
            let r = i < remote.count ? remote[i] : 0
            let l = i < local.count ? local[i] : 0
            if r != l { return r > l }
        }
        return release.build > currentBuild
    }

    // MARK: - Checking

    /// Launch-time check: silent, throttled, failures swallowed.
    func checkIfNeeded() {
        if let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < Self.autoCheckInterval {
            return
        }
        Task { await check(manual: false) }
    }

    func check(manual: Bool) async {
        if case .checking = phase { return }
        phase = .checking
        do {
            let release = try await Self.fetchLatestRelease()
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            if let data = try? JSONEncoder().encode(release) {
                UserDefaults.standard.set(data, forKey: Self.lastReleaseKey)
            }
            latestRelease = release
            phase = Self.isNewer(release) ? .available(release) : .upToDate
        } catch {
            // A silent launch check must not leave an error state
            // behind; only a manual check reports failure.
            phase = manual ? .failed(Self.message(for: error)) : .idle
        }
    }

    private static func message(for error: Error) -> String {
        if let updateError = error as? UpdateError {
            switch updateError {
            case .rateLimited: return "检查太频繁了，请稍后再试。"
            case .badResponse: return "暂时查不到更新信息，请稍后再试。"
            }
        }
        return "检查失败，请检查网络后重试。"
    }

    private enum UpdateError: Error {
        case rateLimited
        case badResponse
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            var name: String
            var browserDownloadURL: URL
            var size: Int64
            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size
            }
        }
        var tagName: String
        var publishedAt: Date?
        var body: String?
        var htmlURL: URL
        var assets: [Asset]
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case publishedAt = "published_at"
            case body
            case htmlURL = "html_url"
            case assets
        }
    }

    private static func fetchLatestRelease() async throws -> AppRelease {
        var request = URLRequest(
            url: URL(string: "https://api.github.com/repos/kar-liang/XMGO/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("XMGO-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.badResponse }
        // Shared proxy exits can exhaust the unauthenticated API
        // quota; the web redirect carries the same tag, so fall
        // back to it instead of failing the check.
        if http.statusCode == 403 || http.statusCode == 429 {
            return try await fetchViaRedirect()
        }
        guard http.statusCode == 200 else { throw UpdateError.badResponse }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let remote = try decoder.decode(GitHubRelease.self, from: data)
        guard let parsed = parseTag(remote.tagName) else { throw UpdateError.badResponse }

        let ipa = remote.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
        return AppRelease(
            version: parsed.version,
            build: parsed.build,
            tag: remote.tagName,
            publishedAt: remote.publishedAt,
            notes: (remote.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            pageURL: remote.htmlURL,
            ipaURL: ipa?.browserDownloadURL,
            ipaSize: ipa?.size)
    }

    /// Fallback when the API quota is exhausted: github.com's
    /// /releases/latest redirects to the newest tag page, and the
    /// IPA asset URL follows the fixed download pattern. Loses the
    /// publish date and size, keeps everything the flow needs.
    private static func fetchViaRedirect() async throws -> AppRelease {
        var request = URLRequest(
            url: URL(string: "https://github.com/kar-liang/XMGO/releases/latest")!)
        request.httpMethod = "HEAD"
        request.setValue("XMGO-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url else { throw UpdateError.rateLimited }
        let tag = finalURL.lastPathComponent
        guard let parsed = parseTag(tag) else { throw UpdateError.rateLimited }
        return AppRelease(
            version: parsed.version,
            build: parsed.build,
            tag: tag,
            publishedAt: nil,
            notes: "",
            pageURL: finalURL,
            ipaURL: URL(string: "https://github.com/kar-liang/XMGO/releases/download/\(tag)/XMGO.ipa"),
            ipaSize: nil)
    }

    /// "v0.6.3-97" -> ("0.6.3", 97). Tags without a build suffix
    /// parse as build 0.
    private static func parseTag(_ tag: String) -> (version: String, build: Int)? {
        var text = tag
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let dash = text.lastIndex(of: "-") {
            let buildPart = text[text.index(after: dash)...]
            if let build = Int(buildPart) {
                return (String(text[..<dash]), build)
            }
        }
        return text.isEmpty ? nil : (text, 0)
    }

    // MARK: - Downloading

    func startDownload() {
        guard case .available(let release) = phase, let url = release.ipaURL else { return }
        if case .downloading = downloadPhase { return }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("XMGO-\(release.version)-\(release.build).ipa")
        downloadPhase = .downloading(progress: 0)
        downloader.start(url: url, destination: destination)
    }

    func cancelDownload() {
        downloader.cancel()
    }

    func resetDownload() {
        if case .downloading = downloadPhase { downloader.cancel() }
        downloadPhase = .idle
    }
}

/// URLSession download with progress, moving the finished file to a
/// stable temp path the share sheet can hand out.
private final class IPADownloader: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Double) -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?

    private var task: URLSessionDownloadTask?
    private var destination: URL?
    private var didReportSuccess = false

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func start(url: URL, destination: URL) {
        task?.cancel()
        self.destination = destination
        didReportSuccess = false
        let task = session.downloadTask(with: url)
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            didReportSuccess = true
            onFinish?(.success(destination))
        } catch {
            onFinish?(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error {
            onFinish?(.failure(error))
        } else if !didReportSuccess {
            onFinish?(.failure(URLError(.cannotCreateFile)))
        }
    }
}
