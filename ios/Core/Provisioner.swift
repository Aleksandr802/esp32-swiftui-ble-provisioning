@preconcurrency import CoreBluetooth
import Foundation

/// A device found by the scan.
struct Device: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let rssi: Int
}

/// Talks to an ESP-IDF wifi_provisioning device over Bluetooth LE.
///
/// Kept small on purpose: it runs on the main actor, so CoreBluetooth calls back on the main queue
/// and needs no locks. One request runs at a time, which is all the protocol needs.
///
/// How ESP-IDF provisioning looks over BLE: one service with one characteristic per endpoint.
/// Each characteristic has a "user description" (0x2901) holding the endpoint name, like "prov-session".
/// A request is a write; the answer is read back from the same characteristic.
@MainActor
final class Provisioner: NSObject {
    /// Must match the firmware (main.c).
    static let serviceUUID = CBUUID(string: "418B6440-FEEA-4E72-B7F0-8EA03DE44B2F")
    static let pop = "abcd1234"
    static let deviceNamePrefix = "PROV_"

    /// Called when the device drops the link on its own (unplugged, out of range, Bluetooth off).
    var onConnectionLost: (() -> Void)?

    private var central: CBCentralManager?
    private var stateWaiters: [CheckedContinuation<Void, Never>] = []
    private var scanContinuation: AsyncStream<[Device]>.Continuation?
    private var found: [UUID: (peripheral: CBPeripheral, device: Device)] = [:]

    private var peripheral: CBPeripheral?
    private var endpoints: [String: CBCharacteristic] = [:]
    private var cipher: AESCTRStream?
    private var pending: (step: Step, continuation: CheckedContinuation<Data?, any Error>)?
    private var timeoutTask: Task<Void, Never>?

    private enum Step { case connect, services, characteristics, descriptors, readDescriptor, write, read }

    // MARK: - Public API

    /// Streams the devices found so far, strongest signal first. Call `stopScan()` to end it.
    func scan() async throws -> AsyncStream<[Device]> {
        let central = try await poweredOnCentral()
        stopScan()
        found = [:]
        let (stream, continuation) = AsyncStream.makeStream(of: [Device].self)
        scanContinuation = continuation
        central.scanForPeripherals(withServices: [Self.serviceUUID])
        return stream
    }

    func stopScan() {
        if central?.state == .poweredOn { central?.stopScan() }
        scanContinuation?.finish()
        scanContinuation = nil
    }

    /// Connects, finds the endpoints and starts the encrypted Security 1 session.
    func connect(to device: Device) async throws {
        guard let central, let peripheral = found[device.id]?.peripheral else { throw LiteError.deviceNotFound }
        stopScan()  // scanning while connected slows the link down
        disconnect()
        self.peripheral = peripheral
        peripheral.delegate = self
        do {
            try await perform(.connect) { central.connect(peripheral) }
            try await findEndpoints(of: peripheral)
            try await startSession()
        } catch {
            disconnect()
            throw error
        }
    }

    /// Sends the Wi-Fi details, then waits until the device is online or reports a failure.
    func sendWiFi(ssid: String, password: String) async throws -> WiFiStatus {
        try WiFiConfig.checkSetConfig(await secureSend(WiFiConfig.setConfig(ssid: ssid, password: password)))
        try WiFiConfig.checkApplyConfig(await secureSend(WiFiConfig.applyConfig()))

        // Joining takes a few seconds; the firmware retries a few times before it reports a failure.
        for _ in 0..<30 {
            try await Task.sleep(for: .seconds(1))
            let status = try WiFiConfig.parseStatus(await secureSend(WiFiConfig.getStatus()))
            if status != .connecting { return status }
        }
        throw LiteError.timeout
    }

    /// Ends the connection. Safe to call at any time.
    func disconnect() {
        fail(with: LiteError.disconnected)
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        endpoints = [:]
        cipher = nil
    }

    // MARK: - Steps

    private func findEndpoints(of peripheral: CBPeripheral) async throws {
        try await perform(.services) { peripheral.discoverServices([Self.serviceUUID]) }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            throw LiteError.connectionFailed
        }
        try await perform(.characteristics) { peripheral.discoverCharacteristics(nil, for: service) }

        let userDescription = CBUUID(string: CBUUIDCharacteristicUserDescriptionString)
        for characteristic in service.characteristics ?? [] {
            try await perform(.descriptors) { peripheral.discoverDescriptors(for: characteristic) }
            guard let descriptor = characteristic.descriptors?.first(where: { $0.uuid == userDescription }) else { continue }
            let value = try await perform(.readDescriptor) { peripheral.readValue(for: descriptor) } ?? Data()
            let name = String(decoding: value, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 \n"))
            endpoints[name] = characteristic
        }
    }

