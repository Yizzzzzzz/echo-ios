import SwiftUI

@MainActor
struct UpdateSettingsView: View {
    @AppStorage(UpdateCheckService.autoCheckKey) private var autoCheck = false
    @AppStorage(UpdateCheckService.feedURLKey) private var feedURL = ""

    @State private var checking = false
    @State private var releaseInfo: UpdateReleaseInfo?
    @State private var statusMessage = ""
    @State private var sourceNotice = ""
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
            } footer: {
                Text("默认优先检查 Gitee Releases 主源，主源失败时自动回退三丰云备用源。iOS 版可通过 Gitee Release 页面下载 IPA 或通过 BariStore 应用源更新。")
            }

            Section {
                TextField("自定义更新源 JSON URL（可选，留空用默认源）", text: $feedURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !feedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("恢复默认更新源（Gitee 主源 + 三丰云备用）") {
                        feedURL = ""
                    }
                    .font(.footnote)
                }
            } header: {
                Text("高级配置")
            } footer: {
                Text("留空即可使用内置 Gitee 主源与三丰云备用源。如需自建检查源，请填入 Gitee Release API 或 latest.json 地址。")
            }

            if !statusMessage.isEmpty {
                Section("检查结果") {
                    Text(statusMessage)
                        .font(.subheadline)
                    if !sourceNotice.isEmpty {
                        Text(sourceNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !errorMessage.isEmpty {
                Section("错误详情") {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let info = releaseInfo {
                Section("更新日志（v\(info.version)）") {
                    if !info.notes.isEmpty {
                        markdownNotesView(info.notes)
                            .font(.subheadline)
                    } else {
                        Text("该版本暂无详细更新说明。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let linkStr = info.url, let url = URL(string: linkStr) {
                        Link(destination: url) {
                            Label("前往 Gitee Release 下载页面", systemImage: "safari")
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
        sourceNotice = ""
        errorMessage = ""
        defer { checking = false }
        do {
            let info = try await service.checkForUpdate(customFeedURL: feedURL)
            releaseInfo = info
            if SemanticVersion.isUpdateAvailable(current: UpdateCheckService.currentAppVersion, latest: info.version) {
                statusMessage = "发现新版本：v\(info.version)"
            } else {
                statusMessage = "当前已是最新版本（远端版本：v\(info.version)）"
            }
            if let fallback = info.fallbackNotice, !fallback.isEmpty {
                sourceNotice = fallback
            } else if let sourceName = info.sourceName, !sourceName.isEmpty {
                sourceNotice = "数据来源：\(sourceName)"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
