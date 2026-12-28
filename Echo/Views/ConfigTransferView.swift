import SwiftUI
import UniformTypeIdentifiers

private struct EchoConfigDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw ConfigCryptoError.invalidFormat
        }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct ConfigTransferView: View {
    @State private var exportPassword = ""
    @State private var confirmPassword = ""
    @State private var includeCredentials = false
    @State private var exportDocument: EchoConfigDocument?
    @State private var showExporter = false

    @State private var showImporter = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showPasswordPrompt = false
    @State private var importOverwriteConfirmation = DestructiveConfirmationState<EchoConfigPackage>()

    @State private var statusMessage = ""
    @State private var errorMessage = ""

    var body: some View {
        Form {
            Section {
                SecureField("设置导出密码", text: $exportPassword)
                SecureField("确认导出密码", text: $confirmPassword)
                Toggle("包含同步凭据（PAT / 密码）", isOn: $includeCredentials)
                if includeCredentials {
                    Label("警告：开启后会将 GitHub PAT 和 WebDAV 密码加密写入配置文件，请妥善保管密码与文件。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("加密导出配置（.echo-config）") {
                    prepareExport()
                }
                .disabled(exportPassword.isEmpty || exportPassword != confirmPassword)
            } header: {
                Text("导出配置")
            } footer: {
                Text("打包通用设置、外观、歌词、一起听及同步配置。默认不包含任何账号凭据，使用 AES-GCM + HKDF-SHA256 加密。")
            }

            Section {
                Button("选择 .echo-config 文件导入") {
                    errorMessage = ""
                    statusMessage = ""
                    showImporter = true
                }
            } header: {
                Text("导入配置")
            } footer: {
                Text("导入时需要输入导出时设置的保护密码。")
            }

            if !statusMessage.isEmpty {
                Section("状态") {
                    Text(statusMessage).font(.caption)
                }
            }
            if !errorMessage.isEmpty {
                Section("错误") {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("配置加密备份")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .data,
            defaultFilename: "Echo-Config.echo-config"
        ) { result in
            switch result {
            case .success(let url):
                statusMessage = "已导出配置文件：\(url.lastPathComponent)"
                errorMessage = ""
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                pendingImportData = try Data(contentsOf: url)
                importPassword = ""
                showPasswordPrompt = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .alert("输入配置密码", isPresented: $showPasswordPrompt) {
            SecureField("保护密码", text: $importPassword)
            Button("取消", role: .cancel) {
                pendingImportData = nil
                importPassword = ""
            }
            Button("解密并继续") {
                decryptPendingImport()
            }
        } message: {
            Text("请输入导出此配置文件时设置的密码。解密后将再次确认是否覆盖现有配置。")
        }
        .echoDestructiveConfirmation($importOverwriteConfirmation) { pkg in
            let credCount = pkg.includesCredentials ? (pkg.credentials?.values.filter { !$0.isEmpty }.count ?? 0) : 0
            let credDetail = credCount > 0
                ? "以及 \(credCount) 项同步凭据（GitHub PAT / WebDAV 密码）"
                : "（不含同步凭据）"
            return DestructiveConfirmationSpec(
                title: "覆盖当前应用配置？",
                message: "将导入 \(pkg.settings.count) 项设置\(credDetail)，并直接覆盖当前同名配置项，无法自动撤销。",
                confirmTitle: "覆盖并导入"
            )
        } onConfirm: { pkg in
            statusMessage = EchoConfigTransferService.applyConfig(pkg)
            errorMessage = ""
        }
    }

    private func prepareExport() {
        errorMessage = ""
        statusMessage = ""
        guard !exportPassword.isEmpty else {
            errorMessage = ConfigCryptoError.emptyPassword.localizedDescription
            return
        }
        guard exportPassword == confirmPassword else {
            errorMessage = "两次输入的密码不一致"
            return
        }
        do {
            let pkg = EchoConfigTransferService.captureCurrentConfig(includeCredentials: includeCredentials)
            let encrypted = try ConfigExportCrypto.encrypt(package: pkg, password: exportPassword)
            exportDocument = EchoConfigDocument(data: encrypted)
            showExporter = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func decryptPendingImport() {
        guard let data = pendingImportData else { return }
        errorMessage = ""
        statusMessage = ""
        do {
            let pkg = try ConfigExportCrypto.decrypt(data: data, password: importPassword)
            pendingImportData = nil
            importPassword = ""
            // 密码 alert 关闭同帧弹 confirmationDialog 可能被 SwiftUI 吞掉，延迟到 alert 退场后呈现。
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                importOverwriteConfirmation.request(pkg)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
