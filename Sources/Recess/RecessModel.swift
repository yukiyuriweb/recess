import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class RecessModel: ObservableObject {
    static let shared = RecessModel()
    static let defaultURL = "http://192.168.11.1"
    static let defaultUsername = "admin"
    static let pauseOptions = [1, 2, 6]

    private enum DefaultsKey {
        static let routerURL = "routerURL"
        static let username = "username"
        static let pausedUntil = "pausedUntil"
        static let registeredOpenAtLogin = "registeredOpenAtLogin"
    }

    private let client = RouterClient()
    private let sshInspector = SSHHostInspector()
    private var refreshTask: Task<Void, Never>?
    private var refreshID: UUID?
    private var detailTask: Task<Void, Never>?
    private var expirationTask: Task<Void, Never>?

    @Published var routerURLString: String
    @Published var username: String
    @Published var hasPassword: Bool
    @Published var openAtLogin = false
    @Published var routerStatus: RouterStatus?
    @Published var pausedUntil: Date?
    @Published var isBusy = false
    @Published var isRefreshing = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var showSettings = false

    @Published var snapshot: RouterSnapshot?
    @Published var sshHosts: [SSHHostInfo] = []
    @Published var isLoadingDetails = false
    @Published var detailsError: String?

    init() {
        let defaults = UserDefaults.standard
        let savedURL = defaults.string(forKey: DefaultsKey.routerURL) ?? Self.defaultURL
        let savedUser = defaults.string(forKey: DefaultsKey.username) ?? Self.defaultUsername
        self.routerURLString = savedURL
        self.username = savedUser
        self.hasPassword = Keychain.hasPassword()
        registerAtLoginOnce()
        self.openAtLogin = SMAppService.mainApp.status == .enabled

        let timestamp = defaults.double(forKey: DefaultsKey.pausedUntil)
        if timestamp > 0 {
            let date = Date(timeIntervalSince1970: timestamp)
            if date > Date() {
                self.pausedUntil = date
                scheduleExpiration(for: date)
            } else {
                defaults.removeObject(forKey: DefaultsKey.pausedUntil)
            }
        }
    }

    var activePausedUntil: Date? {
        guard let pausedUntil, pausedUntil > Date() else { return nil }
        return pausedUntil
    }

    var menuBarSymbol: String {
        activePausedUntil != nil ? "pause.circle.fill" : "timer"
    }

    var badgeText: String {
        if let until = activePausedUntil {
            return String.localizedStringWithFormat(
                String(localized: "Paused until %@"),
                Self.shortTimeFormatter.string(from: until)
            )
        }
        if isRefreshing && routerStatus == nil {
            return String(localized: "Checking…")
        }
        switch routerStatus {
        case .signedIn(let enabled):
            if enabled == true { return String(localized: "Timer On") }
            if enabled == false { return String(localized: "Timer Off") }
            return String(localized: "Signed In")
        case .signedOut:
            return String(localized: "Signed Out")
        case nil:
            return String(localized: "Offline")
        }
    }

    var badgeColor: Color {
        if activePausedUntil != nil { return .accentColor }
        switch routerStatus {
        case .signedIn(true): return .green
        case .signedIn(false): return .secondary
        case .signedIn(nil): return .secondary
        case .signedOut: return .orange
        case nil: return .secondary
        }
    }

    func refreshStatus() {
        pruneExpiredPause()
        openAtLogin = SMAppService.mainApp.status == .enabled
        cancelRefresh()
        guard let url = Self.normalizedBaseURL(from: routerURLString) else {
            routerStatus = nil
            return
        }
        let id = UUID()
        refreshID = id
        isRefreshing = true
        refreshTask = Task {
            defer {
                if refreshID == id {
                    isRefreshing = false
                    refreshTask = nil
                    refreshID = nil
                }
            }
            do {
                let status = try await client.fetchStatus(baseURL: url)
                guard !Task.isCancelled, refreshID == id else { return }
                routerStatus = status
            } catch {
                guard !Task.isCancelled, refreshID == id else { return }
                routerStatus = nil
            }
        }
    }

    func pause(hours: Int) {
        submit(hours: hours)
    }

    func resume() {
        submit(hours: 0)
    }

    func saveSettings(url: String, username: String, password: String) -> Bool {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateURL = trimmedURL.isEmpty ? Self.defaultURL : trimmedURL
        guard let normalized = Self.normalizedBaseURL(from: candidateURL) else {
            errorMessage = RouterError.invalidURL.errorDescription
            statusMessage = nil
            return false
        }

        if !password.isEmpty {
            do {
                try Keychain.savePassword(password)
                hasPassword = true
            } catch {
                errorMessage = error.localizedDescription
                statusMessage = nil
                return false
            }
        }

        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        routerURLString = normalized.absoluteString
        self.username = trimmedUser.isEmpty ? Self.defaultUsername : trimmedUser

        let defaults = UserDefaults.standard
        defaults.set(routerURLString, forKey: DefaultsKey.routerURL)
        defaults.set(self.username, forKey: DefaultsKey.username)

        errorMessage = nil
        statusMessage = String(localized: "Settings saved.")
        showSettings = false
        refreshStatus()
        return true
    }

    enum URLAction: Equatable {
        case pause(Int)
        case resume
    }

    func handleURL(_ url: URL) {
        switch Self.parseURL(url) {
        case .pause(let hours):
            pause(hours: hours)
        case .resume:
            resume()
        case nil:
            break
        }
    }

    static func parseURL(_ url: URL) -> URLAction? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "recess",
              let action = components.host?.lowercased(),
              components.path.isEmpty || components.path == "/" else {
            return nil
        }
        switch action {
        case "pause":
            guard let raw = components.queryItems?.first(where: { $0.name == "hours" })?.value,
                  let hours = Int(raw),
                  (1...12).contains(hours) else {
                return nil
            }
            return .pause(hours)
        case "resume":
            return .resume
        default:
            return nil
        }
    }

    func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            UserDefaults.standard.set(true, forKey: DefaultsKey.registeredOpenAtLogin)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func registerAtLoginOnce() {
        guard !UserDefaults.standard.bool(forKey: DefaultsKey.registeredOpenAtLogin) else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: DefaultsKey.registeredOpenAtLogin)
        } catch {
            NSLog("Recess couldn't register to open at login: %@", error.localizedDescription)
        }
    }

    func openAdminPage() {
        guard let url = Self.normalizedBaseURL(from: routerURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    func sshHost(for device: RouterDevice) -> SSHHostInfo? {
        sshHosts.first { $0.matches(device: device) }
    }

    func refreshDetails() {
        guard !isLoadingDetails, !isBusy else { return }
        guard let url = Self.normalizedBaseURL(from: routerURLString) else {
            detailsError = RouterError.invalidURL.errorDescription
            return
        }
        cancelRefresh()
        detailTask?.cancel()
        let user = username.isEmpty ? Self.defaultUsername : username
        let password = Keychain.loadPassword()
        isLoadingDetails = true
        detailsError = nil

        detailTask = Task {
            defer {
                isLoadingDetails = false
                detailTask = nil
            }
            async let sshResult = sshInspector.inspectAll()
            do {
                let result = try await client.fetchSnapshot(baseURL: url, username: user, password: password)
                guard !Task.isCancelled else { return }
                snapshot = result.snapshot
                routerStatus = result.signedOut ? .signedOut : .signedIn(kidsTimerEnabled: result.snapshot.kidsTimerEnabled)
            } catch {
                guard !Task.isCancelled else { return }
                detailsError = error.localizedDescription
            }
            let hosts = await sshResult
            guard !Task.isCancelled else { return }
            sshHosts = hosts
        }
    }

    // MARK: - Private

    private func submit(hours: Int) {
        guard !isBusy else { return }
        guard let url = Self.normalizedBaseURL(from: routerURLString) else {
            errorMessage = RouterError.invalidURL.errorDescription
            statusMessage = nil
            return
        }
        cancelRefresh()
        cancelDetails()
        let user = username.isEmpty ? Self.defaultUsername : username
        let password = Keychain.loadPassword()

        isBusy = true
        errorMessage = nil
        statusMessage = String(localized: "Sending…")

        Task {
            defer { isBusy = false }
            do {
                let result = try await client.setCancelHours(hours, baseURL: url, username: user, password: password)
                if hours > 0 {
                    let until = Date().addingTimeInterval(Double(hours) * 3600)
                    setPausedUntil(until)
                    statusMessage = String.localizedStringWithFormat(
                        String(localized: "Paused for %d hour(s)."),
                        hours
                    )
                } else {
                    setPausedUntil(nil)
                    statusMessage = String(localized: "Resumed timer.")
                }
                routerStatus = result.signedOut ? .signedOut : .signedIn(kidsTimerEnabled: result.kidsTimerEnabled)
            } catch {
                statusMessage = nil
                errorMessage = error.localizedDescription
                if case RouterError.missingPassword = error {
                    showSettings = true
                }
            }
        }
    }

    private func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        isRefreshing = false
    }

    private func cancelDetails() {
        detailTask?.cancel()
        detailTask = nil
        isLoadingDetails = false
    }

    private func setPausedUntil(_ date: Date?) {
        expirationTask?.cancel()
        expirationTask = nil
        pausedUntil = date
        let defaults = UserDefaults.standard
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: DefaultsKey.pausedUntil)
            scheduleExpiration(for: date)
        } else {
            defaults.removeObject(forKey: DefaultsKey.pausedUntil)
        }
    }

    private func scheduleExpiration(for date: Date) {
        expirationTask?.cancel()
        let delay = date.timeIntervalSinceNow
        guard delay > 0 else {
            pruneExpiredPause()
            return
        }
        expirationTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            pruneExpiredPause()
        }
    }

    private func pruneExpiredPause() {
        if let pausedUntil, pausedUntil <= Date() {
            setPausedUntil(nil)
        }
    }

    static func normalizedBaseURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
}
