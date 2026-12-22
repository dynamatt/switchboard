#if canImport(AppKit)
import AppKit
import SwiftUI
import SwitchboardCore

struct MenuBarLabel: View {
    @ObservedObject var store: ServiceStore

    var body: some View {
        let running = store.runningCount
        HStack(spacing: 3) {
            Image(systemName: running > 0 ? "terminal.fill" : "terminal")
            if running > 0 { Text("\(running)") }
        }
        .accessibilityLabel("Switchboard, \(running) running")
    }
}

struct MenuContent: View {
    @ObservedObject var store: ServiceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let error = store.configError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    .padding(.bottom, 4)
            }

            if store.services.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "terminal").font(.title2).foregroundStyle(.secondary)
                    Text("No services yet").font(.headline)
                    Button("Edit Config…") { store.openConfig() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                ForEach(store.services) { service in
                    ServiceRow(service: service, store: store)
                }
            }

            Divider().padding(.vertical, 4)
            FooterBar(store: store)
        }
        .padding(6)
        .frame(width: 320)
    }
}

struct ServiceRow: View {
    let service: ServiceConfig
    @ObservedObject var store: ServiceStore
    @State private var hovering = false

    var body: some View {
        let state = store.state(of: service)
        HStack(spacing: 10) {
            StatusDot(state: state)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.name).lineLimit(1)
                Text(subtitle(for: state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let url = service.url {
                Button { store.openInBrowser(service) } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(.borderless)
                .disabled(!state.isRunning)
                .help("Open \(url.absoluteString)")
                .accessibilityLabel("Open \(service.name) in browser")
            }
            Toggle(service.name, isOn: Binding(
                get: { state.isActive },
                set: { $0 ? store.start(service) : store.stop(service) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .disabled(state == .stopping)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Restart") { store.restart(service) }.disabled(!state.isRunning && !state.isStarting)
            if service.url != nil {
                Button("Open in Browser") { store.openInBrowser(service) }.disabled(!state.isRunning)
            }
            Button("Show Log") { store.openLog(service) }
            Button("Copy Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(service.command, forType: .string)
            }
        }
    }

    private func subtitle(for state: RunState) -> String {
        switch state {
        case .running:
            guard let url = service.url, let host = url.host else { return "Running" }
            return url.port.map { "\(host):\($0)" } ?? host
        case .starting:
            guard let url = service.url, let host = url.host else { return "Starting…" }
            return "Waiting for " + (url.port.map { "\(host):\($0)" } ?? host) + "…"
        case .stopping: return "Stopping…"
        case .failed(let message): return message
        case .stopped: return service.command
        }
    }
}

struct StatusDot: View {
    let state: RunState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .running: return .green
        case .starting: return .yellow
        case .stopping: return .orange
        case .failed: return .red
        case .stopped: return Color.secondary.opacity(0.5)
        }
    }

    private var label: String {
        switch state {
        case .running: return "Running"
        case .starting: return "Starting"
        case .stopping: return "Stopping"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        }
    }
}

struct FooterBar: View {
    @ObservedObject var store: ServiceStore

    var body: some View {
        HStack {
            Button("Start All") { store.startAll() }
                .disabled(store.services.isEmpty)
            Button("Stop All") { store.stopAll() }
                .disabled(store.runningCount == 0)
            Spacer()
            Menu {
                Button("Edit Config…") { store.openConfig() }
                Button("Reload Config") { store.reload() }
                Button("Show Logs in Finder") { store.revealLogs() }
                Divider()
                Toggle("Launch at Login", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                ))
                Divider()
                Button("Quit Switchboard") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
#endif
