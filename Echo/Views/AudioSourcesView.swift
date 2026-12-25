import SwiftUI

@MainActor
struct AudioSourcesView: View {
    @ObservedObject private var store = LxScriptStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @State private var gd = GdMusic.isEnabled
    @State private var mode: SourceImport?
    @State private var deleting: LxScript?
    @State private var inspecting: LxScript?
    @State private var probing = false
    @State private var results: [UUID: LxProbeResult] = [:]
    @State private var summary = ""

    var body: some View {
        List {
            Section {
                Text("已启用 \(store.scripts.filter(\.enabled).count) / 共 \(store.scripts.count) 个自定义音源")
                    .font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                    Button("粘贴脚本") { mode = .paste }
                    Button("链接导入") { mode = .url }
                    Button("批量导入链接") { mode = .batch }
                    Button(probing ? "探活中…" : "一键探活") { probing = true }
                        .disabled(probing || store.scripts.isEmpty)
                }.buttonStyle(.echoBorderlessCapsule)
                Text(summary.isEmpty ? "仅检查脚本初始化，探活完成后按可用性和延迟排序并保存。" : summary)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $gd) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("GD音乐台兜底源 · 内置").font(.headline)
                        Text("由 GD音乐台（music.gdstudio.xyz）提供，竞速 3 秒无结果时自动兜底")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.onChange(of: gd) { _, enabled in GdMusic.isEnabled = enabled }
            }
            Section {
                if store.scripts.isEmpty {
                    Text("还没有导入任何自定义音源").foregroundStyle(.secondary)
                }
                ForEach(store.scripts) { script in
                    let index = store.scripts.firstIndex(where: { $0.id == script.id }) ?? 0
                    HStack {
                        Text("#\(index + 1)").font(.caption)
                        Toggle(isOn: Binding(get: { script.enabled }, set: { store.setEnabled(id: script.id, enabled: $0) })) {
                            VStack(alignment: .leading) {
                                Text(script.name).lineLimit(1)
                                if let version = script.version, !version.isEmpty {
                                    Text(version).font(.caption).foregroundStyle(.secondary)
                                }
                                if let result = results[script.id] {
                                    ProbeLine(result: result)
                                }
                            }
                        }
                        Menu {
                            Button("查看详情") { inspecting = script }
                            Divider()
                            Button("置顶音源") { store.move(id: script.id, to: 0) }.disabled(index == 0)
                            Button("前移") { store.move(id: script.id, to: index - 1) }.disabled(index == 0)
                            Button("后移") { store.move(id: script.id, to: index + 1) }.disabled(index + 1 >= store.scripts.count)
                            Button("删除音源", role: .destructive) { deleting = script }
                        } label: { Image(systemName: "ellipsis").frame(width: 32, height: 44) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("自定义音源").navigationBarTitleDisplayMode(.inline)
        .task(id: probing) {
            if probing { await probeAll() }
        }
        .sheet(item: $mode) { SourceImportSheet(mode: $0) }
        .sheet(item: $inspecting) { ScriptDetailSheet(script: $0) }
        .alert("删除自定义音源", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { source in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { store.delete(id: source.id) }
        } message: { source in
            Text("确定要删除「\(source.name)」吗？删除后将无法恢复，需要重新导入。")
        }
    }

    private func recordResult(_ id: UUID, _ result: LxProbeResult) {
        results[id] = result
    }

    private func probeAll() async {
        defer { probing = false }
        results = [:]
        summary = ""
        await LxScriptEngine.probeAll(store.scripts) { id, result in
            self.recordResult(id, result)
        }
        guard !Task.isCancelled else {
            results = [:]
            return
        }
        let available = results.values.filter { $0.latency != nil }.count
        summary = "探活完成：可用 \(available) / \(results.count)"
        if available > 0 {
            store.sortByProbe(results)
            summary += "，已按延迟排序"
        }
    }
}

private struct ProbeLine: View {
    let result: LxProbeResult

    var body: some View {
        HStack(spacing: 4) {
            switch result {
            case .checking:
                ProgressView().controlSize(.mini)
                Text("探活中…").foregroundStyle(.secondary)
            case .available(let ms, let platforms):
                let suffix = platforms.isEmpty ? "" : " · " + platforms.joined(separator: "/")
                Label("可用 · \(ms)ms\(suffix)", systemImage: "checkmark.circle").foregroundStyle(.tint)
            case .unavailable(let ms, let reason):
                Text("不可用 · \(ms)ms · \(reason)").foregroundStyle(.red)
            case .timeout(let ms):
                Text("超时（\(ms)ms）").foregroundStyle(.red)
            }
        }
        .font(.caption)
    }
}

private enum SourceImport: String, Identifiable {
    case paste = "粘贴源脚本导入"
    case url = "通过链接导入音源"
    case batch = "批量导入链接"
    var id: String { rawValue }
}

@MainActor
private struct SourceImportSheet: View {
    let mode: SourceImport
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var busy = false
    @State private var message = ""
    @State private var finished = false
    @State private var progressCompleted = 0
    @State private var progressTotal = 0

    private var links: [URL] {
        let parts = input.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，")))
        var seen = Set<URL>()
        return parts.compactMap { part in
            guard let url = URL(string: part), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host?.isEmpty == false,
                  seen.insert(url).inserted else { return nil }
            return url
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if mode == .url {
                        TextField("https://example.com/source.js", text: $input).keyboardType(.URL)
                    } else {
                        TextEditor(text: $input).frame(minHeight: 140)
                    }
                } header: {
                    switch mode {
                    case .url: Text("脚本直链（http/https）")
                    case .batch: Text("粘贴包含多个脚本链接的文本")
                    case .paste: Text("LX 自定义源脚本（JS）")
                    }
                } footer: {
                    if mode != .paste { Text("已识别 \(links.count) 个去重链接") }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy || finished)
                if mode == .batch && busy && progressTotal > 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: Double(progressCompleted), total: Double(max(1, progressTotal)))
                            Text("已导入 \(progressCompleted)/\(progressTotal)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !message.isEmpty { Text(message) }
            }
            .navigationTitle(mode.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finished ? "完成" : "取消") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else if !finished {
                        Button("导入") { busy = true; Task { await runImport() } }
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                      (mode == .url && links.count != 1) || (mode == .batch && links.isEmpty))
                    }
                }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func runImport() async {
        defer { busy = false }
        let store = LxScriptStore.shared
        do {
            if mode == .paste {
                try store.importScript(text: input)
            } else if mode == .url, let url = links.first {
                try await store.importFromURL(url)
            } else {
                let urls = links
                progressCompleted = 0
                progressTotal = urls.count
                let result = await store.importFromURLs(urls) { completed, total in
                    progressCompleted = completed
                    progressTotal = total
                }
                message = "成功 \(result.succeeded) · 失败 \(result.failed)"
                finished = true
                return
            }
            dismiss()
        } catch { message = "导入失败：\(error.localizedDescription)" }
    }
}

@MainActor
private struct ScriptDetailSheet: View {
    let script: LxScript
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var author: String { script.metadata("author") }
    private var version: String { script.metadata("version") }
    private var scriptDescription: String { script.metadata("description") }
    private var homepage: String { script.metadata("homepage") }

    private var homepageURL: URL? {
        guard let url = URL(string: homepage),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            List {
                Section("基本信息") {
                    LabeledContent("名称", value: script.name)
                    if !author.isEmpty {
                        LabeledContent("作者", value: author)
                    }
                    if !version.isEmpty {
                        LabeledContent("版本", value: version)
                    }
                    if !scriptDescription.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("描述")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(scriptDescription)
                                .font(.subheadline)
                        }
                        .padding(.vertical, 2)
                    }
                    if !homepage.isEmpty {
                        if let url = homepageURL {
                            Link(destination: url) {
                                LabeledContent("主页", value: homepage)
                            }
                        } else {
                            LabeledContent("主页", value: homepage)
                        }
                    }
                }

                Section {
                    ScrollView([.horizontal, .vertical]) {
                        Text(script.text)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 180, maxHeight: 340)
                } header: {
                    HStack {
                        Text("原始脚本（JS）")
                        Spacer()
                        Button(copied ? "已复制" : "复制") {
                            UIPasteboard.general.string = script.text
                            copied = true
                        }
                        .font(.caption)
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("音源详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
