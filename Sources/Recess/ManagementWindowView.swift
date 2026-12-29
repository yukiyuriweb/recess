import SwiftUI

enum ManagementSection: String, CaseIterable, Identifiable {
    case overview
    case devices
    case kidsTimer
    case dhcp
    case sshHosts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .devices: String(localized: "Devices")
        case .kidsTimer: String(localized: "Kids Timer")
        case .dhcp: String(localized: "DHCP Leases")
        case .sshHosts: String(localized: "SSH Hosts")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "wifi.router"
        case .devices: "desktopcomputer.and.iphone"
        case .kidsTimer: "timer"
        case .dhcp: "list.bullet.rectangle"
        case .sshHosts: "internaldrive"
        }
    }
}

enum DeviceFilter: String, CaseIterable, Identifiable {
    case all
    case online
    case kidsTimer
    case wireless
    case ssh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .online: String(localized: "Online")
        case .kidsTimer: String(localized: "Kids Timer")
        case .wireless: String(localized: "Wi-Fi")
        case .ssh: String(localized: "SSH")
        }
    }
}

struct ManagementWindowView: View {
    @ObservedObject var model: RecessModel
    @State private var selectedSection: ManagementSection = .devices
    @State private var selectedDeviceID: RouterDevice.ID?
    @State private var searchText = ""
    @State private var deviceFilter: DeviceFilter = .online

