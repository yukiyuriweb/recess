import AppKit
import SwiftUI

@main
struct RecessApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @ObservedObject private var model = RecessModel.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel("Recess")
        }
        .menuBarExtraStyle(.window)

        Window("Recess", id: "management") {
            ManagementWindowView(model: model)
        }
        .defaultSize(width: 960, height: 640)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        RecessModel.shared.handleURL(url)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Recess is running in the menu bar")
        alert.informativeText = String(localized: "Click its icon in the menu bar to pause the Kids Timer. If you can't see it, the menu bar may have no room for it, or it may be turned off in System Settings › Menu Bar.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Quit Recess"))
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
        return false
    }
}

private struct PanelView: View {
    @ObservedObject var model: RecessModel
    @Environment(\.openWindow) private var openWindow
    @State private var draftURL = ""
    @State private var draftUsername = ""
    @State private var draftPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            actionsCard

            if let message = model.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let message = model.statusMessage {
                HStack(spacing: 6) {
                    if model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if model.showSettings {
                settingsCard
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 290)
        .onAppear {
            model.refreshStatus()
        }
    }

    private var header: some View {
        HStack {
            Text("Recess")
                .font(.headline)
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(model.badgeColor)
                    .frame(width: 7, height: 7)
                Text(model.badgeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                model.refreshStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(model.isRefreshing || model.isBusy)
            .help(String(localized: "Refresh"))
        }
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pause Kids Timer")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(RecessModel.pauseOptions, id: \.self) { hours in
                    Button {
                        model.pause(hours: hours)
                    } label: {
                        Text(label(for: hours))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(model.isBusy)
                }
            }

            Button {
                model.resume()
            } label: {
                Text("Resume Now")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(model.isBusy)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Router")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TextField(String(localized: "URL"), text: $draftURL)
                .textFieldStyle(.roundedBorder)

            TextField(String(localized: "Username"), text: $draftUsername)
                .textFieldStyle(.roundedBorder)

            SecureField(
                model.hasPassword ? String(localized: "Saved in Keychain") : String(localized: "Enter password"),
                text: $draftPassword
            )
            .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(String(localized: "Save")) {
                    if model.saveSettings(url: draftURL, username: draftUsername, password: draftPassword) {
                        draftPassword = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Divider()

            HStack {
                Text("Open at Login")
                    .font(.callout)
                Spacer()
                Toggle("Open at Login", isOn: Binding(
                    get: { model.openAtLogin },
                    set: { model.setOpenAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .onAppear {
            draftURL = model.routerURLString
            draftUsername = model.username
            draftPassword = ""
        }
        .onDisappear {
            draftPassword = ""
        }
    }

    private var footer: some View {
        HStack {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    model.showSettings.toggle()
                }
            } label: {
                Label(String(localized: "Settings"), systemImage: "gearshape")
                    .font(.callout)
            }
            .buttonStyle(.borderless)

            Spacer()

            Button {
                openWindow(id: "management")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Image(systemName: "macwindow")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Open Details Window"))

            Button {
                model.openAdminPage()
            } label: {
                Image(systemName: "safari")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Open Admin Page"))

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit Recess")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
        }
        .foregroundStyle(.secondary)
    }

    private func label(for hours: Int) -> String {
        switch hours {
        case 1: String(localized: "1h")
        case 2: String(localized: "2h")
        case 6: String(localized: "6h")
        default: "\(hours)h"
        }
    }
}
