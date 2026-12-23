import SwiftUI

@MainActor
struct CloudSyncView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var coverMappings = CoverUrlMappingStore.shared

    @AppStorage("echo.sync.gh.owner") private var ghOwner = ""
    @AppStorage("echo.sync.gh.repo") private var ghRepo = ""
    @AppStorage("echo.sync.gh.path") private var ghPath = "echo-library.json"
    @State private var ghToken = ""

    @AppStorage("echo.sync.dav.url") private var davURL = ""
    @AppStorage("echo.sync.dav.user") private var davUser = ""
    @AppStorage(CloudSyncAutoSync.autoSyncKey) private var autoSyncEnabled = true
    @State private var davPassword = ""

    @State private var syncing = false
    @State private var statusMessage = ""
    @State private var errorMessage = ""

    private let service = CloudSyncService()

    var body: some View {
        Form {
            Section("本地文件备份") {
                NavigationLink("导入 / 导出 JSON 备份") { BackupView() }
                NavigationLink("配置加密导出 / 导入（.echo-config）") { ConfigTransferView() }
            }

            Section {
                Toggle("启动与回到前台时自动同步", isOn: $autoSyncEnabled)
            } footer: {
                Text("仅在下方已配置有效的 GitHub 或 WebDAV 同步信息时执行，未配置时不会发起任何网络请求。")
            }

            Section {
                LabeledContent("已缓存封面映射数", value: "\(coverMappings.count)")
                Button("清空封面 URL 映射", role: .destructive) {
                    coverMappings.clear()
                    statusMessage = "已清空本地封面 URL 映射。"
                }
                .disabled(coverMappings.count == 0)
            } header: {
                Text("同步封面 URL 映射")
            } footer: {
                Text("同步时会自动携带 songId 到封面链接的映射，同步后优先使用映射封面。")
            }

            Section {
                TextField("Owner（用户名或组织）", text: $ghOwner)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Repository（仓库名）", text: $ghRepo)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("文件路径（如 echo-library.json）", text: $ghPath)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Personal Access Token (PAT)", text: $ghToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: ghToken) { _, newValue in
                        KeychainStore.save(newValue, account: "github.pat")
                    }
                Button("GitHub 同步（拉取合并并推送）") {
                    Task { await syncGitHub() }
                }
                .disabled(syncing || !githubConfig.isValid)
            } header: {
                Text("GitHub 同步")
            } footer: {
                Text("通过 GitHub Contents API 同步音乐库 JSON，PAT 仅保存在系统钥匙串（Keychain）中。")
            }

            Section {
                TextField("WebDAV 文件 URL（如 https://.../echo-library.json）", text: $davURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名", text: $davUser)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码", text: $davPassword)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: davPassword) { _, newValue in
                        KeychainStore.save(newValue, account: "webdav.password")
                    }
                Button("WebDAV 同步（拉取合并并推送）") {
                    Task { await syncWebDAV() }
                }
                .disabled(syncing || !webdavConfig.isValid)
            } header: {
                Text("WebDAV 同步")
            } footer: {
                Text("通过 WebDAV GET/PUT 同步音乐库 JSON，密码仅保存在系统钥匙串（Keychain）中。")
            }

            if syncing {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在同步…").foregroundStyle(.secondary)
                    }
                }
            }
            if !statusMessage.isEmpty {
                Section("同步结果") {
                    Text(statusMessage).font(.caption)
                }
            }
            if !errorMessage.isEmpty {
                Section("错误") {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ghToken = KeychainStore.load(account: "github.pat")
            davPassword = KeychainStore.load(account: "webdav.password")
        }
    }

    private var githubConfig: GitHubSyncConfig {
        GitHubSyncConfig(owner: ghOwner, repo: ghRepo, path: ghPath, token: ghToken)
    }

    private var webdavConfig: WebDAVSyncConfig {
        WebDAVSyncConfig(urlString: davURL, username: davUser, password: davPassword)
    }

    private func syncGitHub() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remote = try await service.pullGitHub(githubConfig)
            var mergeReport = "远端尚无备份，已创建新备份。"
            if let remoteData = remote.data {
                mergeReport = try library.importData(remoteData)
            }
            let mergedData = try library.exportData()
            try await service.pushGitHub(githubConfig, data: mergedData, sha: remote.sha)
            statusMessage = "GitHub 同步成功。\(mergeReport)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func syncWebDAV() async {
        syncing = true
        statusMessage = ""
        errorMessage = ""
        defer { syncing = false }
        do {
            let remoteData = try await service.pullWebDAV(webdavConfig)
            var mergeReport = "远端尚无备份，已创建新备份。"
            if let remoteData {
                mergeReport = try library.importData(remoteData)
            }
            let mergedData = try library.exportData()
            try await service.pushWebDAV(webdavConfig, data: mergedData)
            statusMessage = "WebDAV 同步成功。\(mergeReport)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
