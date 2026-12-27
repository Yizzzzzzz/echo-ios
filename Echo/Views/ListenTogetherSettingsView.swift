import SwiftUI
import UIKit

@MainActor
struct ListenTogetherSettingsView: View {
    @ObservedObject private var manager = ListenTogetherManager.shared
    @ObservedObject private var lanManager = LanListenTogetherManager.shared
    @State private var showResetIdentityConfirm = false

    private var isInAnyRoom: Bool {
        manager.isInRoom || lanManager.active
    }

    private var activeRoomLockReason: String {
        if manager.isInRoom {
            return "当前正在云端一起听房间中，已锁定服务器切换与身份重置，退出房间后可修改。"
        }
        if lanManager.active {
            return "当前正在局域网一起听房间中，已锁定服务器切换与身份重置，退出或解散房间后可修改。"
        }
        return ""
    }

    var body: some View {
        List {
            if manager.isBusy {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在检测服务器连通性…")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let error = manager.errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        if manager.serverPreset != .authorLegacy && !isInAnyRoom {
                            Button {
                                manager.serverPreset = .authorLegacy
                                manager.errorMessage = nil
                                manager.statusMessage = "已切回原作者服务器（\(ListenTogetherServerPreset.authorLegacyURL)），请重新测试。"
                            } label: {
                                Label("切回原作者服务器", systemImage: "arrow.uturn.backward.circle")
                            }
                            .buttonStyle(.bordered)
                            .tint(.orange)
                        }
                    }
                }
            } else if let status = manager.statusMessage {
                Section {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if isInAnyRoom {
                Section {
                    Label(activeRoomLockReason, systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Picker("服务器预设", selection: $manager.serverPreset) {
                    ForEach(ListenTogetherServerPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .disabled(isInAnyRoom || manager.isBusy)

                if manager.serverPreset == .custom {
                    TextField("https://", text: $manager.customServerURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(isInAnyRoom || manager.isBusy)
                } else {
                    Text(manager.effectiveBaseURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Button("测试服务器连通性") {
                    Task { await manager.testServer() }
                }
                .disabled(isInAnyRoom || manager.isBusy)
            } header: {
                Text("云端服务器")
            } footer: {
                if isInAnyRoom {
                    Text("入房期间不可切换服务器或测试连通性，退出当前房间后即可修改。")
                } else {
                    Text("默认使用原作者服务器；若使用自建 Workers 或自定义地址连接失败，可随时手动切回原作者服务器。")
                }
            }

            Section {
                TextField("默认昵称", text: $manager.nickname)
                    .disabled(manager.isBusy)
            } header: {
                Text("默认昵称")
            } footer: {
                Text("加入或创建云端房间时将自动清洗为最多 24 个字符的中文、字母或数字昵称。")
            }

            Section {
                HStack(spacing: 8) {
                    Text(manager.userUuid)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = manager.userUuid
                        manager.statusMessage = "已复制身份 UUID"
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("复制身份 UUID")
                }

                Button("重置身份 UUID", role: .destructive) {
                    showResetIdentityConfirm = true
                }
                .disabled(isInAnyRoom || manager.isBusy)
            } header: {
                Text("身份 UUID")
            } footer: {
                if isInAnyRoom {
                    Text("入房期间不可重置身份 UUID，请先退出当前一起听房间。")
                } else {
                    Text("用于识别你的匿名房间身份；重置后将以全新身份加入房间，原成员密钥也会一并清除。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("一起听设置")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "确认重置身份 UUID？",
            isPresented: $showResetIdentityConfirm,
            titleVisibility: .visible
        ) {
            Button("重置身份", role: .destructive) {
                manager.resetIdentityUUID()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("重置后将以新身份加入房间，此前保存的成员密钥将被清除。")
        }
    }
}
