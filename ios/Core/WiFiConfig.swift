import Foundation
import SwiftProtobuf

/// What the device reports after it got Wi-Fi details.
enum WiFiStatus: Equatable, Sendable {
    case connecting
    case connected(ipAddress: String)
    case failed(LiteError)
}

/// Builds and reads the protobuf messages of the "prov-config" endpoint.
enum WiFiConfig {
    static func setConfig(ssid: String, password: String) throws -> Data {
        var payload = WiFiConfigPayload()
        payload.msg = .typeCmdSetConfig
        payload.cmdSetConfig.ssid = Data(ssid.utf8)
        payload.cmdSetConfig.passphrase = Data(password.utf8)
        return try payload.serializedBytes()
    }

    static func applyConfig() throws -> Data {
        var payload = WiFiConfigPayload()
        payload.msg = .typeCmdApplyConfig
        payload.cmdApplyConfig = CmdApplyConfig()
        return try payload.serializedBytes()
    }

    static func getStatus() throws -> Data {
        var payload = WiFiConfigPayload()
        payload.msg = .typeCmdGetStatus
        payload.cmdGetStatus = CmdGetStatus()
        return try payload.serializedBytes()
    }

    static func checkSetConfig(_ data: Data) throws {
        let payload = try parse(data, expecting: .typeRespSetConfig)
        guard payload.respSetConfig.status == .success else { throw LiteError.invalidResponse }
    }

    static func checkApplyConfig(_ data: Data) throws {
        let payload = try parse(data, expecting: .typeRespApplyConfig)
        guard payload.respApplyConfig.status == .success else { throw LiteError.invalidResponse }
    }

    static func parseStatus(_ data: Data) throws -> WiFiStatus {
        let response = try parse(data, expecting: .typeRespGetStatus).respGetStatus
        guard response.status == .success else { throw LiteError.invalidResponse }

        switch response.staState {
        case .connected:
            guard case .connected(let info) = response.state else { throw LiteError.invalidResponse }
            return .connected(ipAddress: info.ip4Addr)
        case .connecting:
            return .connecting
        case .disconnected, .connectionFailed:
            if case .failReason(.authError) = response.state { return .failed(.wrongPassword) }
            return .failed(.networkNotFound)
        case .UNRECOGNIZED:
            throw LiteError.invalidResponse
        }
    }

    private static func parse(_ data: Data, expecting type: WiFiConfigMsgType) throws -> WiFiConfigPayload {
        guard let payload = try? WiFiConfigPayload(serializedBytes: data), payload.msg == type else {
            throw LiteError.invalidResponse
        }
        return payload
    }
}
