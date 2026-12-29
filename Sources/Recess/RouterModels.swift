import Foundation

struct RouterSnapshot: Sendable, Equatable {
    let fetchedAt: Date
    let info: RouterInfo
    let systemTime: String?
    let kidsTimerEnabled: Bool?
    let wtbEnabled: Bool?
    let devices: [RouterDevice]
    let schedules: [Int: KidsTimerSchedule]
    let dhcpLeases: [DHCPLease]
    let staticLeases: [StaticDHCPLease]
    let meshNodes: [EasyMeshNode]
    let packetCounters: [[Int64]]

    var onlineCount: Int {
        devices.filter(\.isOnline).count
    }

    var kidsTimerDevices: [RouterDevice] {
        devices.filter { $0.kidsTimerPreset.isManaged }
    }
}

struct RouterInfo: Sendable, Equatable {
    var firmwareVersion: String?
    var deviceName: String?
    var wanStatus: Int?
    var wanWiredLink: Bool?
    var wanWiredSpeed: Int?
    var detectProto: String?
    var dsliteMode: String?
    var switchMode: String?
    var easyMeshEnabled: Bool?
    var lanMAC: String?
    var wanIP: String?
    var ipv6Status: String?
}

struct RouterDevice: Sendable, Equatable, Identifiable {
    let id: String
    let index: Int
    let name: String
    let ip: String
    let mac: String
    let upRate: String
    let downRate: String
    let iconType: String
    let isConfigured: Bool
    let isWireless: Bool
    let isDisconnected: Bool
    let hasParental: Bool
    let hasWWW: Bool
    let isOnline: Bool
    let kidsTimerPreset: KidsTimerPreset
    let kidsTimerAllow: KidsTimerAllowState
    let kidsTimerRemainingMinutes: Int?
    let isFake: Bool
    let uiSetFlag: Int?

    // Enriched from EasyMesh topology
    var meshBand: String?
    var meshRSSI: Int?
    var meshBSSID: String?
    var meshChannel: String?
    var meshNodeMAC: String?
    var meshLastAssocSeconds: Int?
    var isBackhaulSTA: Bool = false

    // Enriched from DHCP lease table
    var dhcpRemainingLease: String?
    var isStaticLease: Bool = false
    var staticLeaseIP: String?

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.lowercased() != "unknown" {
            return trimmed
        }
        if !ip.isEmpty { return ip }
        if !mac.isEmpty { return mac }
        return "Device #\(index)"
    }

    var normalizedMAC: String {
        mac.uppercased()
    }

    var isMeaningful: Bool {
        !mac.isEmpty || !ip.isEmpty || (name.lowercased() != "unknown" && !name.isEmpty)
    }

    var connectionLabel: String {
        if !isOnline { return String(localized: "Offline") }
        if let band = meshBand, !band.isEmpty {
            if band == "5G" { return "Wi-Fi 5 GHz" }
            if band == "2.4G" || band == "2G" { return "Wi-Fi 2.4 GHz" }
            return "Wi-Fi \(band)"
        }
        if isWireless { return "Wi-Fi" }
        return String(localized: "Wired")
    }

    var categorySymbol: String {
        switch iconType.lowercased() {
        case "pc": "desktopcomputer"
        case "note", "laptop": "laptopcomputer"
        case "mobile", "smartphone", "phone": "iphone"
        case "tablet", "ipad": "ipad"
        case "game": "gamecontroller"
        case "tv": "tv"
        case "kaden": "air.purifier"
        case "extender", "ap": "wifi.router"
        case "nas": "externaldrive.connected.to.line.below"
        case "printer": "printer"
        case "camera": "camera"
        default: "network"
        }
    }
}

enum KidsTimerPreset: Sendable, Equatable, Hashable {
    case unset          // -2
    case notApplicable  // -1
    case newDeviceAP    // -3
    case allow          // 0
    case deny           // 1
    case predefined     // 2
    case custom(Int)    // 3+

    init(rawValue: Int) {
        switch rawValue {
        case -2: self = .unset
        case -1: self = .notApplicable
        case -3: self = .newDeviceAP
        case 0: self = .allow
        case 1: self = .deny
        case 2: self = .predefined
        default: self = .custom(rawValue)
        }
    }

    var rawValue: Int {
        switch self {
        case .unset: -2
        case .notApplicable: -1
        case .newDeviceAP: -3
        case .allow: 0
        case .deny: 1
        case .predefined: 2
        case .custom(let n): n
        }
    }

    var isManaged: Bool {
        switch self {
        case .allow, .deny, .predefined, .custom: true
        case .unset, .notApplicable, .newDeviceAP: false
        }
    }

