import AppKit
import DesignSystem
import SwiftUI

/// Settings › Remote Control: lets Claude Code drive Keystone through the
/// Chrome DevTools protocol, with the risk spelled out before it goes on.
struct RemoteControlSettingsView: View {
    let controller: RemoteControlController
    @State private var portText = ""
    @State private var confirmingEnable = false

    private var settings: RemoteControlSettings { controller.settings }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { settings.isEnabled }, set: { enabled in
            if enabled {
                confirmingEnable = true
            } else {
                controller.setEnabled(false)
            }
        })
    }

    private var statusText: String {
        if let port = controller.runningPort {
            return "On: listening on \(RemoteControlSettings.browserURL(port: port))."
        }
        return "Off."
    }

    var body: some View {
        Form {
            Section {
                Label {
                    Text("""
                    While remote control is on, any app on this Mac can read and control every \
                    page you're signed in to, without asking. Turn it on only while you use it, \
                    and only if you trust the software you run.
                    """)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Toggle("Allow Claude Code to control Keystone", isOn: enabledBinding)
                    .toggleStyle(.switch)
                HStack {
                    Text("Port")
                    TextField("Port", text: $portText, prompt: Text(verbatim: "\(RemoteControlSettings.defaultPort)"))
                        .labelsHidden()
                        .frame(width: 80)
                        .onSubmit(applyPort)
                    Button("Apply", action: applyPort)
                        .disabled(Int(portText) == settings.port)
                    if settings.port != RemoteControlSettings.defaultPort {
                        Button("Use \(String(RemoteControlSettings.defaultPort))") {
                            controller.resetPort()
                            portText = String(settings.port)
                        }
                    }
                }
                if let error = controller.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Text(statusText).foregroundStyle(.secondary)
                if controller.needsRestart {
                    Label("Quit and reopen Keystone to apply your changes.", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Remote control")
            } footer: {
                Text("""
                Uses the Chrome DevTools protocol, reachable only from this Mac (127.0.0.1). The \
                Claude extension can't control Keystone's tabs; use Claude Code with the setup below instead.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Section {
                snippet(RemoteControlSettings.claudeCodeCommand(port: settings.port), title: "Claude Code (Terminal)")
                snippet(RemoteControlSettings.mcpConfiguration(port: settings.port), title: "Other MCP clients (JSON)")
            } header: {
                Text("Set up Claude Code")
            } footer: {
                Text("""
                Run the command once, in Terminal (Node.js is required). Then ask Claude Code to \
                open, read or click through pages; it works in the tabs Keystone has open.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { portText = String(settings.port) }
        .alert("Turn on remote control?", isPresented: $confirmingEnable) {
            Button("Turn On", role: .destructive) { controller.setEnabled(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            Any app on this Mac will be able to control Keystone and read your signed-in pages \
            until you turn this off. It takes effect the next time Keystone opens.
            """)
        }
    }

    private func snippet(_ text: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .accessibilityLabel("Copy \(title)")
            }
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Not a number: -1 is out of range, so the controller shows the allowed range.
        let port = Int(trimmed) ?? -1
        if controller.setPort(port) { portText = String(port) }
    }
}

/// URL bar badge shown whenever this run has the DevTools port open.
struct RemoteControlBadge: View {
    let controller: RemoteControlController
    let openSettings: () -> Void

    var body: some View {
        if let port = controller.runningPort {
            Button(action: openSettings) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 4)
                    .frame(height: 22)
            }
            .buttonStyle(.chrome)
            .help("Remote control is on (port \(String(port))): apps on this Mac can control Keystone")
            .accessibilityLabel("Remote control on")
        }
    }
}
