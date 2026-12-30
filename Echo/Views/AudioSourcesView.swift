import SwiftUI

@MainActor
struct AudioSourcesView: View {
    @ObservedObject private var store = LxScriptStore.shared
    @ObservedObject private var probeCoordinator = LxProbeCoordinator.shared
    @EnvironmentObject private var theme: ThemeManager
    @State private var gd = GdMusic.isEnabled
    @State private var mode: SourceImport?
    @State private var deleting: LxScript?
    @State private var inspecting: LxScript?
    @State private var confirmingRestore = false
    @State private var restoreNotice: String?
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var confirmingDelete = false

    private var scriptIDs: Set<UUID> { Set(store.scripts.map(\.id)) }

    var body: some View {
        Group {
            if selecting { selectionList } else { sourceList }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "完成" : "编辑") {
                    selected.removeAll()
                    selecting.toggle()
                }.disabled(store.scripts.isEmpty && !selecting)
            }
        }
        .onChange(of: scriptIDs) { _, ids in
            selected.formIntersection(ids)
            if selected.isEmpty { confirmingDelete = false }
            if ids.isEmpty { selecting = false }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("自定义音源").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $mode) { SourceImportSheet(mode: $0) }
        .sheet(item: $inspecting) { ScriptDetailSheet(script: $0) }
        .alert("删除自定义音源", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { source in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { store.delete(id: source.id) }
        } message: { source in
            if LxDefaultSources.isDefaultURL(source.sourceURL) {
                Text("确定要删除「\(source.name)」吗？删除后不会自动添加，可通过“恢复默认音源”重新下载。")
            } else {
                Text("确定要删除「\(source.name)」吗？删除后将无法恢复，需要重新导入。")
            }
        }
        .alert(restoreNotice ?? "", isPresented: Binding(
            get: { restoreNotice != nil }, set: { if !$0 { restoreNotice = nil } }
        )) {
            Button("好", role: .cancel) {}
        }
    }

    private var selectionList: some View {
        List {
            Section {
                HStack {
                    Button(selected == scriptIDs ? "取消全选" : "全选") {
                        selected = selected == scriptIDs ? [] : scriptIDs
                    }
                    Spacer()
                    Button("删除（\(selected.count)）", role: .destructive) {
                        confirmingDelete = true
                    }
                    .disabled(selected.isEmpty)
                    .confirmationDialog("删除选中的 \(selected.count) 个音源？",
                                        isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("删除 \(selected.count) 个音源", role: .destructive) {
                            store.delete(ids: selected)
                            selected.removeAll()
                            selecting = false
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("默认音源可通过“恢复默认音源”重新下载，非默认音源删除后无法恢复，需要重新导入。")
                    }
                }.buttonStyle(.borderless)
            }
            Section {
                ForEach(store.scripts) { script in
                    Button {
                        if !selected.insert(script.id).inserted { selected.remove(script.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(script.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(theme.accentColor)
                            Text(script.name)
                            Spacer()
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(selected.contains(script.id) ? "已选中" : "未选中")
                }
            }
        }
    }

    private var sourceList: some View {
        List {
            defaultSourceStatus
            Section {
                Text("已启用 \(store.scripts.filter(\.enabled).count) / 共 \(store.scripts.count) 个自定义音源")
                    .font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                    Button("粘贴脚本") { mode = .paste }
                    Button("链接导入") { mode = .url }
                    Button("批量导入链接") { mode = .batch }
                    Button(probeCoordinator.isProbing ? "探活中…" : "一键探活") {
                        Task { await probeCoordinator.probeManually() }
                    }
                    .disabled(probeCoordinator.isProbing || store.scripts.isEmpty)
                }.buttonStyle(.echoBorderlessCapsule)
                if !store.scripts.isEmpty {
                    Button("恢复默认音源") { confirmingRestore = true }
                    .disabled(store.defaultSeedState.isSeeding)
                    .confirmationDialog("恢复默认音源", isPresented: $confirmingRestore, titleVisibility: .visible) {
                        Button("恢复默认音源") { restoreDefaults() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("仅补充缺失的默认音源，跳过同名音源，不会覆盖或删除现有音源。")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("一键探活检查全部音源的脚本初始化，按结果自动启用或禁用，并按延迟排序。手动关闭的音源不会自动开启，置顶顺序保留。")
                    if !probeCoordinator.summary.isEmpty {
                        Text(probeCoordinator.summary)
                    }
                }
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
                ForEach(store.scripts) { script in
                    let index = store.scripts.firstIndex(where: { $0.id == script.id }) ?? 0
                    HStack {
                        Text("#\(index + 1)").font(.caption)
                        Toggle(isOn: Binding(get: { script.enabled }, set: { store.setEnabled(id: script.id, enabled: $0) })) {
                            VStack(alignment: .leading) {
                                HStack(spacing: 4) {
                                    if script.pinned {
                                        Image(systemName: "pin.fill")
                                            .font(.caption2)
                                            .foregroundStyle(theme.accentColor)
                                    }
                                    Text(script.name).lineLimit(1)
                                }
                                if let version = script.version, !version.isEmpty {
                                    Text(version).font(.caption).foregroundStyle(.secondary)
                                }
                                if let result = probeCoordinator.results[script.id] {
                                    ProbeLine(result: result)
                                }
                            }
                        }
                        Menu {
                            Button("查看详情") { inspecting = script }
                            Divider()
                            if script.pinned {
                                Button("取消置顶") { store.setPinned(id: script.id, pinned: false) }
                            } else {
                                Button("置顶音源") { store.pinToTop(id: script.id) }
                            }
                            Button("前移") { store.move(id: script.id, to: index - 1) }.disabled(index == 0)
                            Button("后移") { store.move(id: script.id, to: index + 1) }.disabled(index + 1 >= store.scripts.count)
                            Button("删除音源", role: .destructive) { deleting = script }
                        } label: { Image(systemName: "ellipsis").frame(width: 32, height: 44) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var defaultSourceStatus: some View {
        switch store.defaultSeedState {
        case .idle:
            EmptyView()
        case .seeding(let completed, let total):
            Section {
                if total == 0 {
                    ProgressView("正在获取默认音源目录…")
                } else {
                    ProgressView(value: Double(completed), total: Double(total)) {
                        Text("正在加载默认音源（\(completed)/\(total)）…")
                    }
                }
            }
        case .failed(let failed, let reason):
            retrySection("\(failed) 个默认音源加载失败，\(reason)")
        case .partialFailure(let imported, let failed, let reason):
            retrySection("已加载 \(imported) 个默认音源，\(failed) 个失败，\(reason)")
        }
        if store.scripts.isEmpty && !store.defaultSeedState.isSeeding {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("暂无自定义音源，可联网恢复默认音源，或自行导入脚本。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("恢复默认音源") { restoreDefaults() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func retrySection(_ message: String) -> some View {
        Section {
            Text(message).font(.subheadline)
            Button("重试加载") {
                Task {
                    await store.ensureDefaultSources(trigger: .manualRetry)
                    await probeCoordinator.probeOnStartupIfNeeded()
                }
            }
        }
    }

    private func restoreDefaults() {
        Task {
            let wasEmpty = store.scripts.isEmpty
            await store.restoreDefaultSources()
            restoreNotice = store.restoreNotice
            // An initial probe can reorder scripts. Keep an existing list untouched on restore.
            if wasEmpty { await probeCoordinator.probeOnStartupIfNeeded() }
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
