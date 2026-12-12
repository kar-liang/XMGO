import SwiftUI

// MARK: - Playback log viewer (batch 33)
//
// Reads AppLog's last-3-days files and shows them newest first.
// Errors are marked with a red dot and red text; everything else
// uses semantic colours only, so the page follows light/dark like
// the rest of the account sheet (batch 32's sheet-appearance fix
// applies here too — this view is pushed inside the same
// NavigationStack, it inherits .xmgoAppearance()).

struct LogView: View {
    private enum Filter: String, CaseIterable {
        case all = "全部"
        case errorsOnly = "仅错误"
    }

    @State private var entries: [AppLog.Entry] = []
    @State private var filter: Filter = .all
    @State private var exportURL: URL?
    @State private var confirmClear = false

    private var filteredEntries: [AppLog.Entry] {
        switch filter {
        case .all: return entries
        case .errorsOnly: return entries.filter { $0.level == .error }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("筛选", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if filteredEntries.isEmpty {
                ContentUnavailableView(
                    filter == .errorsOnly ? "暂无错误日志" : "暂无日志",
                    systemImage: "list.clipboard",
                    description: Text(filter == .errorsOnly
                        ? "最近 3 天没有记录到播放错误。"
                        : "最近 3 天没有播放日志。播一集后回来查看。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredEntries) { entry in
                    LogRow(entry: entry)
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("运行日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    confirmClear = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .disabled(entries.isEmpty)
                // Batch 32 lesson: the dialog sits on the tapped
                // button, not on the whole page, so iOS 26 anchors
                // it next to the row that was tapped.
                .confirmationDialog(
                    "清空运行日志？",
                    isPresented: $confirmClear
                ) {
                    Button("清空", role: .destructive) {
                        AppLog.clearAll()
                        reload()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将删除最近 3 天的全部播放日志，此操作不可恢复。")
                }
            }
        }
        .task { reload() }
    }

    private func reload() {
        entries = AppLog.recentEntries()
        exportURL = entries.isEmpty ? nil : AppLog.prepareExportFile()
    }
}

private struct LogRow: View {
    let entry: AppLog.Entry

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    private var dotColor: Color {
        switch entry.level {
        case .error: return .red
        case .warn: return .orange
        case .info: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.timeFormatter.string(from: entry.date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(entry.category.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(entry.message)
                    .font(.subheadline)
                    .foregroundStyle(entry.level == .error ? .red : .primary)
            }
        }
    }
}
