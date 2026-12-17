import CommonCrypto
import CryptoKit
import Foundation

enum RouterError: LocalizedError {
    case invalidURL
    case invalidHours
    case missingPassword
    case loginFailed(String)
    case alreadySignedInElsewhere
    case missingToken
    case httpStatus(Int)
    case kidsTimerDisabled

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            String(localized: "Invalid router URL.")
        case .invalidHours:
            String(localized: "Invalid pause duration.")
        case .missingPassword:
            String(localized: "Password is required to sign in.")
        case .loginFailed(let detail):
            String.localizedStringWithFormat(
                String(localized: "Sign-in failed (%@). Check your username and password."),
                detail
            )
        case .alreadySignedInElsewhere:
            String(localized: "Another device or browser is signed in to the router. Sign out there or wait a few minutes and try again.")
        case .missingToken:
            String(localized: "Could not read the router token.")
        case .httpStatus(let code):
            String.localizedStringWithFormat(String(localized: "The router returned HTTP %d."), code)
        case .kidsTimerDisabled:
            String(localized: "Kids Timer is currently turned off on the router.")
        }
    }
}

enum RouterStatus: Sendable, Equatable {
    case signedOut
    case signedIn(kidsTimerEnabled: Bool?)
}

/// Client for Buffalo AirStation Arcadyan firmware (tested on WSR-3200AX4S v1.47).
struct RouterClient: Sendable {
    private static let spacerGIFPrefix = "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"

    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpCookieAcceptPolicy = .always
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        ]
        self.cookieStorage = config.httpCookieStorage
        self.session = URLSession(configuration: config)
    }

    /// Reads the current login state and, if signed in, whether Kids Timer is enabled.
    func fetchStatus(baseURL: URL) async throws -> RouterStatus {
        guard try await isSignedIn(baseURL: baseURL) else {
            return .signedOut
        }
        let rootURL = baseURL.appendingPathComponent("/")
        let html = try await getASCII(url: rootURL, referer: rootURL)
        guard let token = Self.extractToken(from: html) else {
            return .signedIn(kidsTimerEnabled: nil)
        }
        let enabled = try await fetchKidsTimerEnabled(baseURL: baseURL, token: token)
        return .signedIn(kidsTimerEnabled: enabled)
    }

    /// Sets the Kids Timer temporary cancel hours (1..12) or 0 to resume immediately.
    /// Returns the observed `kids_timer_enable` state if readable.
    /// If this call had to sign in, it signs back out afterward so other devices are not locked out.
    @discardableResult
    func setCancelHours(_ hours: Int, baseURL: URL, username: String, password: String?) async throws -> (kidsTimerEnabled: Bool?, signedOut: Bool) {
        guard (0...12).contains(hours) else {
            throw RouterError.invalidHours
        }
        var didSignIn = false
        let enabled: Bool?
        do {
            if try await !isSignedIn(baseURL: baseURL) {
                try await signIn(baseURL: baseURL, username: username, password: password)
                didSignIn = true
            }

            let rootURL = baseURL.appendingPathComponent("/")
            var html = try await getASCII(url: rootURL, referer: rootURL)
            if !html.contains("apply_abstract.cgi") {
                try await signIn(baseURL: baseURL, username: username, password: password)
                didSignIn = true
                html = try await getASCII(url: rootURL, referer: rootURL)
            }

            guard let token = Self.extractToken(from: html) else {
                throw RouterError.missingToken
            }

            enabled = try? await fetchKidsTimerEnabled(baseURL: baseURL, token: token)
            if hours > 0, enabled == false {
                throw RouterError.kidsTimerDisabled
            }

            let pairs: [(String, String)] = [
                ("ARC_Kids_Timer_Cancel_Hours", String(hours)),
                ("action", "ui_kids_timer_set_cancel_hours"),
                ("action_params", "blink_time=5"),
                ("httoken", token),
            ]
            guard let body = Self.encodeForm(pairs, token: token) else {
                throw RouterError.missingToken
            }

            var request = URLRequest(url: baseURL.appendingPathComponent("apply_abstract.cgi"))
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue(rootURL.absoluteString, forHTTPHeaderField: "Referer")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.httpBody = Data(body.utf8)

            let (data, response) = try await session.data(for: request)
            try validate(response)
            let responseText = String(data: data, encoding: .isoLatin1) ?? ""
            let landed = response.url?.lastPathComponent.lowercased() ?? ""
            if landed == "login.html"
                || responseText.contains("login.cgi")
                || responseText.contains("form_PASSWORD") {
                throw RouterError.loginFailed("apply->\(landed.isEmpty ? "login" : landed)")
            }
        } catch {
            if didSignIn { await signOutQuietly(baseURL: baseURL) }
            throw error
        }
        let signedOut = didSignIn ? await signOutQuietly(baseURL: baseURL) : false
        return (enabled, signedOut)
    }

    // MARK: - Private HTTP helpers

    private func isSignedIn(baseURL: URL) async throws -> Bool {
        guard var components = URLComponents(url: baseURL.appendingPathComponent("js/login_state.js"), resolvingAgainstBaseURL: false) else {
            throw RouterError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "_", value: Self.timestampMillis())]
        guard let url = components.url else {
            throw RouterError.invalidURL
        }
        let text = try await getASCII(url: url, referer: baseURL.appendingPathComponent("/"))
        return text.contains("parseInt(\"1\")")
    }

    private func signIn(baseURL: URL, username: String, password: String?) async throws {
        guard let password, !password.isEmpty else {
            throw RouterError.missingPassword
        }
        let loginURL = baseURL.appendingPathComponent("login.html")
        let loginHTML = try await getASCII(url: loginURL, referer: loginURL)
        guard let token = Self.extractToken(from: loginHTML) else {
            throw RouterError.missingToken
        }

        let fields: [(String, String)] = [
            ("name", username),
            ("pws", Self.md5Hex(password)),
            ("url", "/"),
            ("mobile", "0"),
            ("httoken", token),
        ]
        let body = fields
            .map { "\(Self.formEncode($0.0))=\(Self.formEncode($0.1))" }
            .joined(separator: "&")

        if let host = baseURL.host,
           let cookie = HTTPCookie(properties: [
               .domain: host,
               .path: "/",
               .name: "mobile",
               .value: "false",
           ]) {
            cookieStorage?.setCookie(cookie)
        }

        var request = URLRequest(url: baseURL.appendingPathComponent("login.cgi"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(loginURL.absoluteString, forHTTPHeaderField: "Referer")
        request.httpBody = Data(body.utf8)

        let (_, response) = try await session.data(for: request)
        try validate(response)

        let landed = response.url?.lastPathComponent.lowercased() ?? ""
        if landed == "loginexclude.html" {
            throw RouterError.alreadySignedInElsewhere
        }
        guard try await isSignedIn(baseURL: baseURL) else {
            throw RouterError.loginFailed("login->\(landed.isEmpty ? "state=0" : landed)")
        }
    }

    @discardableResult
    private func signOutQuietly(baseURL: URL) async -> Bool {
        let logoutURL = baseURL.appendingPathComponent("logout.html")
        guard let html = try? await getASCII(url: logoutURL, referer: baseURL.appendingPathComponent("/")) else {
            return false
        }
        guard html.contains("logout.cgi"), let token = Self.extractToken(from: html) else {
            return (try? await !isSignedIn(baseURL: baseURL)) ?? false
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("logout.cgi"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(logoutURL.absoluteString, forHTTPHeaderField: "Referer")
        request.httpBody = Data("httoken=\(Self.formEncode(token))".utf8)
        guard let (_, response) = try? await session.data(for: request),
              (try? validate(response)) != nil else {
            return false
        }
        return (try? await !isSignedIn(baseURL: baseURL)) ?? false
    }

    private func fetchKidsTimerEnabled(baseURL: URL, token: String) async throws -> Bool? {
        guard var components = URLComponents(url: baseURL.appendingPathComponent("cgi/cgi_kids_timer_basic.js"), resolvingAgainstBaseURL: false) else {
            throw RouterError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "_tn", value: token),
            URLQueryItem(name: "_t", value: Self.timestampMillis()),
            URLQueryItem(name: "_", value: Self.timestampMillis()),
        ]
        guard let url = components.url else {
            throw RouterError.invalidURL
        }
        let text = try await getASCII(url: url, referer: baseURL.appendingPathComponent("/"))
        guard let match = text.firstMatch(of: /kids_timer_enable\s*=\s*"?([01])"?/) else {
            return nil
        }
        return match.1 == "1"
    }

    private func getASCII(url: URL, referer: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        try validate(response)
        // Router pages are EUC-JP; ISO-Latin-1 preserves every byte losslessly for ASCII parsing.
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<400).contains(http.statusCode) else {
            throw RouterError.httpStatus(http.statusCode)
        }
    }

    private static func timestampMillis() -> String {
        String(Int64(Date().timeIntervalSince1970 * 1000))
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - Protocol helpers (matches router global.js)

    /// Extracts the base64-encoded httoken appended after the 1x1 spacer GIF.
    static func extractToken(from html: String) -> String? {
        guard let range = html.range(of: spacerGIFPrefix) else { return nil }
        let tail = html[range.upperBound...]
        let encoded = tail.prefix { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "+" || ch == "/" || ch == "=")
        }
        guard !encoded.isEmpty, let data = Data(base64Encoded: String(encoded)) else { return nil }
        return String(data: data, encoding: .ascii)
    }

    /// Lowercase MD5 hex digest matching calcMD5 in global.js.
    static func md5Hex(_ string: String) -> String {
        Insecure.MD5.hash(data: Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Replicates ArcAES (AES-256-CBC, zero key/plaintext padding, zero IV) + byteArrayToHTML + JS escape().
    static func arcAESEncrypt(_ plaintext: String, token: String) -> String? {
        let plainBytes = Array(plaintext.utf8)
        guard !plainBytes.isEmpty else { return plaintext }

        let paddedLength = ((plainBytes.count + kCCBlockSizeAES128 - 1) / kCCBlockSizeAES128) * kCCBlockSizeAES128
        var input = plainBytes
        input.append(contentsOf: repeatElement(0, count: paddedLength - plainBytes.count))

        var key = [UInt8](repeating: 0, count: kCCKeySizeAES256)
        for (index, byte) in token.utf8.prefix(kCCKeySizeAES256).enumerated() {
            key[index] = byte
        }
        let iv = [UInt8](repeating: 0, count: kCCBlockSizeAES128)

        var output = [UInt8](repeating: 0, count: paddedLength)
        var outLength = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(0),
            key,
            key.count,
            iv,
            input,
            input.count,
            &output,
            output.count,
            &outLength
        )
        guard status == kCCSuccess else { return nil }
        // byteArrayToHTML emits "%xx", then JS escape() turns "%" into "%25".
        return output.prefix(outLength).map { String(format: "%%25%02x", $0) }.joined()
    }

    /// Replicates encode_data() in global.js.
    static func encodeForm(_ pairs: [(String, String)], token: String) -> String? {
        var encoded: [String] = []
        encoded.reserveCapacity(pairs.count)
        for (key, value) in pairs {
            if key == "httoken" {
                encoded.append("httoken=\(value)")
            } else {
                guard let cipher = arcAESEncrypt("\(key)=\(value)", token: token) else { return nil }
                encoded.append("DCBADCBA=\(cipher)")
            }
        }
        return encoded.joined(separator: "&")
    }
}
