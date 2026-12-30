import Foundation

extension ListeningAdmission: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .allowed: return nil
        case .blocked(.cloud): return "请先退出云端一起听房间"
        case .blocked(.lan): return "请先退出局域网一起听房间"
        case .blocked(.dlna): return "请先停止 DLNA 投屏"
        }
    }
}

/// All admission checks and the first state change happen on the main actor,
/// before suspending for network I/O.
@MainActor
final class ListenTogetherCoordinator {
    static let shared = ListenTogetherCoordinator()
    private var cloud: ListenTogetherManager { .shared }
    private var lan: LanListenTogetherManager { .shared }
    var isInAnyRoom: Bool { cloud.isInRoom || lan.active }
    var isListener: Bool { cloud.isListener || (lan.active && !lan.hosting) }
    var canPlayPause: Bool { lan.active ? lan.canPlayPause : cloud.canControlPlayback }
    var canSeek: Bool { lan.active ? lan.canSeek : cloud.canControlPlayback }
    var isApplyingRemoteState: Bool { cloud.isApplyingRemoteState || lan.applying }

    func admission(_ target: ListeningRoute) -> ListeningAdmission {
        ListeningAdmission.check(target, cloud: cloud.isInRoom || cloud.enteringRoom, lan: lan.active,
                                 dlna: DlnaCastManager.shared.occupiesPlayback)
    }

    enum Command {
        case play, pause, toggle, next, previous, seek(Double), select(Song, [Song]?)
        case move(IndexSet, Int), remove(IndexSet), clear, enqueue(Song, Bool), mode(PlayMode), unsupported
    }

    /// A forwarded or refused command must never fall through to local playback.
    func intercept(_ command: Command) -> Bool {
        guard lan.active else { return false }
        if !lan.applying { lan.control(command) }
        return true
    }

    func permitLocalAction() -> Bool { !lan.active && cloud.permitLocalAction() }
    func publish(_ type: String, position: Double? = nil) {
        if !lan.active && !isApplyingRemoteState { cloud.publish(type, position: position) }
    }
}
