import SwiftUI
import UIKit

// MARK: - Update page (batch 35)
//
// Shows the check result and, when a newer release exists, downloads
// its IPA in-app and hands the file to the share sheet so the user
// can open it in their signing tool. iOS gives sideloaded apps no
// way to install an update themselves; this page says so plainly
// instead of pretending the last step is automatic.

struct UpdateView: View {
    @Environment(UpdateStore.self) private var store
    @State private var showShareSheet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                versionCard
                actionArea
                if let release = store.latestRelease, !release.notes.isEmpty {
                    notesCard(release.notes)
                }
                Text("iOS 不允许 App 直接安装新版。下载完成后点「用签名工具打开」，选 LcSign 签名安装即可，账号与数据会保留。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let release = store.latestRelease {
                    Link("在浏览器打开 Release 页", destination: release.pageURL)
                        .font(.footnote.weight(.medium))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("检查更新")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShareSheet) {
            if case .finished(let url) = store.downloadPhase {
                ShareSheet(items: [url])
            }
        }
        .task {
            // Entering the page with no result yet counts as a manual
            // check so failures surface here instead of staying silent.
            if store.latestRelease == nil {
                await store.check(manual: true)
            }
        }
    }

    // MARK: - Pieces

    private var versionCard: some View {
        VStack(spacing: 0) {
            infoRow(title: "当前版本", value: UpdateStore.currentDisplayText)
            Divider().padding(.leading, 16)
            infoRow(title: "最新版本", value: latestText)
            if let release = store.latestRelease, let date = release.publishedAt {
                Divider().padding(.leading, 16)
                infoRow(title: "发布时间", value: Self.dateText(date))
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                        RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var latestText: String {
        switch store.phase {
        case .checking: return "检查中…"
        case .failed: return "检查失败"
        default: return store.latestRelease?.displayText ?? "未知"
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        switch store.phase {
        case .idle:
            checkButton
        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在检查更新…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            VStack(alignment: .leading, spacing: 10) {
                Label("已是最新版本", systemImage: "checkmark.circle.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.green)
                checkButton
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                checkButton
            }
        case .available(let release):
            downloadArea(release)
        }
    }

    private var checkButton: some View {
        Button {
            Task { await store.check(manual: true) }
        } label: {
            Text("检查更新")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private func downloadArea(_ release: AppRelease) -> some View {
        switch store.downloadPhase {
        case .idle:
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    store.startDownload()
                } label: {
                    Text(downloadTitle(release))
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(release.ipaURL == nil)
                if release.ipaURL == nil {
                    Text("这个版本没有附带安装包，请到 Release 页查看。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: progress) {
                    Text("正在下载 \(release.displayText)…")
                        .font(.subheadline)
                } currentValueLabel: {
                    Text("\(Int(progress * 100))%")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("取消下载", role: .destructive) {
                    store.cancelDownload()
                }
                .font(.subheadline)
            }
        case .finished:
            VStack(alignment: .leading, spacing: 10) {
                Label("下载完成", systemImage: "checkmark.circle.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.green)
                Button {
                    showShareSheet = true
                } label: {
                    Text("用签名工具打开")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                Button("重新下载") {
                    store.resetDownload()
                    store.startDownload()
                }
                .font(.subheadline)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                Button {
                    store.resetDownload()
                    store.startDownload()
                } label: {
                    Text("重新下载")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func downloadTitle(_ release: AppRelease) -> String {
        if let size = release.ipaSize {
            let text = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            return "下载 \(release.displayText)（\(text)）"
        }
        return "下载 \(release.displayText)"
    }

    private func notesCard(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("更新说明")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(notes)
                .font(.body)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in:
                        RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// System share sheet, used to hand the downloaded IPA to LcSign or
/// Files.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
