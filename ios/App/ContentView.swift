import SwiftUI

/// The whole app: find the device, connect, type the Wi-Fi details, send.
struct ContentView: View {
    @State private var model = SetupModel()

    var body: some View {
        NavigationStack {
            Form {
                deviceSection
                wifiSection
                if let message = model.errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("BLE Setup Lite")
            .toolbar {
                if model.phase != .idle {
                    Button("Start Over") { model.startOver() }
                }
            }
        }
    }

    // MARK: 1. Device

    @ViewBuilder
    private var deviceSection: some View {
        Section {
            switch model.phase {
            case .idle:
                Button("Scan for Devices", systemImage: "antenna.radiowaves.left.and.right") { model.scan() }
            case .scanning:
                if model.devices.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Looking for \(Provisioner.deviceNamePrefix) devices…").foregroundStyle(.secondary)
                    }
                }
                ForEach(model.devices) { device in
                    Button {
                        Task { await model.connect(to: device) }
                    } label: {
                        LabeledContent(device.name, value: "\(device.rssi) dBm")
                    }
                }
            case .connecting(let device):
                HStack {
                    ProgressView()
                    Text("Connecting to \(device.name)…")
                }
            case .ready(let device), .sending(let device):
                Label("\(device.name) · secure session ready", systemImage: "lock.fill")
            case .online(let device, _):
                Label(device.name, systemImage: "checkmark.circle.fill")
            }
        } header: {
            Text("1. Device")
        }
    }

    // MARK: 2. Wi-Fi

    /// Says why "Send" is off, so a grey button never leaves the user guessing.
    private var wifiFooter: String {
        let note = "The device uses 2.4 GHz Wi-Fi only."
        switch model.phase {
        case .sending, .online: return note
        default: return [model.sendHint, note].compactMap { $0 }.joined(separator: " ")
        }
    }

    @ViewBuilder
    private var wifiSection: some View {
        Section {
            if case .online(_, let ipAddress) = model.phase {
                Label("Your device is online", systemImage: "wifi")
                    .foregroundStyle(.green)
                LabeledContent("IP address", value: ipAddress)
            } else {
                TextField("Network name (SSID)", text: $model.ssid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $model.password)
                if case .sending = model.phase {
                    HStack {
                        ProgressView()
                        Text("Joining \(model.ssid)…")
                    }
                } else {
                    Button("Send to Device", systemImage: "paperplane.fill") {
                        Task { await model.send() }
                    }
                    .disabled(!model.canSend)
                    // A form keeps the icon blue and the text white when a button is off, so it looks ready to tap.
                    .foregroundStyle(model.canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            }
        } header: {
            Text("2. Wi-Fi")
        } footer: {
            Text(wifiFooter)
        }
    }
}

#Preview {
    ContentView()
}