    var localizedLabel: String {
        switch self {
        case .unset: String(localized: "Unset")
        case .notApplicable: String(localized: "N/A")
        case .newDeviceAP: String(localized: "New (AP)")
        case .allow: String(localized: "Always Allow")
        case .deny: String(localized: "Always Deny")
        case .predefined: String(localized: "Preset Schedule")
        case .custom(let id):
            String.localizedStringWithFormat(String(localized: "Schedule #%d"), id)
        }
    }
}

enum KidsTimerAllowState: Int, Sendable, Equatable {
    case notApplicable = 0
    case deny = 1
    case allow = 2

    var localizedLabel: String {
        switch self {
        case .notApplicable: String(localized: "N/A")
        case .deny: String(localized: "Blocked")
        case .allow: String(localized: "Allowed")
        }
    }
}

struct KidsTimerSchedule: Sendable, Equatable, Identifiable {
    let id: Int
    let rawHex: String
    /// 7 days (0 = Sun ... 6 = Sat), each with 24 hours. true = allowed, false = blocked.
    let grid: [[Bool]]

    static func parse(id: Int, rawHex: String) -> KidsTimerSchedule? {
        let dayParts = rawHex
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard dayParts.count == 7 else { return nil }
        var grid: [[Bool]] = []
        grid.reserveCapacity(7)
        for part in dayParts {
            guard let mask = UInt32(part, radix: 16) else { return nil }
            var hours = [Bool](repeating: false, count: 24)
            for h in 0..<24 {
                hours[h] = ((mask >> h) & 1) == 1
            }
            grid.append(hours)
        }
        return KidsTimerSchedule(id: id, rawHex: rawHex, grid: grid)
    }

    var allowedHourCount: Int {
        grid.reduce(0) { $0 + $1.filter { $0 }.count }
    }
}

struct DHCPLease: Sendable, Equatable, Identifiable {
    var id: String { "\(mac.uppercased())-\(ip)" }
    let mac: String
    let ip: String
    let remaining: String
}

struct StaticDHCPLease: Sendable, Equatable, Identifiable {
    let id: Int
    let mac: String
    let ip: String
}

struct EasyMeshNode: Sendable, Equatable, Identifiable {
    var id: String { alMAC.uppercased() }
    let alMAC: String
    let role: String
    let distanceFromController: Int
    let radios: [EasyMeshRadio]
}

struct EasyMeshRadio: Sendable, Equatable, Identifiable {
    var id: String { "\(channel)-\(identifier)" }
    let channel: String
    let identifier: String
    let bandwidth: String
    let wirelessMode: String
    let txStreams: String
    let rxStreams: String
    let bssList: [EasyMeshBSS]
}

struct EasyMeshBSS: Sendable, Equatable, Identifiable {
    var id: String { bssid.uppercased() }
    let bssid: String
    let security: String
    let encryption: String
    let hidden: Bool
    let connectedSTAs: [EasyMeshSTA]
}

struct EasyMeshSTA: Sendable, Equatable, Identifiable {
    var id: String { mac.uppercased() }
    let mac: String
    let medium: String
    let uplinkRSSI: Int?
    let lastAssocSeconds: Int?
    let isBackhaulSTA: Bool
}

struct SSHHostInfo: Sendable, Equatable, Identifiable {
    var id: String { alias }
    let alias: String
    let fetchedAt: Date
    var reachable: Bool
    var errorMessage: String?

    var localHostName: String?
    var computerName: String?
    var hostName: String?
    var uptime: String?
    var loadAverage: String?

    var diskProtocol: String?
    var isSolidState: Bool?
    var smartStatus: String?
    var fileSystem: String?
    var diskSizeText: String?
    var freeSpaceText: String?
    var apfsUsedBytes: Int64?
    var apfsTotalBytes: Int64?
    var apfsFreeBytes: Int64?

    var batterySummary: String?
    var smartctlVersion: String?

    var displayName: String {
        if let computerName, !computerName.isEmpty { return computerName }
        if let localHostName, !localHostName.isEmpty { return localHostName }
        return alias
    }

    var apfsUsageFraction: Double? {
        guard let used = apfsUsedBytes, let total = apfsTotalBytes, total > 0 else { return nil }
        return Double(used) / Double(total)
    }

    func matches(device: RouterDevice) -> Bool {
        let devName = device.name.lowercased().replacingOccurrences(of: ".local", with: "")
        guard !devName.isEmpty && devName != "unknown" else { return false }

        let hostCandidates = [localHostName, hostName]
            .compactMap { $0?.lowercased().replacingOccurrences(of: ".local", with: "") }
            .filter { !$0.isEmpty }
        for c in hostCandidates {
            if devName == c || (devName.count >= 3 && c.count >= 3 && (devName.contains(c) || c.contains(devName))) {
                return true
            }
        }
        return devName == alias.lowercased()
    }
}
