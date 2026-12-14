import SwiftUI

// MARK: - License (batch 31, 0.6.0; copy revised batch 34)
//
// The AGPL compliance page the public fork owes: this rewrite derives
// from juzinailao/XMGO (AGPL-3.0-or-later) — its API protocol and
// crypto in particular — so it ships under the same licence. The
// full text links to this repo's own LICENSE file (added batch 34).

struct LicenseView: View {
    /// Full AGPL-3.0 text in this repo.
    private static let licenseURL = URL(
        string: "https://github.com/kar-liang/XMGO/blob/swiftui-rewrite/LICENSE")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("喜马 Lite 是 juzinailao/XMGO 的衍生作品，依据 GNU Affero 通用公共许可证第 3 版或更高版本（AGPL-3.0-or-later）发布。")
                    .font(.body)
                Text("依据该许可证，复制、分发或修改本软件均须遵守 AGPL-3.0 的条款。分发本软件或其修改版本（包括以 IPA 形式分发）时，须同时提供对应的源代码，保留原有的版权声明与许可证文本，且修改版本须以相同的许可证发布。通过计算机网络向用户提供本软件的服务时，亦须向用户提供源代码。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text("原项目 juzinailao/XMGO 为 Flutter 实现的第三方喜马拉雅客户端。本软件为其 iOS 原生重写版本，其网络接口与加密逻辑移植自原项目。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text("本软件按「现状」提供，不附带任何明示或默示的担保。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Link("GNU Affero 通用公共许可证第 3 版全文", destination: Self.licenseURL)
                    .font(.body.weight(.medium))
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("许可证")
        .navigationBarTitleDisplayMode(.inline)
    }
}
