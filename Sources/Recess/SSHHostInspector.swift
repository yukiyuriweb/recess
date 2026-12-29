import Foundation

/// Read-only SSH inspector for local Mac hosts configured in ~/.ssh/config.
struct SSHHostInspector: Sendable {
    static let defaultAliases = ["y", "office-mbp"]

    private static let remoteScript = #"""
    echo "LOCAL_HOST=$(scutil --get LocalHostName 2>/dev/null)"
    echo "COMPUTER_NAME=$(scutil --get ComputerName 2>/dev/null)"
    echo "HOSTNAME=$(hostname 2>/dev/null)"
    echo "UPTIME=$(uptime 2>/dev/null)"
    echo "===DISKINFO==="
    diskutil info / 2>/dev/null | grep -E "File System Personality:|Protocol:|SMART Status:|Disk Size:|Container Free Space:|Solid State:"
    echo "===APFS==="
    APFS_CONTAINER=$(diskutil info / 2>/dev/null | awk -F': *' '/APFS Container:/{print $2; exit}')
    if [ -n "$APFS_CONTAINER" ]; then
        diskutil apfs list "$APFS_CONTAINER" 2>/dev/null | grep -E "Size \(Capacity Ceiling\):|Capacity In Use By Volumes:|Capacity Not Allocated:" | head -n 3
    else
        diskutil apfs list 2>/dev/null | grep -E "Size \(Capacity Ceiling\):|Capacity In Use By Volumes:|Capacity Not Allocated:" | head -n 3
    fi
    echo "===BATT==="
    pmset -g batt 2>/dev/null | tr '\n' ' '
    echo ""
    echo "===SMARTCTL==="
    command -v smartctl 2>/dev/null || true
    """#

    func inspectAll(aliases: [String] = defaultAliases) async -> [SSHHostInfo] {
        await withTaskGroup(of: SSHHostInfo.self) { group in
            for alias in aliases {
                group.addTask {
                    await inspect(alias: alias)
                }
            }
            var results: [SSHHostInfo] = []
            for await info in group {
                results.append(info)
            }
            return results.sorted { $0.alias < $1.alias }
        }
    }

    func inspect(alias: String) async -> SSHHostInfo {
        await Task.detached(priority: .utility) {
            Self.runSSH(alias: alias)
        }.value
    }

    private static func runSSH(alias: String) -> SSHHostInfo {
        let now = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=4",
            "-o", "StrictHostKeyChecking=accept-new",
            alias,
            remoteScript,
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Register termination handler before run() to avoid missing an immediate exit.
        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return SSHHostInfo(
                alias: alias,
                fetchedAt: now,
                reachable: false,
                errorMessage: error.localizedDescription
            )
        }

        // Drain stdout and stderr concurrently to avoid deadlocking if output exceeds pipe buffer size.
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()
        let ioGroup = DispatchGroup()
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            ioGroup.leave()
        }
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            ioGroup.leave()
        }

        // Guard against hung SSH sessions.
        if semaphore.wait(timeout: .now() + 8) == .timedOut {
            process.terminate()
            _ = ioGroup.wait(timeout: .now() + 2)
            return SSHHostInfo(
                alias: alias,
                fetchedAt: now,
                reachable: false,
                errorMessage: String(localized: "SSH connection timed out.")
            )
        }

        _ = ioGroup.wait(timeout: .now() + 2)
        let output = String(data: outData, encoding: .utf8) ?? ""
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard process.terminationStatus == 0 else {
            return SSHHostInfo(
                alias: alias,
                fetchedAt: now,
                reachable: false,
                errorMessage: errText.isEmpty ? "ssh exited with code \(process.terminationStatus)" : errText
            )
        }

        return parse(alias: alias, output: output, fetchedAt: now)
    }

    static func parse(alias: String, output: String, fetchedAt: Date) -> SSHHostInfo {
        var info = SSHHostInfo(alias: alias, fetchedAt: fetchedAt, reachable: true)
        var section = "META"

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line == "===DISKINFO===" { section = "DISK"; continue }
            if line == "===APFS===" { section = "APFS"; continue }
            if line == "===BATT===" { section = "BATT"; continue }
            if line == "===SMARTCTL===" { section = "SMARTCTL"; continue }

            switch section {
            case "META":
                if line.hasPrefix("LOCAL_HOST=") {
                    info.localHostName = String(line.dropFirst("LOCAL_HOST=".count)).nilIfEmpty
                } else if line.hasPrefix("COMPUTER_NAME=") {
                    info.computerName = String(line.dropFirst("COMPUTER_NAME=".count)).nilIfEmpty
                } else if line.hasPrefix("HOSTNAME=") {
                    info.hostName = String(line.dropFirst("HOSTNAME=".count)).nilIfEmpty
                } else if line.hasPrefix("UPTIME=") {
                    let up = String(line.dropFirst("UPTIME=".count))
                    info.uptime = up.nilIfEmpty
                    if let m = up.firstMatch(of: /load averages?:\s*(.+)$/) {
                        info.loadAverage = String(m.1).trimmingCharacters(in: .whitespaces)
                    }
                }
            case "DISK":
                if let val = value(after: "File System Personality:", in: line) {
                    info.fileSystem = val
                } else if let val = value(after: "Protocol:", in: line) {
                    info.diskProtocol = val
                } else if let val = value(after: "SMART Status:", in: line) {
                    info.smartStatus = val
                } else if let val = value(after: "Disk Size:", in: line) {
                    info.diskSizeText = val.components(separatedBy: " (").first
                } else if let val = value(after: "Container Free Space:", in: line) {
                    info.freeSpaceText = val.components(separatedBy: " (").first
                } else if let val = value(after: "Solid State:", in: line) {
                    info.isSolidState = val.lowercased() == "yes"
                }
            case "APFS":
                if line.contains("Size (Capacity Ceiling):") {
                    info.apfsTotalBytes = extractByteCount(from: line)
                } else if line.contains("Capacity In Use By Volumes:") {
                    info.apfsUsedBytes = extractByteCount(from: line)
                } else if line.contains("Capacity Not Allocated:") {
                    info.apfsFreeBytes = extractByteCount(from: line)
                }
            case "BATT":
                if line.contains("InternalBattery") || line.contains("AC Power") || line.contains("Battery Power") {
                    info.batterySummary = line
                }
            case "SMARTCTL":
                if line.contains("smartctl") {
                    info.smartctlVersion = line
                }
            default:
                break
            }
        }
        return info
    }

    private static func value(after prefix: String, in line: String) -> String? {
        guard let range = line.range(of: prefix) else { return nil }
        return line[range.upperBound...].trimmingCharacters(in: .whitespaces).nilIfEmpty
    }

    private static func extractByteCount(from line: String) -> Int64? {
        guard let m = line.firstMatch(of: /:\s*([0-9]+)\s*B\b/) else { return nil }
        return Int64(m.1)
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
