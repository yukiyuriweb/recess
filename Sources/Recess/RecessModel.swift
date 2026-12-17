import AppKit
import Foundation
import SwiftUI

@MainActor
final class RecessModel: ObservableObject {
    static let defaultURL = "http://192.168.11.1"
    static let defaultUsername = "admin"
    static let pauseOptions = [1, 2, 6]

    private enum DefaultsKey {
        static let routerURL = "routerURL"
        static let username = "username"
        static let pausedUntil = "pausedUntil"
    }

    private let client = RouterClient()

    @Published var routerURLString: String
    @Published var username: String
    @Published var hasPassword: Bool
    @Published var routerStatus: RouterStatus?
    @Published var pausedUntil: Date?
    @Published var isBusy = false
    @Published var isRefreshing = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var showSettings = false

    init() {
        let defaults = UserDefaults.standard
        let savedURL = defaults.string(forKey: DefaultsKey.routerURL) ?? Self.defaultURL
        let savedUser = defaults.string(forKey: DefaultsKey.username) ?? Self.defaultUsername
        self.routerURLString = savedURL
        self.username = savedUser
        self.hasPassword = Keychain.loadPassword() != nil

        let timestamp = defaults.double(forKey: DefaultsKey.pausedUntil)
        if timestamp > 0 {
            let date = Date(timeIntervalSince1970: timestamp)
            if date > Date() {
                self.pausedUntil = date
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
            return String(localized: "Timer On")
        case .signedOut:
            return String(localized: "Signed Out")
        case nil:
            return String(localized: "Offline")
        }
    }

    var badgeColor: Color {
        if activePausedUntil != nil { return .blue }
        switch routerStatus {
        case .signedIn(true): return .green
        case .signedIn(false): return .secondary
        case .signedIn(nil): return .green
        case .signedOut: return .orange
        case nil: return .secondary
        }
    }

    func refreshStatus() {
        pruneExpiredPause()
        guard let url = normalizedBaseURL() else {
            routerStatus = nil
            return
        }
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            do {
                routerStatus = try await client.fetchStatus(baseURL: url)
            } catch {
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

    func saveSettings(url: String, username: String, password: String) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        routerURLString = trimmedURL.isEmpty ? Self.defaultURL : trimmedURL
        self.username = trimmedUser.isEmpty ? Self.defaultUsername : trimmedUser

        let defaults = UserDefaults.standard
        defaults.set(routerURLString, forKey: DefaultsKey.routerURL)
        defaults.set(self.username, forKey: DefaultsKey.username)

        if !password.isEmpty {
            Keychain.savePassword(password)
            hasPassword = true
        }

        errorMessage = nil
        statusMessage = String(localized: "Settings saved.")
        showSettings = false
        refreshStatus()
    }

    func openAdminPage() {
        guard let url = normalizedBaseURL() else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Private

    private func submit(hours: Int) {
        guard !isBusy else { return }
        guard let url = normalizedBaseURL() else {
            errorMessage = RouterError.invalidURL.errorDescription
            statusMessage = nil
            return
        }
        let user = username.isEmpty ? Self.defaultUsername : username
        let password = Keychain.loadPassword()

        isBusy = true
        errorMessage = nil
        statusMessage = String(localized: "Sending…")

        Task {
            defer { isBusy = false }
            do {
                try await client.setCancelHours(hours, baseURL: url, username: user, password: password)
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
                routerStatus = .signedIn(kidsTimerEnabled: true)
            } catch {
                statusMessage = nil
                errorMessage = error.localizedDescription
                if case RouterError.missingPassword = error {
                    showSettings = true
                }
            }
        }
    }

    private func setPausedUntil(_ date: Date?) {
        pausedUntil = date
        let defaults = UserDefaults.standard
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: DefaultsKey.pausedUntil)
        } else {
            defaults.removeObject(forKey: DefaultsKey.pausedUntil)
        }
    }

    private func pruneExpiredPause() {
        if let pausedUntil, pausedUntil <= Date() {
            setPausedUntil(nil)
        }
    }

    private func normalizedBaseURL() -> URL? {
        let trimmed = routerURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme,
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            return nil
        }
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
