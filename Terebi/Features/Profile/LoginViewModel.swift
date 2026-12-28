import Foundation
import Observation
import UIKit
import WebKit

@MainActor
@Observable
final class LoginViewModel {
    enum Phase: Equatable {
        case loading
        case waiting
        case scanned
        case expired
        case failed(String)
        case success
    }

    private(set) var phase: Phase = .loading
    private(set) var qrImage: UIImage?

    private var pollTask: Task<Void, Never>?
    private var generation = 0
    private var isCancelled = false

    func start() async {
        generation += 1
        let currentGeneration = generation
        isCancelled = false
        pollTask?.cancel()
        pollTask = nil
        phase = .loading
        qrImage = nil

        do {
            let info = try await PassportClient.shared.generate()
            guard !isCancelled, !Task.isCancelled, generation == currentGeneration else { return }
            qrImage = QRCodeRenderer.image(from: info.url)
            phase = .waiting
            startPolling(key: info.key)
        } catch {
            guard !isCancelled, !Task.isCancelled, generation == currentGeneration else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        isCancelled = true
        generation += 1
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling(key: String) {
        pollTask?.cancel()
        let currentGeneration = generation
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self else { return }

                do {
                    let result = try await PassportClient.shared.poll(key: key)
                    guard !Task.isCancelled, self.generation == currentGeneration else { return }
                    switch result.status {
                    case .pending:
                        if self.phase != .waiting {
                            self.phase = .waiting
                        }
                    case .scanned:
                        self.phase = .scanned
                    case .expired:
                        self.phase = .expired
                        return
                    case .confirmed:
                        if let cookie = result.cookie {
                            await AuthStore.shared.completeLogin(cookie: cookie)
                            guard !Task.isCancelled, self.generation == currentGeneration else { return }
                            self.phase = AuthStore.shared.isLoggedIn
                                ? .success
                                : .failed(AuthStore.shared.restoreError ?? "登录验证失败，请重试")
                        } else {
                            self.phase = .failed("未获取到登录凭证")
                        }
                        return
                    }
                } catch {
                    guard !Task.isCancelled, self.generation == currentGeneration else { return }
                    self.phase = .failed(error.localizedDescription)
                    return
                }
            }
        }
    }
}

@MainActor
@Observable
final class WebLoginController {
    let page: WebPage
    private(set) var isCompleting = false
    private(set) var isLoggedIn = false
    private(set) var errorMessage: String?

    private let dataStore: WKWebsiteDataStore
    private let cookieObserver = WebLoginCookieObserver()
    private var hasStarted = false
    private var navigationTask: Task<Void, Never>?

    init() {
        let store = WKWebsiteDataStore.nonPersistent()
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = store
        let webPage = WebPage(
            configuration: configuration,
            navigationDecider: WebLoginNavigationDecider()
        )
        webPage.customUserAgent = PassportClient.mobileSafariUserAgent
        self.dataStore = store
        self.page = webPage
        self.cookieObserver.onCookiesChanged = { [weak self] cookieStore in
            self?.inspectCookies(in: cookieStore)
        }
        store.httpCookieStore.add(cookieObserver)
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true
        loadLoginPage()
    }

    func reload() {
        errorMessage = nil
        loadLoginPage()
    }

    func stop() {
        navigationTask?.cancel()
        navigationTask = nil
        page.stopLoading()
        dataStore.httpCookieStore.remove(cookieObserver)
    }

    private func loadLoginPage() {
        navigationTask?.cancel()
        navigationTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in self.page.load(PassportClient.webLoginURL) {
                    if event == .committed || event == .finished {
                        self.inspectCookies(in: self.dataStore.httpCookieStore)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let nsError = error as NSError
                // Bilibili post-login redirects often cancel the previous frame load.
                if nsError.code == NSURLErrorCancelled || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102) {
                    return
                }
                if !self.isCompleting && !self.isLoggedIn {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func inspectCookies(in cookieStore: WKHTTPCookieStore) {
        guard !isCompleting, !isLoggedIn else { return }
        cookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.isCompleting, !self.isLoggedIn else { return }
            guard let cookie = PassportClient.webViewCookieString(from: cookies) else { return }

            self.isCompleting = true
            self.errorMessage = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                await AuthStore.shared.completeLogin(cookie: cookie)
                if AuthStore.shared.isLoggedIn {
                    self.isLoggedIn = true
                } else {
                    self.isCompleting = false
                    self.errorMessage = AuthStore.shared.restoreError ?? "登录验证失败，请重试"
                }
            }
        }
    }
}

@MainActor
private final class WebLoginCookieObserver: NSObject, WKHTTPCookieStoreObserver {
    var onCookiesChanged: ((WKHTTPCookieStore) -> Void)?

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        onCookiesChanged?(cookieStore)
    }
}

private struct WebLoginNavigationDecider: WebPage.NavigationDeciding {
    @MainActor
    func decidePolicy(
        for action: WebPage.NavigationAction,
        preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url,
              let scheme = url.scheme?.lowercased()
        else {
            return .allow
        }

        if scheme == "http" || scheme == "https" {
            let host = url.host?.lowercased() ?? ""
            if host == "apps.apple.com" || host == "itunes.apple.com" {
                return .cancel
            }
            return .allow
        }

        if scheme == "about" || scheme == "blob" || scheme == "data" {
            return .allow
        }

        return .cancel
    }
}
