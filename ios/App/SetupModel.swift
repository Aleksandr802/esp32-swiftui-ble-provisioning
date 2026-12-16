import Foundation
import Observation

/// The screen's state and actions. The view never touches Bluetooth; it only calls this model.
@MainActor
@Observable
final class SetupModel {
    enum Phase: Equatable {
        case idle
        case scanning
        case connecting(Device)
        case ready(Device)          // secure session started, waiting for Wi-Fi details
        case sending(Device)
        case online(Device, ipAddress: String)
    }

    private(set) var phase: Phase = .idle
    private(set) var devices: [Device] = []
    private(set) var errorMessage: String?
    var ssid = ""
    var password = ""

    @ObservationIgnored private let provisioner = Provisioner()
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    init() {
        provisioner.onConnectionLost = { [weak self] in
            guard let self, case .ready = phase else { return }
            phase = .idle
            errorMessage = LiteError.disconnected.localizedDescription
        }
    }

    var canSend: Bool { sendHint == nil }

    /// Why "Send" is off, or nil when it is on.
    var sendHint: String? {
        guard case .ready = phase else { return "Connect to a device first (step 1)." }
        return ssid.trimmingCharacters(in: .whitespaces).isEmpty ? "Type the network name." : nil
    }

    func scan() {
        errorMessage = nil
        devices = []
        phase = .scanning
        scanTask?.cancel()
        scanTask = Task {
            do {
                for await list in try await provisioner.scan() {
                    devices = list
                }
            } catch {
                show(error)
                phase = .idle
            }
        }
    }

    func connect(to device: Device) async {
        scanTask?.cancel()
        errorMessage = nil
        phase = .connecting(device)
        do {
            try await provisioner.connect(to: device)
            phase = .ready(device)
        } catch {
            show(error)
            phase = .idle
        }
    }

    func send() async {
        guard case .ready(let device) = phase else { return }
        errorMessage = nil
        phase = .sending(device)
        do {
            switch try await provisioner.sendWiFi(ssid: ssid.trimmingCharacters(in: .whitespaces), password: password) {
            case .connected(let ipAddress):
                phase = .online(device, ipAddress: ipAddress)
                provisioner.disconnect()  // setup is over; the device turns Bluetooth off
            case .failed(let reason):
                // The device waits for new details, so the user can fix them and send again.
                show(reason)
                phase = .ready(device)
            case .connecting:
                break  // sendWiFi never returns this
            }
        } catch {
            show(error)
            provisioner.disconnect()
            phase = .idle
        }
    }

    func startOver() {
        scanTask?.cancel()
        provisioner.stopScan()
        provisioner.disconnect()
        errorMessage = nil
        devices = []
        phase = .idle
    }

    private func show(_ error: any Error) {
        errorMessage = (error as? LiteError)?.localizedDescription ?? error.localizedDescription
    }
}
