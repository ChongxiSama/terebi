import Foundation
import Observation

struct UserProfile: Sendable, Equatable {
    let mid: Int64
    let name: String
    let faceURL: URL?
    let vipLabel: String?
    let level: Int
    let followers: Int
    let following: Int
    let coins: Double

    init(
        mid: Int64,
        name: String,
        faceURL: URL?,
        vipLabel: String?,
        level: Int,
        followers: Int,
        following: Int,
        coins: Double = 0
    ) {
        self.mid = mid
        self.name = name
        self.faceURL = faceURL
        self.vipLabel = vipLabel
        self.level = level
        self.followers = followers
        self.following = following
        self.coins = coins
    }
}

@MainActor
@Observable
final class AuthStore {
    static let shared = AuthStore()

    private(set) var profile: UserProfile?
    private(set) var isRestoring = true
    private(set) var hasStoredSession = false
    private(set) var restoreError: String?

    var isLoggedIn: Bool {
        profile != nil
    }

    private var restoreTask: Task<Void, Never>?
    private var sessionUpdateTask: Task<Void, Never>?
    private(set) var sessionID = UUID()
    private var profileRequestID = UUID()

    private init() {}

    func restore() async {
        guard isRestoring else { return }
        if let restoreTask {
            await restoreTask.value
            return
        }
        let id = sessionID
        let task = Task { @MainActor [weak self] in
            guard let self, self.sessionID == id, !Task.isCancelled else { return }
            let request = UUID()
            self.profileRequestID = request
            defer {
                if self.sessionID == id {
                    self.isRestoring = false
                    self.restoreTask = nil
                }
            }

            guard let cookie = KeychainStore.load(.loginCookie), !cookie.isEmpty else {
                self.hasStoredSession = false
                return
            }
            self.hasStoredSession = true
            await self.updateSessionCookie(cookie).value
            guard self.sessionID == id, self.profileRequestID == request, !Task.isCancelled else { return }
            do {
                let profile = try await BiliAPI.navProfile()
                guard self.sessionID == id, self.profileRequestID == request, !Task.isCancelled else { return }
                if let profile {
                    self.profile = profile
                    self.restoreError = nil
                    Task {
                        async let blockSync: Void = BlocklistStore.shared.syncIfLoggedIn()
                        async let unreadSync: Void = NotificationsStore.shared.refreshUnread()
                        _ = await (blockSync, unreadSync)
                    }
                } else {
                    self.logout()
                }
            } catch APIError.server(let code, _) where code == -101 {
                guard self.sessionID == id, self.profileRequestID == request, !Task.isCancelled else { return }
                self.logout()
            } catch {
                guard self.sessionID == id, self.profileRequestID == request, !Task.isCancelled else { return }
                self.profile = nil
                self.restoreError = error.localizedDescription
            }
        }
        restoreTask = task
        await task.value
    }

    func refreshProfile() async {
        guard hasStoredSession || profile != nil else { return }
        let session = sessionID
        let request = UUID()
        profileRequestID = request
        do {
            let profile = try await BiliAPI.navProfile()
            guard sessionID == session, profileRequestID == request, !Task.isCancelled else { return }
            if let profile {
                self.profile = profile
                hasStoredSession = true
                restoreError = nil
                Task {
                    async let blockSync: Void = BlocklistStore.shared.syncIfLoggedIn()
                    async let unreadSync: Void = NotificationsStore.shared.refreshUnread()
                    _ = await (blockSync, unreadSync)
                }
            } else {
                logout()
            }
        } catch APIError.server(let code, _) where code == -101 {
            guard sessionID == session, profileRequestID == request, !Task.isCancelled else { return }
            logout()
        } catch {
            guard sessionID == session, profileRequestID == request, !Task.isCancelled else { return }
            restoreError = error.localizedDescription
        }
    }

    func completeLogin(cookie: String) async {
        guard !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        invalidateSession()
        let id = sessionID
        KeychainStore.save(cookie, for: .loginCookie)
        await updateSessionCookie(cookie).value
        guard sessionID == id else { return }
        hasStoredSession = true
        restoreError = nil
        await refreshProfile()
    }

    func logout() {
        invalidateSession()
        KeychainStore.delete(.loginCookie)
        _ = updateSessionCookie(nil)
    }

    private func invalidateSession() {
        sessionID = UUID()
        profileRequestID = UUID()
        restoreTask?.cancel()
        restoreTask = nil
        isRestoring = false
        profile = nil
        hasStoredSession = false
        restoreError = nil
        BlocklistStore.shared.clearSessionOnLogout()
        NotificationsStore.shared.reset()
    }

    func waitForSessionCookie() async {
        await sessionUpdateTask?.value
    }

    private func updateSessionCookie(_ cookie: String?) -> Task<Void, Never> {
        let previous = sessionUpdateTask
        let task = Task {
            await previous?.value
            if let cookie {
                await HTTPClient.shared.setLoginCookie(cookie)
            } else {
                let previousCookie = await HTTPClient.shared.takeLoginCookie()
                if let previousCookie {
                    Task { await HTTPClient.shared.revokeLoginCookie(previousCookie) }
                }
            }
            await WBISigner.shared.invalidate()
        }
        sessionUpdateTask = task
        PlaybackCoordinator.shared.reloadStreamsForSessionChange()
        return task
    }
}
