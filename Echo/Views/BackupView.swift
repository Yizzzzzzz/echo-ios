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
                Text("包含收藏、歌单及封面、不喜欢、歌曲编辑与最近播放。导入会保留本地顺序，合并相同编号或同名歌单，并使用较新的歌曲编辑。")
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
                message = try library.importData(Data(contentsOf: url))
            } catch { message = error.localizedDescription }
        }
    }
}
