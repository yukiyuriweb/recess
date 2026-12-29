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
    /// Always signs out after succeeding so neither Recess nor a browser session leaves the router locked out.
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
        let signedOut = await signOutQuietly(baseURL: baseURL)
        return (enabled, signedOut)
    }

    /// Fetches a full read-only snapshot (devices, Kids Timer schedules, EasyMesh topology, DHCP leases, router info).
    /// Always signs out afterwards so browser sessions are not locked out.
    func fetchSnapshot(baseURL: URL, username: String, password: String?) async throws -> (snapshot: RouterSnapshot, signedOut: Bool) {
        var didSignIn = false
        let snapshot: RouterSnapshot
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

            let devctrlJS = try await getRouterCGI(path: "cgi/cgi_devctrl_basic.js", baseURL: baseURL, token: token)
            let easymeshJS = try? await getRouterCGI(path: "cgi/cgi_easymesh_show_device.js", baseURL: baseURL, token: token)
            let dhcpJS = try? await getRouterCGI(path: "cgi/cgi_dhcps_lease.js", baseURL: baseURL, token: token)
            let infoJS = try? await getRouterCGI(path: "cgi/cgi_info.js", baseURL: baseURL, token: token)
            let packetJS = try? await getRouterCGI(path: "cgi/cgi_packet.js", baseURL: baseURL, token: token)

            let parsedDevctrl = Self.parseDevctrlBasic(devctrlJS)
            let meshNodes = easymeshJS.map(Self.parseEasyMeshTopology) ?? []
            let (dhcpLeases, staticLeases) = dhcpJS.map(Self.parseDHCPLeases) ?? ([], [])
            let info = infoJS.map(Self.parseRouterInfo) ?? RouterInfo()
            let packets = packetJS.map(Self.parsePacketCounters) ?? []

            let enrichedDevices = Self.mergeDevices(
                devices: parsedDevctrl.devices,
                meshNodes: meshNodes,
                dhcpLeases: dhcpLeases,
                staticLeases: staticLeases
            )

            snapshot = RouterSnapshot(
                fetchedAt: Date(),
                info: info,
                systemTime: parsedDevctrl.systemTime,
                kidsTimerEnabled: parsedDevctrl.kidsTimerEnabled,
                wtbEnabled: parsedDevctrl.wtbEnabled,
                devices: enrichedDevices,
                schedules: parsedDevctrl.schedules,
                dhcpLeases: dhcpLeases,
                staticLeases: staticLeases,
                meshNodes: meshNodes,
                packetCounters: packets
            )
        } catch {
            if didSignIn { await signOutQuietly(baseURL: baseURL) }
            throw error
        }
        let signedOut = await signOutQuietly(baseURL: baseURL)
        return (snapshot, signedOut)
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

    private func getRouterCGI(path: String, baseURL: URL, token: String) async throws -> String {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw RouterError.invalidURL
        }
        let ts = Self.timestampMillis()
        components.queryItems = [
            URLQueryItem(name: "_tn", value: token),
            URLQueryItem(name: "_t", value: ts),
            URLQueryItem(name: "_", value: ts),
        ]
        guard let url = components.url else {
            throw RouterError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(baseURL.appendingPathComponent("/").absoluteString, forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        try validate(response)
        return Self.decodeRouterText(data)
    }

    static func decodeRouterText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let eucjp = String(data: data, encoding: .japaneseEUC) {
            return eucjp
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: - Parsers (tested against Buffalo WSR-3200AX4S v1.47)

    struct ParsedDevctrl {
        let systemTime: String?
        let kidsTimerEnabled: Bool?
        let wtbEnabled: Bool?
        let devices: [RouterDevice]
        let schedules: [Int: KidsTimerSchedule]
    }

    static func parseDevctrlBasic(_ text: String) -> ParsedDevctrl {
        let kidsEnabled = text.firstMatch(of: /kids_timer_enable\s*=\s*"?([01])"?/).map { $0.1 == "1" }
        let wtbEnabled = text.firstMatch(of: /wtb_enable\s*=\s*"?([01])"?/).map { $0.1 == "1" }
        let sysTime = text.firstMatch(of: /"TIME"\s*:\s*"([^"]+)"/).map { String($0.1) }

        var devices: [RouterDevice] = []
        if let rawArray = extractBracketBlock(after: "var getdevlist =", in: text, open: "[", close: "]"),
           let data = rawArray.data(using: .utf8),
           let rows = try? JSONSerialization.jsonObject(with: data) as? [[Any]] {
            devices.reserveCapacity(rows.count)
            for row in rows {
                guard row.count >= 17 else { continue }
                let idx = intVal(row[0]) ?? 0
                let name = strVal(row[1])
                let ip = strVal(row[2])
                let mac = strVal(row[3])
                let up = strVal(row[4])
                let down = strVal(row[5])
                let image = strVal(row[6])
                let isConfigured = boolVal(row[7])
                let isWireless = boolVal(row[8])
                let isDisconnected = boolVal(row[9])
                let hasParental = boolVal(row[10])
                let hasWWW = boolVal(row[11])
                let isOnline = boolVal(row[12])
                let presetRaw = intVal(row[13]) ?? -2
                let allowRaw = intVal(row[14]) ?? 0
                let remMinRaw = intVal(row[15])
                let isFake = boolVal(row[16])
                let uiSetFlag = row.count >= 18 ? intVal(row[17]) : nil

                let device = RouterDevice(
                    id: "\(idx)-\(mac.isEmpty ? ip : mac.uppercased())",
                    index: idx,
                    name: name,
                    ip: ip,
                    mac: mac,
                    upRate: up,
                    downRate: down,
                    iconType: image,
                    isConfigured: isConfigured,
                    isWireless: isWireless,
                    isDisconnected: isDisconnected,
                    hasParental: hasParental,
                    hasWWW: hasWWW,
                    isOnline: isOnline,
                    kidsTimerPreset: KidsTimerPreset(rawValue: presetRaw),
                    kidsTimerAllow: KidsTimerAllowState(rawValue: allowRaw) ?? .notApplicable,
                    kidsTimerRemainingMinutes: (remMinRaw ?? -1) >= 0 ? remMinRaw : nil,
                    isFake: isFake,
                    uiSetFlag: uiSetFlag
                )
                if device.isMeaningful {
                    devices.append(device)
                }
            }
        }

        var schedules: [Int: KidsTimerSchedule] = [:]
        if let presetBlock = extractBracketBlock(after: "\"PRESET\":", in: text, open: "{", close: "}") {
            for match in presetBlock.matches(of: /"(\d+)"\s*:\s*"([0-9a-fA-F,]+)"/) {
                if let id = Int(match.1),
                   let schedule = KidsTimerSchedule.parse(id: id, rawHex: String(match.2)) {
                    schedules[id] = schedule
                }
            }
        }

        return ParsedDevctrl(
            systemTime: sysTime,
            kidsTimerEnabled: kidsEnabled,
            wtbEnabled: wtbEnabled,
            devices: devices,
            schedules: schedules
        )
    }

    static func parseEasyMeshTopology(_ text: String) -> [EasyMeshNode] {
        guard let rawJSON = extractBracketBlock(after: "var dump_topology =", in: text, open: "{", close: "}"),
              let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let topoArray = root["topology information"] as? [[String: Any]] else {
            return []
        }
        return topoArray.compactMap { nodeDict in
            let alMAC = nodeDict["AL MAC"] as? String ?? ""
            guard !alMAC.isEmpty else { return nil }
            let role = nodeDict["Device role"] as? String ?? ""
            let distance = Int(nodeDict["Distance from controller"] as? String ?? "0") ?? 0
            let radioArr = nodeDict["Radio Info"] as? [[String: Any]] ?? []
            let radios: [EasyMeshRadio] = radioArr.map { rDict in
                let bssArr = rDict["BSSINFO"] as? [[String: Any]] ?? []
                let bssList: [EasyMeshBSS] = bssArr.map { bDict in
                    let staArr = bDict["connected sta info"] as? [[String: Any]] ?? []
                    let stas: [EasyMeshSTA] = staArr.compactMap { sDict in
                        guard let mac = sDict["STA MAC address"] as? String, !mac.isEmpty else { return nil }
                        let rssiStr = sDict["uplink rssi"] as? String
                        let assocStr = sDict["last assoc time"] as? String
                        let bhStr = (sDict["BH STA"] as? String ?? "").lowercased()
                        return EasyMeshSTA(
                            mac: mac.uppercased(),
                            medium: sDict["Medium"] as? String ?? "",
                            uplinkRSSI: rssiStr.flatMap(Int.init),
                            lastAssocSeconds: assocStr.flatMap(Int.init),
                            isBackhaulSTA: bhStr == "yes"
                        )
                    }
                    return EasyMeshBSS(
                        bssid: bDict["BSSID"] as? String ?? "",
                        security: bDict["Security"] as? String ?? "",
                        encryption: bDict["Encryption"] as? String ?? "",
                        hidden: (bDict["Hidden"] as? String ?? "0") == "1",
                        connectedSTAs: stas
                    )
                }
                return EasyMeshRadio(
                    channel: rDict["channel"] as? String ?? "",
                    identifier: rDict["identifier"] as? String ?? "",
                    bandwidth: rDict["BW"] as? String ?? "",
                    wirelessMode: rDict["wireless mode"] as? String ?? "",
                    txStreams: rDict["Tx Spatial streams"] as? String ?? "",
                    rxStreams: rDict["Rx Spatial streams"] as? String ?? "",
                    bssList: bssList
                )
            }
            return EasyMeshNode(alMAC: alMAC, role: role, distanceFromController: distance, radios: radios)
        }
    }

    static func parseDHCPLeases(_ text: String) -> ([DHCPLease], [StaticDHCPLease]) {
        var leases: [DHCPLease] = []
        if let block = extractBracketBlock(after: "var dhcp_client =", in: text, open: "[", close: "]") {
            let tokens = block.matches(of: /'([^']*)'/).map { String($0.1) }
            var i = 0
            while i + 2 < tokens.count {
                let mac = tokens[i].trimmingCharacters(in: .whitespaces).uppercased()
                let ip = tokens[i + 1].trimmingCharacters(in: .whitespaces)
                let rem = tokens[i + 2]
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ", "))
                if !mac.isEmpty || !ip.isEmpty {
                    leases.append(DHCPLease(mac: mac, ip: ip, remaining: rem))
                }
                i += 3
            }
        }

        var staticIPs: [Int: String] = [:]
        var staticMACs: [Int: String] = [:]
        for m in text.matches(of: /addCfg\(\s*"dhcp_ip(\d+)"\s*,\s*"[^"]+"\s*,\s*"([^"]*)"\s*\)/) {
            if let idx = Int(m.1), !m.2.isEmpty {
                staticIPs[idx] = String(m.2)
            }
        }
        for m in text.matches(of: /addCfg\(\s*"dhcp_mac(\d+)"\s*,\s*"[^"]+"\s*,\s*"([^"]*)"\s*\)/) {
            if let idx = Int(m.1), !m.2.isEmpty {
                staticMACs[idx] = String(m.2).uppercased()
            }
        }
        let staticLeases = staticIPs.keys.sorted().compactMap { idx -> StaticDHCPLease? in
            guard let ip = staticIPs[idx], let mac = staticMACs[idx] else { return nil }
            return StaticDHCPLease(id: idx, mac: mac, ip: ip)
        }
        return (leases, staticLeases)
    }

    static func parseRouterInfo(_ text: String) -> RouterInfo {
        var info = RouterInfo()
        info.firmwareVersion = matchString(in: text, pattern: /var\s+FirmwareVersion\s*=\s*"([^"]*)"/)
        info.deviceName = matchString(in: text, pattern: /addCfg\(\s*"DeviceName"\s*,\s*"[^"]+"\s*,\s*"([^"]*)"\s*\)/)
            ?? matchString(in: text, pattern: /var\s+host_name\s*=\s*"([^"]*)"/)
        info.wanStatus = matchString(in: text, pattern: /var\s+wan_status\s*=\s*parseInt\("(\d+)"\)/).flatMap(Int.init)
        info.wanWiredLink = matchString(in: text, pattern: /var\s+wan_wired_link\s*=\s*parseInt\("([01])"\)/).map { $0 == "1" }
        info.wanWiredSpeed = matchString(in: text, pattern: /var\s+wan_wired_speed\s*=\s*parseInt\("(\d+)"\)/).flatMap(Int.init)
        info.detectProto = matchString(in: text, pattern: /var\s+auto_detect_status\s*=\s*"([^"]*)"/)
        info.dsliteMode = matchString(in: text, pattern: /var\s+dslite_mode\s*=\s*"([^"]*)"/)
        info.switchMode = matchString(in: text, pattern: /var\s+switchmode\s*=\s*"([^"]*)"/)
        info.easyMeshEnabled = matchString(in: text, pattern: /var\s+easymesh_enable\s*=\s*"([01])"/).map { $0 == "1" }
        info.lanMAC = matchString(in: text, pattern: /addCfg\(\s*"LANMACAddress"\s*,\s*"[^"]+"\s*,\s*"([^"]*)"\s*\)/)
        info.wanIP = matchString(in: text, pattern: /var\s+WanIP\s*=\s*"([^"]*)"/)
        info.ipv6Status = matchString(in: text, pattern: /var\s+ipv6_connection_status\s*=\s*"([^"]*)"/)
        return info
    }

    static func parsePacketCounters(_ text: String) -> [[Int64]] {
        guard let raw = extractBracketBlock(after: "var packet_info =", in: text, open: "[", close: "]"),
              let data = raw.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[NSNumber]] else {
            return []
        }
        return rows.map { $0.map(\.int64Value) }
    }

    static func mergeDevices(
        devices: [RouterDevice],
        meshNodes: [EasyMeshNode],
        dhcpLeases: [DHCPLease],
        staticLeases: [StaticDHCPLease]
    ) -> [RouterDevice] {
        var staByMAC: [String: (sta: EasyMeshSTA, channel: String, bssid: String, nodeMAC: String)] = [:]
        for node in meshNodes {
            for radio in node.radios {
                for bss in radio.bssList {
                    for sta in bss.connectedSTAs {
                        staByMAC[sta.mac.uppercased()] = (sta, radio.channel, bss.bssid, node.alMAC)
                    }
                }
            }
        }
        let leaseByMAC = Dictionary(dhcpLeases.map { ($0.mac.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let staticByMAC = Dictionary(staticLeases.map { ($0.mac.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })

        return devices.map { dev in
            var copy = dev
            let mac = dev.normalizedMAC
            if let hit = staByMAC[mac] {
                copy.meshBand = hit.sta.medium
                copy.meshRSSI = hit.sta.uplinkRSSI
                copy.meshBSSID = hit.bssid
                copy.meshChannel = hit.channel
                copy.meshNodeMAC = hit.nodeMAC
                copy.meshLastAssocSeconds = hit.sta.lastAssocSeconds
                copy.isBackhaulSTA = hit.sta.isBackhaulSTA
            }
            if let lease = leaseByMAC[mac] {
                copy.dhcpRemainingLease = lease.remaining
            }
            if let st = staticByMAC[mac] {
                copy.isStaticLease = true
                copy.staticLeaseIP = st.ip
            }
            return copy
        }.sorted { lhs, rhs in
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
            if lhs.kidsTimerPreset.isManaged != rhs.kidsTimerPreset.isManaged {
                return lhs.kidsTimerPreset.isManaged && !rhs.kidsTimerPreset.isManaged
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static func extractBracketBlock(after marker: String, in text: String, open: Character, close: Character) -> String? {
        guard let markerRange = text.range(of: marker) else { return nil }
        guard let startIdx = text[markerRange.upperBound...].firstIndex(of: open) else { return nil }
        var depth = 0
        var inString: Character?
        var escaped = false
        var idx = startIdx
        while idx < text.endIndex {
            let ch = text[idx]
            if let quote = inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == quote {
                    inString = nil
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inString = ch
                } else if ch == open {
                    depth += 1
                } else if ch == close {
                    depth -= 1
                    if depth == 0 {
                        return String(text[startIdx...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func matchString(in text: String, pattern: Regex<(Substring, Substring)>) -> String? {
        text.firstMatch(of: pattern).map { String($0.1) }
    }

    private static func strVal(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func intVal(_ value: Any) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func boolVal(_ value: Any) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue != 0 }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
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
