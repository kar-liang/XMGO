import SwiftUI

// MARK: - License (batch 31, 0.6.0)
//
// The AGPL compliance page the public fork owes: this rewrite derives
// from juzinailao/XMGO (AGPL-3.0-or-later) — its API protocol and
// crypto in particular — so it ships under the same licence. The
// repo has no LICENSE file of its own yet (only upstream-ref/
// carries one), so the full text links to upstream's copy.

struct LicenseView: View {
    /// Full AGPL-3.0 text. No LICENSE file exists in this repo yet,
    /// so this links to upstream's copy (see the note above).
    private static let licenseURL = URL(
        string: "https://github.com/juzinailao/XMGO/blob/main/LICENSE")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("本 App（喜马 Lite）派生自 juzinailao/XMGO，以 AGPL-3.0-or-later 发布。")
                    .font(.body)
                Text("这意味着：仅自签自用、不分发时没有额外义务；一旦公开发布（包括把 IPA 或源码发给别人），须遵守 AGPL 条款——提供源码、保留版权与许可声明，修改后的版本同样以 AGPL-3.0 发布。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text("原项目：juzinailao/XMGO（Flutter 版第三方喜马拉雅客户端）；本重写版为 iOS 26 SwiftUI 原生实现，接口与加密逻辑按原项目移植。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Link("查看 AGPL-3.0 全文", destination: Self.licenseURL)
                    .font(.body.weight(.medium))
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("许可证")
        .navigationBarTitleDisplayMode(.inline)
    }
}
