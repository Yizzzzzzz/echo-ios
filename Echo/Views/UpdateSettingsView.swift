import SwiftUI

@MainActor
struct UpdateSettingsView: View {
    @AppStorage(UpdateCheckService.autoCheckKey) private var autoCheck = false
    @AppStorage(UpdateCheckService.feedURLKey) private var feedURL = ""

    @State private var checking = false
    @State private var releaseInfo: UpdateReleaseInfo?
    @State private var statusMessage = ""
    @State private var errorMessage = ""

    private let service = UpdateCheckService()

    var body: some View {
        List {
            Section {
                LabeledContent("当前版本", value: UpdateCheckService.currentAppVersion)
                Toggle("启动时自动检查更新", isOn: $autoCheck)
                Button {
                    Task { await checkNow() }
                } label: {
                    HStack {
                        Text("立即检查更新")
                        Spacer()
                        if checking {
                            ProgressView()
                        }
                    }
                }
                .disabled(checking)
            }

            Section {
                TextField("更新源 JSON URL（可选）", text: $feedURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("更新源配置")
            } footer: {
                Text("iOS 独立版本源尚未确定，默认留空不发起网络请求。如需自建检查源，请填入返回 {\"version\", \"notes\", \"url\"} 的 JSON 地址。")
            }

            if !statusMessage.isEmpty {
                Section("检查结果") {
                    Text(statusMessage)
                        .font(.subheadline)
                }
            }

            if !errorMessage.isEmpty {
                Section("提示") {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let info = releaseInfo {
                Section("更新日志（v\(info.version)）") {
                    markdownNotesView(info.notes)
                        .font(.subheadline)
                    if let linkStr = info.url, let url = URL(string: linkStr) {
                        Link(destination: url) {
                            Label("前往下载页面", systemImage: "safari")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("软件更新")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func markdownNotesView(_ markdown: String) -> some View {
        if let attributed = try? AttributedString(
            markdown: markdown,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
        } else {
            Text(markdown)
        }
    }

    private func checkNow() async {
        checking = true
        statusMessage = ""
        errorMessage = ""
        defer { checking = false }
        do {
            let info = try await service.fetchRelease(from: feedURL)
            releaseInfo = info
            if SemanticVersion.isUpdateAvailable(current: UpdateCheckService.currentAppVersion, latest: info.version) {
                statusMessage = "发现新版本：v\(info.version)"
            } else {
                statusMessage = "当前已是最新版本（远端版本：v\(info.version)）"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
