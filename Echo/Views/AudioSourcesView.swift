import SwiftUI

@MainActor
struct AudioSourcesView: View {
    @ObservedObject private var scriptStore = LxScriptStore.shared
    @EnvironmentObject private var theme: ThemeManager

    @State private var gdMusicEnabled: Bool = GdMusic.isEnabled
    @State private var showImportSheet = false
    @State private var importURLString = ""
    @State private var isImporting = false
    @State private var importError: String?

    var body: some View {
        List {
            Section {
                Toggle(isOn: $gdMusicEnabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("GD音乐台兜底源")
                            .font(.body.weight(.medium))
                        Text("当已导入音源无法解析时自动回退")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(theme.current.accentColor)
                .onChange(of: gdMusicEnabled) { _, newValue in
                    GdMusic.isEnabled = newValue
                }
            } header: {
                Text("内置兜底音源")
            } footer: {
                Text("音源支持：GD音乐台 (music-api.gdstudio.xyz)，仅供个人学习与试听使用。")
            }

            Section {
                if scriptStore.scripts.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("尚未导入自定义音源脚本")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("支持通过 URL 导入 LX Music 兼容 JS 音源脚本")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    ForEach(scriptStore.scripts) { script in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(script.name)
                                    .font(.body.weight(.medium))
                                if let version = script.version, !version.isEmpty {
                                    Text("v\(version)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { script.isEnabled },
                                set: { enabled in
                                    scriptStore.setEnabled(id: script.id, enabled: enabled)
                                }
                            ))
                            .labelsHidden()
                            .tint(theme.current.accentColor)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets.reversed() {
                            let script = scriptStore.scripts[index]
                            scriptStore.delete(id: script.id)
                        }
                    }
                }
            } header: {
                Text("已导入音源脚本")
            }
        }
        .navigationTitle("音源管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    importURLString = ""
                    importError = nil
                    showImportSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showImportSheet) {
            NavigationStack {
                Form {
                    Section {
                        TextField("https://example.com/source.js", text: $importURLString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("脚本 URL")
                    } footer: {
                        if let importError {
                            Text(importError)
                                .foregroundStyle(.red)
                        } else {
                            Text("输入 LX 音源脚本的直链地址，导入后将自动启用。")
                        }
                    }
                }
                .navigationTitle("导入音源")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showImportSheet = false }.disabled(isImporting)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isImporting {
                            ProgressView()
                        } else {
                            Button("导入") {
                                performImport()
                            }
                            .disabled(importURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isImporting)
            .presentationDetents([.medium])
        }
    }

    private func performImport() {
        let trimmed = importURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else {
            importError = "请输入有效的 HTTP/HTTPS 链接"
            return
        }
        isImporting = true
        importError = nil
        Task {
            do {
                try await scriptStore.importFromURL(url)
                await MainActor.run {
                    isImporting = false
                    showImportSheet = false
                }
            } catch {
                await MainActor.run {
                    isImporting = false
                    importError = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
