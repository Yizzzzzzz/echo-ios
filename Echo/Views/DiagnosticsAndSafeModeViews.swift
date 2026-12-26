import SwiftUI

@MainActor
struct LogsListView: View {
    @ObservedObject private var store = LogStore.shared
    @State private var selectedLevel: AppLogLevel? = nil
    @State private var query = ""

    private var filtered: [AppLogEntry] {
        store.entries.reversed().filter { entry in
            let levelMatch = selectedLevel == nil || entry.level == selectedLevel
            let textMatch = query.isEmpty
                || entry.message.localizedCaseInsensitiveContains(query)
                || entry.category.localizedCaseInsensitiveContains(query)
            return levelMatch && textMatch
        }
    }

    var body: some View {
        List {
            Section {
                Picker("级别", selection: $selectedLevel) {
                    Text("全部").tag(AppLogLevel?.none)
                    ForEach(AppLogLevel.allCases) { level in
                        Text(level.rawValue).tag(AppLogLevel?.some(level))
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                if filtered.isEmpty {
                    Text("暂无匹配的日志记录")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filtered) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.level.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(color(for: entry.level))
                                Text(entry.category)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("应用内日志（已脱敏，最多保留 \(LogStore.maxEntries) 条）")
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索日志内容或模块")
        .navigationTitle("应用日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: store.exportText()) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(store.entries.isEmpty)

                Button(role: .destructive) {
                    store.clear()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(store.entries.isEmpty)
            }
        }
    }

    private func color(for level: AppLogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}

@MainActor
struct CrashListView: View {
    @ObservedObject private var manager = CrashAndSafeModeManager.shared

    var body: some View {
        List {
            Section {
                if manager.crashes.isEmpty {
                    Text("暂无崩溃记录")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(manager.crashes) { record in
                        NavigationLink {
                            ScrollView {
                                Text(record.details)
                                    .font(.caption.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding()
                                    .textSelection(.enabled)
                            }
                            .navigationTitle(record.kind)
                            .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(record.kind)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.red)
                                    Spacer()
                                    Text(record.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(record.summary)
                                    .font(.subheadline)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            } footer: {
                Text("说明：受 iOS 系统沙盒与原生崩溃机制限制，此处仅保守捕获未处理 NSException 与常见 POSIX 信号标记，不包含系统级完整符号化堆栈。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("崩溃记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: manager.buildDiagnosticBundleText()) {
                    Image(systemName: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    manager.clearCrashes()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(manager.crashes.isEmpty)
            }
        }
    }
}

@MainActor
struct SafeModeView: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var manager = CrashAndSafeModeManager.shared
    var onContinueNormal: (() -> Void)? = nil

    @State private var statusMessage = ""
    @State private var playbackCacheSize: Int64 = 0
    @State private var confirmClearCache = StorageClearConfirmationState()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("安全模式", systemImage: "shield.lefthalf.filled")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.orange)
                        Text(manager.safeModeReason.isEmpty ? "你可以导出脱敏诊断包，或按需执行分项重置以排查故障。" : manager.safeModeReason)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("故障诊断") {
                    ShareLink(item: manager.buildDiagnosticBundleText()) {
                        Label("导出脱敏诊断包（日志 + 设置摘要）", systemImage: "square.and.arrow.up")
                    }
                }

                Section("分项重置") {
                    Button("重置通用设置", role: .destructive) {
                        manager.resetGeneralSettings()
                        statusMessage = "已重置通用设置。"
                    }
                    Button("清空音频播放缓存", role: .destructive) {
                        Task {
                            playbackCacheSize = await CacheStore.shared.totalSize()
                            confirmClearCache.request(.playbackCache(bytes: playbackCacheSize))
                        }
                    }
                    Button("清空歌词偏好与覆盖", role: .destructive) {
                        manager.clearLyricsOverrides()
                        statusMessage = "已清空歌词偏好与覆盖设置。"
                    }
                    Button("恢复默认主题与背景", role: .destructive) {
                        theme.resetToDefault()
                        BackgroundSettingsStore.shared.restoreDefaults()
                        statusMessage = "已恢复默认主题与背景设置。"
                    }
                }

                if !statusMessage.isEmpty {
                    Section("操作结果") {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        manager.exitSafeModeNormally()
                        onContinueNormal?()
                    } label: {
                        Text("正常启动应用")
                            .frame(maxWidth: .infinity)
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("安全模式")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(
                confirmClearCache.pendingTarget?.dialogTitle ?? "",
                isPresented: Binding(
                    get: { confirmClearCache.isPresented },
                    set: { presented in
                        if !presented { confirmClearCache.cancel() }
                    }
                ),
                titleVisibility: .visible,
                presenting: confirmClearCache.pendingTarget
            ) { target in
                Button(target.confirmButtonTitle, role: .destructive) {
                    guard confirmClearCache.confirm() != nil else { return }
                    Task {
                        await CacheStore.shared.clearAll()
                        playbackCacheSize = await CacheStore.shared.totalSize()
                        statusMessage = "已清空音频播放缓存。"
                    }
                }
                Button("取消", role: .cancel) {
                    confirmClearCache.cancel()
                }
            } message: { target in
                Text(target.confirmationMessage)
            }
            .task {
                playbackCacheSize = await CacheStore.shared.totalSize()
            }
        }
    }
}
