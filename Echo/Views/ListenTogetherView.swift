import SwiftUI
import UIKit

/// 111 / 112 一起听云端房间与成员控制页
@MainActor
struct ListenTogetherView: View {
    var fromPlayer: Bool = false

    @ObservedObject private var manager = ListenTogetherManager.shared
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var joinInput = ""
    @State private var copiedNotice = false

    var body: some View {
        List {
            if manager.isInRoom {
                activeRoomSections
            } else {
                lobbySections
            }
            controlPolicySection
            serverAndIdentitySection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("一起听")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.attachPlayer(player)
        }
        .alert("已复制", isPresented: $copiedNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text("邀请链接已复制到剪贴板。")
        }
    }

    // MARK: - Active Room

    @ViewBuilder
    private var activeRoomSections: some View {
        Section("当前房间") {
            LabeledContent("房间号", value: manager.activeRoomId ?? "-")
            LabeledContent("角色", value: manager.isHost ? "房主" : "成员")
            LabeledContent("实时通道", value: manager.wsConnected ? "WebSocket 已连接" : "未连接")
            if let version = manager.roomState?.version {
                LabeledContent("状态版本", value: "v\(version)")
            }
            if !manager.pendingControlEvents.isEmpty {
                LabeledContent("待确认控制", value: "\(manager.pendingControlEvents.count) 条")
            }

            if let url = manager.inviteURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedNotice = true
                } label: {
                    Label("复制邀请链接 (echo://)", systemImage: "doc.on.doc")
                }

                ShareLink(item: url) {
                    Label("分享邀请链接", systemImage: "square.and.arrow.up")
                }
            }

            Button {
                Task { await manager.refreshRoomState() }
            } label: {
                Label("手动同步房间状态", systemImage: "arrow.clockwise")
            }

            Button("退出房间", role: .destructive) {
                Task { await manager.leaveRoom() }
            }
        }

        Section("同步控制") {
            HStack(spacing: 12) {
                Button {
                    Task {
                        let ms = Int64((player.currentTime * 1000).rounded())
                        await manager.sendPlaybackControl(type: "PLAY", positionMs: ms)
                    }
                } label: {
                    Label("同步播放", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .disabled(!manager.canControlPlayback)

                Button {
                    Task {
                        let ms = Int64((player.currentTime * 1000).rounded())
                        await manager.sendPlaybackControl(type: "PAUSE", positionMs: ms)
                    }
                } label: {
                    Label("同步暂停", systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)
                .disabled(!manager.canControlPlayback)
            }

            if let current = player.currentSong {
                Button {
                    Task { await manager.requestAppendTrackToRoomQueue(current) }
                } label: {
                    Label("将当前歌曲加入房间队列", systemImage: "text.badge.plus")
                }
                .disabled(!manager.canControlPlayback)
            }
        }

        Section("房间成员 (\(manager.roomState?.members.count ?? 0))") {
            let members = manager.roomState?.members ?? []
            if members.isEmpty {
                Text("暂无成员列表数据（等待服务端推送）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(members) { member in
                    HStack {
                        Image(systemName: member.role?.lowercased() == "host" ? "crown.fill" : "person.fill")
                            .foregroundStyle(member.role?.lowercased() == "host" ? .orange : .secondary)
                        Text(member.nickname)
                        Spacer()
                        if member.userUuid == manager.userUuid {
                            Text("我").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Lobby

    @ViewBuilder
    private var lobbySections: some View {
        Section {
            Button {
                Task { await manager.createRoom() }
            } label: {
                HStack {
                    Label("创建房间", systemImage: "plus.circle.fill")
                    Spacer()
                    if manager.isBusy { ProgressView() }
                }
            }
            .disabled(manager.isBusy)

            HStack {
                TextField("输入房间号或粘贴 echo:// 邀请链接", text: $joinInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("加入") {
                    Task { await handleJoinInput() }
                }
                .buttonStyle(.bordered)
                .disabled(manager.isBusy || joinInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("房间")
        } footer: {
            Text("支持直接输入房间号，或粘贴 `echo://listen-together/join?...` 邀请链接。")
        }

        if let status = manager.statusMessage {
            Section {
                Text(status).font(.caption).foregroundStyle(.green)
            }
        }
        if let err = manager.errorMessage {
            Section {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    // MARK: - Control Policy (112)

    private var controlPolicySection: some View {
        Section {
            Toggle("允许成员控制播放与队列", isOn: $manager.allowMemberControl)
            Toggle("进退房间时自动暂停本地播放", isOn: $manager.autoPauseOnJoinOrLeave)
        } header: {
            Text("成员控制与播放联动")
        } footer: {
            Text("房主切歌/暂停将通过房间状态同步成员；成员操作按权限发送 REQUEST_* 事件并等待服务端版本确认。")
        }
    }

    // MARK: - Server & Identity (111)

    private var serverAndIdentitySection: some View {
        Section {
            Picker("服务器", selection: $manager.serverPreset) {
                ForEach(ListenTogetherServerPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            if manager.serverPreset == .custom {
                TextField("自定义服务器地址 (https://...)", text: $manager.customServerURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } else {
                LabeledContent("当前地址", value: manager.effectiveBaseURL)
                    .font(.caption)
            }

            Button {
                Task { await manager.testServer() }
            } label: {
                Label("测试服务器连通性 (/healthz)", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(manager.isBusy)

            TextField("昵称", text: $manager.nickname)

            LabeledContent("身份 UUID", value: String(manager.userUuid.prefix(8)) + "…")
            Button("重置唯一身份标识符", role: .destructive) {
                manager.resetIdentityUUID()
            }
        } header: {
            Text("服务器与身份")
        }
    }

    private func handleJoinInput() async {
        let trimmed = joinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let invite = ListenTogetherInviteParser.parse(rawText: trimmed) {
            await manager.joinRoom(roomId: invite.roomId, joinSecret: invite.joinSecret, overrideBaseUrl: invite.baseUrl)
        } else {
            await manager.joinRoom(roomId: trimmed)
        }
    }
}
