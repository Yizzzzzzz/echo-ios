import SwiftUI
import UIKit

@MainActor
struct ListenTogetherView: View {
    var fromPlayer: Bool = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var manager = ListenTogetherManager.shared
    @State private var input = ""
    @State private var secret = ""
    @State private var resetIdentity = false

    private var invite: ListenTogetherInvite? { ListenTogetherInviteParser.parse(rawText: input) }

    var body: some View {
        Form {
            if manager.isBusy { ProgressView("正在连接…") }
            if let error = manager.errorMessage {
                Text(error).foregroundStyle(.red)
            } else if let status = manager.statusMessage {
                Text(status).foregroundStyle(.secondary)
            }
            if let state = manager.roomState {
                room(state)
            } else {
                lobby
            }
        }
        .disabled(manager.isBusy)
        .navigationTitle("一起听")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if fromPlayer {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
        }
        .confirmationDialog("重置后将以新身份加入房间", isPresented: $resetIdentity) {
            Button("重置身份", role: .destructive) { manager.resetIdentityUUID() }
        }
    }

    @ViewBuilder private var lobby: some View {
        Section("服务器") {
            Picker("服务", selection: $manager.serverPreset) {
                ForEach(ListenTogetherServerPreset.allCases) { Text($0.displayName).tag($0) }
            }
            if manager.serverPreset == .custom {
                TextField("https://", text: $manager.customServerURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            } else {
                Text(manager.effectiveBaseURL).font(.caption).foregroundStyle(.secondary)
            }
            Button("测试服务器连通性") { Task { await manager.testServer() } }
        }
        Section("我的身份") {
            TextField("昵称", text: $manager.nickname)
            Text(manager.userUuid).font(.caption.monospaced()).textSelection(.enabled)
            Button("重置身份 UUID", role: .destructive) { resetIdentity = true }
        }
        Section("加入房间") {
            TextField("房间号或完整邀请链接", text: $input, axis: .vertical)
                .lineLimit(1...3).textInputAutocapitalization(.never).autocorrectionDisabled()
            if let invite {
                Text("\(invite.inviterNickname ?? "好友") · \(invite.roomId)\n\(invite.baseUrl ?? manager.effectiveBaseURL)")
                    .font(.caption)
            }
            if invite == nil {
                SecureField("邀请密钥（首次加入需要）", text: $secret)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button("加入房间") {
                Task {
                    await manager.joinRoom(roomId: invite?.roomId ?? input, joinSecret: invite?.joinSecret ?? (secret.isEmpty ? nil : secret),
                                           overrideBaseUrl: invite?.baseUrl)
                }
            }.disabled(input.isEmpty)
        }
        options
        Section {
            Button("创建房间") { Task { await manager.createRoom() } }
        } footer: {
            Text("请先播放一首在线歌曲。创建时将同步当前播放队列。")
        }
    }

    private var options: some View {
        Section {
            Toggle("允许成员控制", isOn: $manager.allowMemberControl)
            Toggle("下发音频链接", isOn: $manager.shareAudioLinks)
            Toggle("成员进出自动暂停", isOn: $manager.autoPauseOnJoinOrLeave)
        } header: {
            Text("房主设置")
        } footer: {
            Text("开启下发后，服务器和房间成员可获取当前音频直链，链接可能带有临时访问凭据。")
        }
        .onChange(of: [manager.allowMemberControl, manager.shareAudioLinks, manager.autoPauseOnJoinOrLeave]) {
            manager.updateSettings()
        }
    }

    @ViewBuilder private func room(_ state: LTWRoomState) -> some View {
        Section {
            Button { copy(state.roomId) } label: {
                Label(state.roomId, systemImage: "doc.on.doc").font(.title2.monospaced().bold())
            }
            LabeledContent(manager.isHost ? "房主" : "听众") {
                Label(manager.wsConnected ? "已连接" : "重连中",
                      systemImage: manager.wsConnected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(manager.wsConnected ? Color.green : Color.orange)
            }
            if let url = manager.inviteURL {
                Button("复制邀请链接") { copy(url.absoluteString) }
                ShareLink(item: url) { Label("分享邀请", systemImage: "square.and.arrow.up") }
            }
        }
        Section("房间成员 · \(state.members.count)") {
            ForEach(state.members) { member in
                LabeledContent(member.nickname, value: member.role == "controller" ? "房主" : "听众")
            }
        }
        if manager.isHost { options }
        Section("当前播放") {
            if let track = state.track { Text("\(track.name) · \(track.artist)") }
            Button("立即同步进度") { Task { await manager.refreshRoomState(forceFollow: true) } }
        }
        Section("播放队列 · \(state.queue.count)") {
            ForEach(state.queue.indices, id: \.self) { index in
                let song = state.queue[index]
                HStack {
                    if index == state.currentIndex { Image(systemName: "speaker.wave.2.fill") }
                    Text("\(song.name) · \(song.artist)").lineLimit(1)
                }
            }
        }
        Section {
            Button("退出房间", role: .destructive) { Task { await manager.leaveRoom() } }
        }
    }

    private func copy(_ value: String) {
        UIPasteboard.general.string = value
        manager.statusMessage = "已复制到剪贴板"
    }
}