    private func startSession() async throws {
        var handshake = Security1Handshake(pop: Self.pop)
        let response0 = try await send(handshake.command0(), to: "prov-session")
        let command1 = try handshake.command1(response0: response0)
        let response1: Data
        do {
            response1 = try await send(command1, to: "prov-session")
        } catch LiteError.invalidResponse {
            // The device refuses a wrong proof by failing the write.
            throw LiteError.wrongPoP
        }
        cipher = try handshake.finish(response1: response1)
    }

    /// Encrypts a "prov-config" request, sends it and decrypts the answer.
    private func secureSend(_ request: Data) async throws -> Data {
        guard let cipher else { throw LiteError.disconnected }
        return try cipher.apply(await send(cipher.apply(request), to: "prov-config"))
    }

    private func send(_ request: Data, to endpoint: String) async throws -> Data {
        guard let peripheral, let characteristic = endpoints[endpoint] else { throw LiteError.disconnected }
        try await perform(.write) { peripheral.writeValue(request, for: characteristic, type: .withResponse) }
        return try await perform(.read) { peripheral.readValue(for: characteristic) } ?? Data()
    }

    private func poweredOnCentral() async throws -> CBCentralManager {
        // Created on first use, because creating it shows the Bluetooth permission prompt.
        let central = self.central ?? CBCentralManager(delegate: self, queue: nil)
        self.central = central
        while true {
            switch central.state {
            case .poweredOn: return central
            case .poweredOff: throw LiteError.bluetoothOff
            case .unauthorized: throw LiteError.bluetoothDenied
            case .unsupported: throw LiteError.bluetoothUnsupported
            // .unknown or .resetting: wait for the next update (on first launch, the permission prompt).
            default: await withCheckedContinuation { stateWaiters.append($0) }
            }
        }
    }

    // MARK: - One CoreBluetooth call at a time

    /// Starts one CoreBluetooth call and waits for its delegate callback, or times out after 10 seconds.
    @discardableResult
    private func perform(_ step: Step, start: () -> Void) async throws -> Data? {
        guard pending == nil else { throw LiteError.invalidResponse }  // only one request at a time
        return try await withCheckedThrowingContinuation { continuation in
            pending = (step, continuation)
            timeoutTask = Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }  // cancelled: finished in time
                self?.fail(with: LiteError.timeout)
            }
            start()
        }
    }

    private func complete(_ step: Step, error: (any Error)?, value: Data? = nil) {
        guard let operation = pending, operation.step == step else { return }  // late or unexpected callback
        pending = nil
        timeoutTask?.cancel()
        if error != nil {
            operation.continuation.resume(throwing: step == .connect ? LiteError.connectionFailed : LiteError.invalidResponse)
        } else {
            operation.continuation.resume(returning: value)
        }
    }

    private func fail(with error: LiteError) {
        guard let operation = pending else { return }
        pending = nil
        timeoutTask?.cancel()
        operation.continuation.resume(throwing: error)
    }
}

// MARK: - CoreBluetooth callbacks (on the main queue, so already on the main actor)

extension Provisioner: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            let waiters = stateWaiters
            stateWaiters = []
            waiters.forEach { $0.resume() }
            guard central.state != .poweredOn, peripheral != nil else { return }
            // When Bluetooth turns off, iOS drops the link without calling didDisconnect.
            disconnect()
            onConnectionLost?()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // The advertised name is fresher than `peripheral.name`, which iOS may have cached.
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        MainActor.assumeIsolated {
            guard let name, name.hasPrefix(Self.deviceNamePrefix) else { return }
            let device = Device(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
            found[peripheral.identifier] = (peripheral, device)
            scanContinuation?.yield(found.values.map(\.device).sorted { $0.rssi > $1.rssi })
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { complete(.connect, error: nil) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        MainActor.assumeIsolated { complete(.connect, error: error ?? LiteError.connectionFailed) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: (any Error)?) {
        MainActor.assumeIsolated {
            // Our own disconnect() clears `self.peripheral` first, so only drops by the device get past this.
            guard peripheral == self.peripheral else { return }
            disconnect()
            onConnectionLost?()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        MainActor.assumeIsolated { complete(.services, error: error) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        MainActor.assumeIsolated { complete(.characteristics, error: error) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic,
                                error: (any Error)?) {
        MainActor.assumeIsolated { complete(.descriptors, error: error) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: (any Error)?) {
        // iOS turns the 0x2901 descriptor into a String.
        let value = (descriptor.value as? String).map { Data($0.utf8) } ?? descriptor.value as? Data
        MainActor.assumeIsolated { complete(.readDescriptor, error: error, value: value) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        MainActor.assumeIsolated { complete(.write, error: error) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let value = characteristic.value
        MainActor.assumeIsolated { complete(.read, error: error, value: value) }
    }
}
