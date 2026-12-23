import SwiftUI

/// 024 第三方平台登录与凭据 Keychain 管理页
@MainActor
struct PlatformAccountsView: View {
    @ObservedObject private var store = PlatformCredentialStore.shared

    @State private var editingPlatform: CredentialPlatform?
    @State private var draftCookie = ""
    @State private var logoutTarget: CredentialPlatform?
    @State private var noticeMessage: String?

    var body: some View {
        List {
            Section {
                Text("手动粘贴各平台 Cookie 或凭据后，将加密保存至系统 Keychain（按平台分账号存储）。本页不回显明文，且当前无在线校验接口，保存状态均标注为「未验证」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(CredentialPlatform.allCases) { platform in
                let meta = store.meta(for: platform)
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: platform.systemImage)
                            .font(.title2)
                            .foregroundStyle(meta.length > 0 && meta.enabled ? Color.accentColor : Color.secondary)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(platform.displayName)
                                .font(.headline)
                            if meta.length > 0 {
                                Text("已保存 · \(meta.length) 字符 · 未验证")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let savedAt = meta.savedAt {
                                    Text("保存于 \(savedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            } else {
                                Text("未保存凭据")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(meta.length > 0 ? "更新" : "粘贴") {
                            draftCookie = ""
                            editingPlatform = platform
                        }
                        .buttonStyle(.bordered)
                    }

                    if meta.length > 0 {
                        Toggle("启用该平台凭据", isOn: Binding(
                            get: { meta.enabled },
                            set: { store.setEnabled($0, for: platform) }
                        ))

                        Button("退出并清理凭据与网页数据", role: .destructive) {
                            logoutTarget = platform
                        }
                    }
                }
            }

            Section("音乐服务器") {
                NavigationLink {
                    MusicServerView()
                } label: {
                    Label("管理 Navidrome / Subsonic 服务器", systemImage: "server.rack")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("第三方平台登录")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingPlatform) { platform in
            NavigationStack {
                Form {
                    Section {
                        TextEditor(text: $draftCookie)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 140)
                    } header: {
                        Text("粘贴 \(platform.displayName) Cookie / 凭据")
                    } footer: {
                        Text("保存后仅在 Keychain 中保留密文，界面不回显明文内容。当前不执行在线有效性验证。")
                    }
                }
                .navigationTitle(platform.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { editingPlatform = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if store.saveCredential(draftCookie, for: platform) {
                                noticeMessage = "已将 \(platform.displayName) 凭据保存至 Keychain（状态：未验证）。"
                            } else {
                                noticeMessage = "保存失败，请确认内容非空。"
                            }
                            draftCookie = ""
                            editingPlatform = nil
                        }
                        .disabled(draftCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .confirmationDialog(
            "确认退出并清理？",
            isPresented: Binding(
                get: { logoutTarget != nil },
                set: { if !$0 { logoutTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = logoutTarget {
                Button("删除 \(target.displayName) 凭据与网页缓存", role: .destructive) {
                    Task {
                        await store.logout(platform: target)
                        noticeMessage = "已清理 \(target.displayName) 的 Keychain 凭据与对应域名网页数据。"
                    }
                    logoutTarget = nil
                }
            }
            Button("取消", role: .cancel) { logoutTarget = nil }
        } message: {
            Text("将移除 Keychain 中保存的凭据，并清理 WKWebsiteDataStore 中对应域名的 Cookie 与缓存。")
        }
        .alert("提示", isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("好", role: .cancel) { noticeMessage = nil }
        } message: {
            Text(noticeMessage ?? "")
        }
    }
}
