import Foundation

/// Everything that can go wrong, with a message the user can act on.
enum LiteError: Error, Equatable, LocalizedError {
    case bluetoothOff
    case bluetoothDenied
    case bluetoothUnsupported
    case deviceNotFound
    case connectionFailed
    case disconnected
    case timeout
    case wrongPoP
    case wrongPassword
    case networkNotFound
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: "Bluetooth is off. Turn it on in Settings or Control Center."
        case .bluetoothDenied: "This app may not use Bluetooth. Allow it in Settings › Privacy & Security › Bluetooth."
        case .bluetoothUnsupported: "This device has no Bluetooth LE. Use a real iPhone, not the Simulator."
        case .deviceNotFound: "The device is gone. Scan again."
        case .connectionFailed: "Could not connect to the device. Move closer and try again."
        case .disconnected: "The device disconnected. Scan and connect again."
        case .timeout: "The device did not answer in time. Try again."
        case .wrongPoP: "The device refused the code. App and firmware must use the same PoP."
        case .wrongPassword: "Wrong Wi-Fi password. Check it and send again."
        case .networkNotFound: "Network not found. Check the name. ESP32 chips use 2.4 GHz only."
        case .invalidResponse: "The device sent an answer the app does not understand."
        }
    }
}
