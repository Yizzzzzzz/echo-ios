import SwiftUI
import UIKit

/// 喜马拉雅主播详情页：展示主播头像/昵称/简介/粉丝与专辑数，以及公开专辑分页列表。
@MainActor
struct XimalayaAnchorView: View {
    let uid: String
    let initialAnchor: XimalayaAnchorSummary?

    @EnvironmentObject private var theme: ThemeManager

    @State private var anchor: XimalayaAnchorSummary?
    @State private var albums: [XimalayaAlbumSummary] = []
    @State private var currentPage = 0
    @State private var totalCount = 0
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var copiedNotice = false

    private let pageSize = 20

    init(uid: String, initialAnchor: XimalayaAnchorSummary? = nil) {
        self.uid = uid
        self.initialAnchor = initialAnchor
    }

    init(anchor: XimalayaAnchorSummary) {
        self.uid = anchor.uid
        self.initialAnchor = anchor
    }

    private var effectiveAnchor: XimalayaAnchorSummary {
        anchor ?? initialAnchor ?? XimalayaAnchorSummary(uid: uid, nickname: "喜马拉雅主播")
    }

    private var shareURL: URL? {
        SongShareHelper.ximalayaAnchorURL(uid: uid)
    }

    private var sharePayload: String {
        SongShareHelper.shareText(
            title: effectiveAnchor.nickname,
            subtitle: "喜马拉雅主播",
            url: shareURL
        )
    }

    private var isNumericUid: Bool {
        SongShareHelper.isValidXimalayaId(uid)
    }

    var body: some View {
        List {
            Section {
                anchorHeaderCard
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .echoRowBackground()
            }

            Section {
                if !isNumericUid {
                    Text("当前主播仅由搜索结果派生，缺少数字主播 ID，暂无法加载公开专辑。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .echoRowBackground()
                } else if isLoading && albums.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载主播公开专辑…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .echoRowBackground()
                } else if let errorMessage, albums.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Button("重试") {
                            Task { await load(reset: true) }
                        }
                        .buttonStyle(.echoBorderlessCapsule)
                    }
                    .padding(.vertical, 6)
                    .echoRowBackground()
                } else if albums.isEmpty {
                    Text("该主播暂无公开专辑")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .echoRowBackground()
                } else {
                    ForEach(albums) { album in
                        NavigationLink {
                            XimalayaAlbumView(albumId: album.id, initialAlbum: album)
                        } label: {
                            XimalayaAlbumListRow(album: album)
                        }
                        .echoRowBackground()
                    }

                    if hasMore {
                        HStack {
                            Spacer()
                            if isLoadingMore {
                                ProgressView()
                            } else {
                                Button("加载更多专辑") {
                                    Task { await load(reset: false) }
                                }
                                .font(.subheadline.weight(.medium))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                        .echoRowBackground()
                    }
                }
            } header: {
                if totalCount > 0 {
                    Text("公开专辑（共 \(totalCount) 张）")
                } else {
                    Text("公开专辑")
                }
            }
        }
        .listStyle(.insetGrouped)
        .echoListBackground()
        .navigationTitle(effectiveAnchor.nickname)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: sharePayload) {
                        Label("分享主播", systemImage: "square.and.arrow.up")
                    }
                    if let shareURL {
                        Button {
                            UIPasteboard.general.string = shareURL.absoluteString
                            copiedNotice = true
                        } label: {
                            Label("复制主播链接", systemImage: "link")
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("分享主播")
            }
        }
        .alert("已复制链接", isPresented: $copiedNotice) {
            Button("好", role: .cancel) {}
        }
        .refreshable {
            await load(reset: true)
        }
        .task {
            if isNumericUid && albums.isEmpty {
                await load(reset: true)
            } else {
                isLoading = false
            }
        }
    }

    private var anchorHeaderCard: some View {
        let info = effectiveAnchor
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ArtistAvatarView(name: info.nickname, size: 62, avatarURL: info.avatarURL)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.nickname)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    let statsText = formatStats(info)
                    if !statsText.isEmpty {
                        Text(statsText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("喜马拉雅主播")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if !info.description.isEmpty {
                Text(info.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func formatStats(_ info: XimalayaAnchorSummary) -> String {
        var parts: [String] = []
        if let followers = info.followerCount, followers > 0 {
            parts.append("\(Self.formatCompactCount(followers)) 粉丝")
        }
        if let albumCount = info.albumCount, albumCount > 0 {
            parts.append("\(albumCount) 张专辑")
        } else if totalCount > 0 {
            parts.append("\(totalCount) 张专辑")
        }
        if let trackCount = info.trackCount, trackCount > 0 {
            parts.append("\(trackCount) 条声音")
        }
        return parts.joined(separator: " · ")
    }

    private static func formatCompactCount(_ count: Int64) -> String {
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000.0)
        }
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000.0)
        }
        return "\(count)"
    }

    private func load(reset: Bool) async {
        guard isNumericUid else {
            isLoading = false
            return
        }
        if reset {
            isLoading = true
            errorMessage = nil
        } else {
            guard hasMore, !isLoadingMore else { return }
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }

        let targetPage = reset ? 1 : currentPage + 1
        let cookie = PlatformCredentialStore.shared.loadCredentialIfEnabled(for: .ximalaya)
        do {
            let page = try await XimalayaClient().anchorPage(
                uid: uid,
                page: targetPage,
                pageSize: pageSize,
                fallbackAnchor: anchor ?? initialAnchor,
                cookie: cookie
            )
            if reset || anchor == nil {
                anchor = page.anchor
            }
            if reset {
                albums = page.albums
            } else {
                albums = XimalayaDeduplicator.appendUniqueAlbums(existing: albums, incoming: page.albums)
            }
            currentPage = page.page
            totalCount = max(page.totalCount, albums.count)
            hasMore = page.hasMore
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 喜马拉雅专辑列表通用行（搜索专辑 / 主播公开专辑 / 我的订阅共用）。
@MainActor
struct XimalayaAlbumListRow: View {
    let album: XimalayaAlbumSummary

    var body: some View {
        HStack(spacing: 12) {
            SongArtworkView(url: album.coverURL, size: 54, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(album.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if album.isPaid {
                        XimalayaPaidBadgeView(badge: .paid)
                    }
                }
                let metaParts: [String] = [
                    album.anchorName.isEmpty ? nil : album.anchorName,
                    album.trackCount > 0 ? "\(album.trackCount) 集" : nil,
                    album.isFinished ? "已完结" : nil,
                    album.categoryTitle
                ].compactMap { $0 }
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let lastTitle = album.lastTrackTitle, !lastTitle.isEmpty {
                    Text("最近更新：\(lastTitle)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else if !album.intro.isEmpty {
                    Text(album.intro)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