    var body: some View {
        NavigationSplitView {
            List(ManagementSection.allCases, selection: $selectedSection) { section in
                Label {
                    HStack {
                        Text(section.title)
                        Spacer()
                        if let badge = badgeCount(for: section) {
                            Text("\(badge)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                } icon: {
                    Image(systemName: section.systemImage)
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 230)
        } detail: {
            Group {
                switch selectedSection {
                case .overview:
                    overviewView
                case .devices:
                    devicesView
                case .kidsTimer:
                    kidsTimerView
                case .dhcp:
                    dhcpView
                case .sshHosts:
                    sshHostsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let snapshot = model.snapshot {
                    Text(snapshot.fetchedAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button {
                    model.refreshDetails()
                } label: {
                    if model.isLoadingDetails {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label(String(localized: "Refresh"), systemImage: "arrow.clockwise")
                    }
                }
                .disabled(model.isLoadingDetails || model.isBusy)
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .onAppear {
            if model.snapshot == nil {
                model.refreshDetails()
            }
        }
    }

    private func badgeCount(for section: ManagementSection) -> Int? {
        switch section {
        case .overview: return nil
        case .devices: return model.snapshot?.onlineCount
        case .kidsTimer: return model.snapshot?.kidsTimerDevices.count
        case .dhcp: return model.snapshot?.dhcpLeases.count
        case .sshHosts: return model.sshHosts.isEmpty ? nil : model.sshHosts.count
        }
    }

    // MARK: - Overview

    private var overviewView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                errorBanner
                if let snapshot = model.snapshot {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                        statCard(
                            title: String(localized: "Online Devices"),
                            value: "\(snapshot.onlineCount) / \(snapshot.devices.count)",
                            symbol: "desktopcomputer.and.iphone",
                            tint: .blue
                        )
                        statCard(
                            title: String(localized: "Kids Timer"),
                            value: snapshot.kidsTimerEnabled == true ? String(localized: "Timer On") : String(localized: "Timer Off"),
                            symbol: "timer",
                            tint: snapshot.kidsTimerEnabled == true ? .green : .secondary
                        )
                        statCard(
                            title: String(localized: "Managed Devices"),
                            value: "\(snapshot.kidsTimerDevices.count)",
                            symbol: "person.2",
                            tint: .orange
                        )
                        statCard(
                            title: String(localized: "DHCP Leases"),
                            value: "\(snapshot.dhcpLeases.count)",
                            symbol: "list.bullet.rectangle",
                            tint: .purple
                        )
                    }

                    GroupBox(String(localized: "Router Info")) {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            infoRow(String(localized: "Firmware"), snapshot.info.firmwareVersion)
                            infoRow(String(localized: "Router Name"), snapshot.info.deviceName)
                            infoRow(String(localized: "Router Time"), snapshot.systemTime)
                            infoRow(String(localized: "WAN Status"), snapshot.info.detectProto)
                            infoRow(String(localized: "DS-Lite Mode"), snapshot.info.dsliteMode)
                            infoRow(String(localized: "Switch Mode"), snapshot.info.switchMode)
                            infoRow(String(localized: "LAN MAC"), snapshot.info.lanMAC)
                            infoRow(String(localized: "EasyMesh"), snapshot.info.easyMeshEnabled.map { $0 ? String(localized: "Enabled") : String(localized: "Disabled") })
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !snapshot.meshNodes.isEmpty {
                        GroupBox(String(localized: "EasyMesh Radios")) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(snapshot.meshNodes) { node in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Node \(node.alMAC.uppercased())")
                                            .font(.headline)
                                            .textSelection(.enabled)
                                        ForEach(node.radios) { radio in
                                            let staCount = radio.bssList.reduce(0) { $0 + $1.connectedSTAs.count }
                                            HStack {
                                                Text("CH \(radio.channel)")
                                                    .fontWeight(.medium)
                                                Text("Streams \(radio.txStreams)×\(radio.rxStreams)")
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Text("\(staCount) STA")
                                                    .monospacedDigit()
                                                    .foregroundStyle(.secondary)
                                            }
                                            .font(.callout)
                                        }
                                    }
                                }
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    GroupBox(String(localized: "Pause Kids Timer")) {
                        HStack(spacing: 8) {
                            ForEach(RecessModel.pauseOptions, id: \.self) { hours in
                                Button(pauseLabel(for: hours)) {
                                    model.pause(hours: hours)
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.isBusy)
                            }
                            Button(String(localized: "Resume Now")) {
                                model.resume()
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.isBusy)
                            Spacer()
                            if let until = model.activePausedUntil {
                                Text(until, style: .time)
                                    .font(.callout)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(6)
                    }
                } else {
                    loadingOrEmpty
                }
            }
            .padding(20)
        }
        .navigationTitle(String(localized: "Overview"))
    }

    // MARK: - Devices

    private var filteredDevices: [RouterDevice] {
        guard let devices = model.snapshot?.devices else { return [] }
        return devices.filter { device in
            switch deviceFilter {
            case .all: break
            case .online: if !device.isOnline { return false }
            case .kidsTimer: if !device.kidsTimerPreset.isManaged { return false }
            case .wireless: if device.meshBand == nil && !device.isWireless { return false }
            case .ssh: if model.sshHost(for: device) == nil { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return device.displayName.lowercased().contains(q)
                || device.ip.lowercased().contains(q)
                || device.mac.lowercased().contains(q)
                || device.iconType.lowercased().contains(q)
        }
    }

    private var devicesView: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    TextField(String(localized: "Search name, IP, or MAC"), text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Picker("", selection: $deviceFilter) {
                        ForEach(DeviceFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(10)

                Divider()

                if model.detailsError != nil {
                    errorBanner
                        .padding(10)
                    Divider()
                }

                if model.snapshot == nil {
                    loadingOrEmpty
                } else {
                    List(filteredDevices, selection: $selectedDeviceID) { device in
                        deviceRow(device)
                            .tag(device.id)
                    }
                }
            }
            .frame(minWidth: 320, idealWidth: 380)

            Group {
                if let id = selectedDeviceID,
                   let device = model.snapshot?.devices.first(where: { $0.id == id }) {
                    DeviceDetailView(
                        device: device,
                        schedule: scheduleFor(device),
                        sshHost: model.sshHost(for: device)
                    )
                } else {
                    ContentUnavailableView(
                        String(localized: "Select a Device"),
                        systemImage: "desktopcomputer.and.iphone",
                        description: Text(String(localized: "Choose a device to inspect its network, Wi-Fi, Kids Timer, and SSH host details."))
                    )
                }
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(String(localized: "Devices"))
    }

    private func deviceRow(_ device: RouterDevice) -> some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: device.categorySymbol)
                    .font(.title3)
                    .frame(width: 28)
                    .foregroundStyle(device.isOnline ? .primary : .secondary)
                Circle()
                    .fill(device.isOnline ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.displayName)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if model.sshHost(for: device) != nil {
                        Text("SSH")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.blue.opacity(0.15), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                    if device.kidsTimerPreset.isManaged {
                        Image(systemName: "timer")
                            .font(.caption2)
                            .foregroundStyle(device.kidsTimerAllow == .deny ? .red : .orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(device.ip.isEmpty ? "—" : device.ip)
                        .monospacedDigit()
                    if let band = device.meshBand, !band.isEmpty {
                        Text(band)
                    }
                    if let rssi = device.meshRSSI {
                        Text("\(rssi) dBm")
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    // MARK: - Kids Timer

    private var kidsTimerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                errorBanner
                if let snapshot = model.snapshot {
                    GroupBox(String(localized: "Global Status")) {
                        HStack {
                            Label(
                                snapshot.kidsTimerEnabled == true ? String(localized: "Timer On") : String(localized: "Timer Off"),
                                systemImage: snapshot.kidsTimerEnabled == true ? "checkmark.circle.fill" : "pause.circle"
                            )
                            .foregroundStyle(snapshot.kidsTimerEnabled == true ? .green : .secondary)
                            Spacer()
                            ForEach(RecessModel.pauseOptions, id: \.self) { hours in
                                Button(pauseLabel(for: hours)) {
                                    model.pause(hours: hours)
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.isBusy)
                            }
                            Button(String(localized: "Resume Now")) {
                                model.resume()
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.isBusy)
                        }
                        .padding(6)
                    }

                    let managed = snapshot.kidsTimerDevices
                    if managed.isEmpty {
                        ContentUnavailableView(
                            String(localized: "No Managed Devices"),
                            systemImage: "timer",
                            description: Text(String(localized: "No devices currently have a Kids Timer rule assigned on the router."))
                        )
                    } else {
                        ForEach(managed) { device in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Image(systemName: device.categorySymbol)
                                        Text(device.displayName)
                                            .font(.headline)
                                        Spacer()
                                        Text(device.kidsTimerPreset.localizedLabel)
                                            .font(.caption)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(.secondary.opacity(0.15), in: Capsule())
                                        Text(device.kidsTimerAllow.localizedLabel)
                                            .font(.caption)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(
                                                (device.kidsTimerAllow == .deny ? Color.red : Color.green).opacity(0.15),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(device.kidsTimerAllow == .deny ? .red : .green)
                                    }
                                    HStack(spacing: 16) {
                                        Text("IP: \(device.ip)")
                                        Text("MAC: \(device.normalizedMAC)")
                                        if let rem = device.kidsTimerRemainingMinutes {
                                            Text(String.localizedStringWithFormat(String(localized: "Remaining: %d min"), rem))
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)

                                    if let schedule = scheduleFor(device) {
                                        ScheduleGridView(schedule: schedule)
                                    }
                                }
                                .padding(6)
                            }
                        }
                    }

                    if !snapshot.schedules.isEmpty {
                        GroupBox(String(localized: "Saved Schedules")) {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(snapshot.schedules.keys.sorted(), id: \.self) { key in
                                    if let schedule = snapshot.schedules[key] {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(String.localizedStringWithFormat(String(localized: "Schedule #%d (%d h/week allowed)"), schedule.id, schedule.allowedHourCount))
                                                .font(.subheadline)
                                                .fontWeight(.medium)
                                            ScheduleGridView(schedule: schedule)
                                        }
                                    }
                                }
                            }
                            .padding(6)
                        }
                    }
                } else {
                    loadingOrEmpty
                }
            }
            .padding(20)
        }
        .navigationTitle(String(localized: "Kids Timer"))
    }

    // MARK: - DHCP

    private var dhcpView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                errorBanner
                if let snapshot = model.snapshot {
                    if !snapshot.staticLeases.isEmpty {
                        GroupBox(String(localized: "Static Leases")) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(snapshot.staticLeases) { lease in
                                    HStack {
                                        Text(lease.ip)
                                            .monospacedDigit()
                                            .frame(width: 130, alignment: .leading)
                                        Text(lease.mac)
                                            .font(.caption)
                                            .monospaced()
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if let dev = snapshot.devices.first(where: { $0.normalizedMAC == lease.mac.uppercased() }) {
                                            Text(dev.displayName)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .textSelection(.enabled)
                                }
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    GroupBox(String(localized: "Active DHCP Leases")) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(snapshot.dhcpLeases) { lease in
                                HStack {
                                    Text(lease.ip)
                                        .monospacedDigit()
                                        .frame(width: 130, alignment: .leading)
                                    Text(lease.mac)
                                        .font(.caption)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 150, alignment: .leading)
                                    Text(lease.remaining)
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 90, alignment: .leading)
                                    Spacer()
                                    if let dev = snapshot.devices.first(where: { $0.normalizedMAC == lease.mac.uppercased() }) {
                                        Text(dev.displayName)
                                            .lineLimit(1)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .textSelection(.enabled)
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    loadingOrEmpty
                }
            }
            .padding(20)
        }
        .navigationTitle(String(localized: "DHCP Leases"))
    }

    // MARK: - SSH Hosts

    private var sshHostsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.sshHosts.isEmpty {
                    loadingOrEmpty
                } else {
                    ForEach(model.sshHosts) { host in
                        SSHHostCard(host: host)
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle(String(localized: "SSH Hosts"))
    }

    // MARK: - Shared Helpers

    private func scheduleFor(_ device: RouterDevice) -> KidsTimerSchedule? {
        guard case .custom(let id) = device.kidsTimerPreset else { return nil }
        return model.snapshot?.schedules[id]
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let error = model.detailsError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
        }
    }

    private var loadingOrEmpty: some View {
        VStack(spacing: 10) {
            if model.isLoadingDetails {
                ProgressView()
                Text(String(localized: "Loading router and SSH details…"))
                    .foregroundStyle(.secondary)
            } else {
                Button(String(localized: "Refresh")) {
                    model.refreshDetails()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func statCard(title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(tint)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                Text(value)
                    .textSelection(.enabled)
            }
            .font(.callout)
        }
    }

    private func pauseLabel(for hours: Int) -> String {
        switch hours {
        case 1: String(localized: "1h")
        case 2: String(localized: "2h")
        case 6: String(localized: "6h")
        default: "\(hours)h"
        }
    }
}

private struct DeviceDetailView: View {
    let device: RouterDevice
    let schedule: KidsTimerSchedule?
    let sshHost: SSHHostInfo?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: device.categorySymbol)
                        .font(.largeTitle)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.displayName)
                            .font(.title2)
                            .fontWeight(.semibold)
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Circle()
                                .fill(device.isOnline ? Color.green : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(device.connectionLabel)
                                .foregroundStyle(.secondary)
                            if device.isStaticLease {
                                Text(String(localized: "Static IP"))
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(.purple.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                        }
                        .font(.callout)
                    }
                    Spacer()
                }

                GroupBox(String(localized: "Network")) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        row("IP", device.ip)
                        row("MAC", device.normalizedMAC)
                        row(String(localized: "Category"), device.iconType)
                        row(String(localized: "Upload / Download"), "\(device.upRate) / \(device.downRate)")
                        row(String(localized: "DHCP Lease"), device.dhcpRemainingLease)
                        row(String(localized: "Disconnect Flag"), device.isDisconnected ? String(localized: "Yes") : String(localized: "No"))
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if device.meshBand != nil || device.meshRSSI != nil {
                    GroupBox("Wi-Fi / EasyMesh") {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            row(String(localized: "Band"), device.meshBand)
                            row(String(localized: "RSSI"), device.meshRSSI.map { "\($0) dBm" })
                            row(String(localized: "Channel"), device.meshChannel)
                            row("BSSID", device.meshBSSID?.uppercased())
                            row("Node AL MAC", device.meshNodeMAC?.uppercased())
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                GroupBox(String(localized: "Kids Timer")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            row(String(localized: "Rule"), device.kidsTimerPreset.localizedLabel)
                            row(String(localized: "Current State"), device.kidsTimerAllow.localizedLabel)
                            row(
                                String(localized: "Remaining"),
                                device.kidsTimerRemainingMinutes.map { "\($0) min" }
                            )
                        }
                        if let schedule {
                            ScheduleGridView(schedule: schedule)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let sshHost {
                    SSHHostCard(host: sshHost)
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                Text(value)
                    .textSelection(.enabled)
            }
            .font(.callout)
        }
    }
}

private struct SSHHostCard: View {
    let host: SSHHostInfo

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(host.displayName, systemImage: "internaldrive")
                        .font(.headline)
                    Text("ssh \(host.alias)")
                        .font(.caption)
                        .monospaced()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.15), in: Capsule())
                    Spacer()
                    Circle()
                        .fill(host.reachable ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                }

                if !host.reachable {
                    Text(host.errorMessage ?? String(localized: "Unreachable"))
                        .font(.callout)
                        .foregroundStyle(.red)
                } else {
                    if let fraction = host.apfsUsageFraction {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: fraction)
                            HStack {
                                Text("APFS")
                                    .fontWeight(.medium)
                                Spacer()
                                if let used = host.apfsUsedBytes, let total = host.apfsTotalBytes {
                                    Text("\(formatBytes(used)) / \(formatBytes(total)) (\(Int(fraction * 100))%)")
                                        .monospacedDigit()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        row("LocalHostName", host.localHostName)
                        row("SMART Status", host.smartStatus)
                        row("Protocol", host.diskProtocol)
                        row("Disk Size", host.diskSizeText)
                        row("Free Space", host.freeSpaceText)
                        row("Load Avg", host.loadAverage)
                        row("Battery / Power", host.batterySummary)
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label)
                    .foregroundStyle(.secondary)
                Text(value)
                    .textSelection(.enabled)
            }
            .font(.callout)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct ScheduleGridView: View {
    let schedule: KidsTimerSchedule
    private static let dayLabels: [String] = {
        let formatter = DateFormatter()
        formatter.locale = .current
        let symbols = formatter.shortWeekdaySymbols ?? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return symbols.count == 7 ? symbols : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text("")
                    .frame(width: 30)
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? "\(hour)" : "")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<7, id: \.self) { day in
                HStack(spacing: 2) {
                    Text(Self.dayLabels[day])
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        let allowed = schedule.grid[day][hour]
                        RoundedRectangle(cornerRadius: 2)
                            .fill(allowed ? Color.green.opacity(0.75) : Color.red.opacity(0.35))
                            .frame(height: 10)
                            .help("\(Self.dayLabels[day]) \(hour):00 - \(allowed ? String(localized: "Allowed") : String(localized: "Blocked"))")
                    }
                }
            }
        }
    }
}
