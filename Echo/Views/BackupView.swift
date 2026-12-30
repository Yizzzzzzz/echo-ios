import SwiftUI
import UniformTypeIdentifiers

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw LibraryArchive.ImportError.invalid }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct BackupView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var message = ""
    @State private var pendingImportData: Data?
    @State private var pendingImportSummary = ""
    @State private var showImportConfirm = false

    var body: some View {
        Form {
            Section {
                Button("导出 JSON 备份") {
                    do {
                        document = BackupDocument(data: try library.exportData())
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
                Button("导入并合并备份") { importing = true }
            } footer: {
                Text("包含收藏、歌单及封面、不喜欢、歌曲编辑与最近播放。合并语义：歌单按 ID/名称合并，保留本地顺序，删除操作不会自动传播。")
            }
            if !message.isEmpty { Text(message) }
        }
        .navigationTitle("音乐库备份")
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Echo-Library") { result in
            switch result {
            case .success(let url): message = "已导出 \(url.lastPathComponent)"
            case .failure(let error): message = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                pendingImportData = data
                pendingImportSummary = Self.previewSummary(for: data, filename: url.lastPathComponent)
                showImportConfirm = true
            } catch { message = error.localizedDescription }
        }
        .alert("确认导入备份", isPresented: $showImportConfirm) {
            Button("确认导入并合并") {
                if let data = pendingImportData {
                    do {
                        message = try library.importData(data)
                    } catch {
                        message = error.localizedDescription
                    }
                }
                pendingImportData = nil
            }
            Button("取消", role: .cancel) {
                pendingImportData = nil
            }
        } message: {
            Text(pendingImportSummary)
        }
    }

    private static func previewSummary(for data: Data, filename: String) -> String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let favCount = (json["favorites"] as? [Any])?.count ?? 0
            let playlistCount = (json["playlists"] as? [Any])?.count ?? 0
            let recentCount = ((json["recents"] as? [Any]) ?? (json["recentlyPlayed"] as? [Any]))?.count ?? 0
            return "文件：\(filename)（\(sizeText)）\n包含收藏 \(favCount) 首、歌单 \(playlistCount) 个、最近播放 \(recentCount) 条。\n\n合并规则：歌单按 ID 合并，删除不会自动传播。"
        }
        return "文件：\(filename)（\(sizeText)）\n\n合并规则：歌单按 ID 合并，删除不会自动传播。"
    }
}
