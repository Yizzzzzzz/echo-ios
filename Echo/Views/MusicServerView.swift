import SwiftUI

/// 032 音乐服务器（Navidrome / Subsonic）配置、浏览与清单导出页
@MainActor
struct MusicServerView: View {
    @State private var baseURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var statusText: String?
    @State private var errorText: String?
    @State private var isBusy = false
    @State private var artists: [SubsonicArtist] = []

    private let client = SubsonicClient()

    private var config: SubsonicServerConfig {
        SubsonicServerConfig(baseURL: baseURL, username: username)
    }

    var body: some View {
        List {
            Section {
                TextField("服务器地址（如 https://music.example.com）", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("用户名", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码（保存至 Keychain）", text: $password)
            } header: {
                Text("Navidrome / Subsonic 配置")
            } footer: {
                Text("使用 Subsonic API token + salt (MD5) 鉴权。当前支持连通性测试、艺术家/专辑浏览及清单导出，歌曲直接播放尚未接入 Resolver。")
            }

            Section {
                Button {
                    saveConfig()
                    Task { await testConnection() }
                } label: {
                    HStack {
                        Label("保存并测试连接（ping）", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        if isBusy { ProgressView() }
                    }
                }
                .disabled(isBusy || !config.isValid || password.isEmpty)

                Button {
                    saveConfig()
                    Task { await loadArtists() }
                } label: {
                    Label("加载艺术家列表", systemImage: "music.mic")
                }
                .disabled(isBusy || !config.isValid || password.isEmpty)

                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if !artists.isEmpty {
                Section("艺术家 (\(artists.count))") {
                    ForEach(artists) { artist in
                        NavigationLink {
                            SubsonicArtistDetailView(
                                config: config,
                                password: password,
                                artist: artist
                            )
                        } label: {
                            HStack {
                                Text(artist.name)
                                Spacer()
                                Text("\(artist.albumCount) 张专辑")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("音乐服务器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadSavedConfig)
    }

    private func loadSavedConfig() {
        if let data = UserDefaults.standard.data(forKey: SubsonicServerConfig.configStorageKey),
           let saved = try? JSONDecoder().decode(SubsonicServerConfig.self, from: data) {
            baseURL = saved.baseURL
            username = saved.username
        }
        if password.isEmpty {
            password = KeychainStore.load(account: SubsonicServerConfig.passwordKeychainAccount)
        }
    }

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: SubsonicServerConfig.configStorageKey)
        }
        KeychainStore.save(password, account: SubsonicServerConfig.passwordKeychainAccount)
    }

    private func testConnection() async {
        isBusy = true
        errorText = nil
        statusText = nil
        defer { isBusy = false }
        do {
            let info = try await client.ping(config: config, password: password)
            statusText = "连接成功：\(info)"
        } catch {
            errorText = "连接失败：\(error.localizedDescription)"
        }
    }

    private func loadArtists() async {
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            artists = try await client.getArtists(config: config, password: password)
            statusText = "已加载 \(artists.count) 位艺术家"
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
    }
}

@MainActor
private struct SubsonicArtistDetailView: View {
    let config: SubsonicServerConfig
    let password: String
    let artist: SubsonicArtist

    @State private var albums: [SubsonicAlbum] = []
    @State private var isLoading = false
    @State private var errorText: String?

    private let client = SubsonicClient()

    var body: some View {
        List {
            if isLoading {
                ProgressView("正在加载专辑…")
            } else if let errorText {
                Text(errorText).foregroundStyle(.red)
            } else if albums.isEmpty {
                Text("暂无专辑").foregroundStyle(.secondary)
            } else {
                Section("专辑 (\(albums.count))") {
                    ForEach(albums) { album in
                        NavigationLink {
                            SubsonicAlbumDetailView(config: config, password: password, album: album)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.name).font(.body.weight(.medium))
                                Text("\(album.songCount) 首\(album.year.map { " · \($0)" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            errorText = nil
            defer { isLoading = false }
            do {
                albums = try await client.getArtistAlbums(config: config, password: password, artistId: artist.id)
            } catch {
                errorText = "加载专辑失败：\(error.localizedDescription)"
            }
        }
    }
}

@MainActor
private struct SubsonicAlbumDetailView: View {
    let config: SubsonicServerConfig
    let password: String
    let album: SubsonicAlbum

    @State private var tracks: [SubsonicTrack] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var jsonExportURL: URL?
    @State private var m3uExportURL: URL?

    private let client = SubsonicClient()

    var body: some View {
        List {
            Section {
                Text("当前版本支持浏览专辑曲目及导出 JSON / M3U 清单；Subsonic 音频流播放尚未接入 Resolver。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !tracks.isEmpty {
                Section("导出清单") {
                    if let jsonExportURL {
                        ShareLink(item: jsonExportURL) {
                            Label("导出 JSON 清单", systemImage: "doc.text")
                        }
                    }
                    if let m3uExportURL {
                        ShareLink(item: m3uExportURL) {
                            Label("导出 M3U 播放列表", systemImage: "list.bullet.rectangle")
                        }
                    }
                }
            }

            if isLoading {
                ProgressView("正在加载曲目…")
            } else if let errorText {
                Text(errorText).foregroundStyle(.red)
            } else {
                Section("曲目 (\(tracks.count))") {
                    ForEach(tracks) { track in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).font(.body.weight(.medium))
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if track.duration > 0 {
                                Text(String(format: "%02d:%02d", track.duration / 60, track.duration % 60))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            errorText = nil
            defer { isLoading = false }
            do {
                let loaded = try await client.getAlbumTracks(config: config, password: password, albumId: album.id)
                tracks = loaded
                prepareExports(tracks: loaded)
            } catch {
                errorText = "加载曲目失败：\(error.localizedDescription)"
            }
        }
    }

    private func prepareExports(tracks: [SubsonicTrack]) {
        if let jsonData = try? JSONEncoder().encode(tracks) {
            jsonExportURL = try? SubsonicClient.writeTempExportFile(filename: "\(album.name).json", content: jsonData)
        }
        let m3uText = SubsonicClient.exportM3U(title: album.name, tracks: tracks)
        if let m3uData = m3uText.data(using: .utf8) {
            m3uExportURL = try? SubsonicClient.writeTempExportFile(filename: "\(album.name).m3u", content: m3uData)
        }
    }
}
