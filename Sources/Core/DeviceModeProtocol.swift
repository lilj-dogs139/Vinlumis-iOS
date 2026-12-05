import Foundation

struct DeviceModeState: Equatable {
    static let version: UInt8 = 1
    static let transitionPending: UInt8 = 1 << 0
    static let gasStopped: UInt8 = 1 << 1
    static let wifiLatched: UInt8 = 1 << 2
    static let wifiDriverStopped: UInt8 = 1 << 3
    static let uploadIntervention: UInt8 = 1 << 5
    static let temperatureUpload: UInt8 = 1 << 6
    static let uploadControl: UInt8 = 1 << 7

    let desired: DeviceUseMode
    let applied: DeviceUseMode
    let flags: UInt8
    let wifiAttempts: UInt8
    let wifiLimit: UInt8
    let lastRequestID: UInt16
    let revision: UInt32
    let wifiGeneration: UInt32
    let lastError: Int32

    var isTransitionPending: Bool { flags & Self.transitionPending != 0 || desired != applied }
    var isGasStopped: Bool { flags & Self.gasStopped != 0 }
    var isWiFiLatched: Bool { flags & Self.wifiLatched != 0 }
    var isWiFiDriverStopped: Bool { flags & Self.wifiDriverStopped != 0 }
    var requiresUploadIntervention: Bool { flags & Self.uploadIntervention != 0 }
    var supportsTemperatureUpload: Bool { flags & Self.uploadControl != 0 }
    var temperatureUploadEnabled: Bool { flags & Self.temperatureUpload != 0 }
    var allowsPhoneRelay: Bool {
        if !supportsTemperatureUpload { return !isTransitionPending }
        if desired == .temperature || applied == .temperature {
            return supportsTemperatureUpload && temperatureUploadEnabled && !isTransitionPending
        }
        return !isTransitionPending
    }
    var nextRequestID: UInt16 { lastRequestID == UInt16.max ? 1 : lastRequestID + 1 }

    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count == 20, b[0] == Self.version, b[5] == 5,
              let desired = Self.mode(b[1]), let applied = Self.mode(b[2]),
              b[4] <= b[5] else { return nil }
        self.desired = desired; self.applied = applied; flags = b[3]
        wifiAttempts = b[4]; wifiLimit = b[5]
        lastRequestID = UInt16(b[6]) | UInt16(b[7]) << 8
        revision = Self.u32(b, 8); wifiGeneration = Self.u32(b, 12)
        lastError = Int32(bitPattern: Self.u32(b, 16))
    }

    func setCommand(_ mode: DeviceUseMode, requestID: UInt16) -> Data {
        Self.command(opcode: 1, mode: mode, revision: revision, requestID: requestID)
    }
    func retryWiFiCommand(requestID: UInt16) -> Data {
        Self.command(opcode: 2, mode: desired, revision: revision, requestID: requestID)
    }
    func temperatureUploadCommand(_ enabled: Bool, requestID: UInt16) -> Data {
        var bytes = [UInt8](Self.command(opcode: 3, mode: .temperature, revision: revision, requestID: requestID))
        bytes[2] = enabled ? 1 : 0
        return Data(bytes)
    }

    private static func command(opcode: UInt8, mode: DeviceUseMode, revision: UInt32,
                                requestID: UInt16) -> Data {
        precondition(requestID != 0)
        return Data([version, opcode, wire(mode), 0,
              UInt8(truncatingIfNeeded: revision), UInt8(truncatingIfNeeded: revision >> 8),
              UInt8(truncatingIfNeeded: revision >> 16), UInt8(truncatingIfNeeded: revision >> 24),
              UInt8(truncatingIfNeeded: requestID), UInt8(truncatingIfNeeded: requestID >> 8)])
    }
    private static func mode(_ value: UInt8) -> DeviceUseMode? {
        switch value { case 1: return .decant; case 2: return .temperature; case 3: return .environment; default: return nil }
    }
    private static func wire(_ value: DeviceUseMode) -> UInt8 {
        switch value { case .decant: return 1; case .temperature: return 2; case .environment: return 3 }
    }
    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
        UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

enum TemperatureUploadConfirmation {
    static func evaluate(_ state: DeviceModeState, enabled: Bool, requestID: UInt16,
                         expectedRevision: UInt32, expired: Bool) -> DeviceModeConfirmation.Action {
        guard state.supportsTemperatureUpload, state.desired == .temperature,
              state.applied == .temperature, !state.isTransitionPending else { return .conflict }
        let next = expectedRevision == UInt32.max ? 1 : expectedRevision + 1
        guard state.lastRequestID == requestID, state.revision == next else {
            return state.revision == expectedRevision && !expired ? .poll : .conflict
        }
        guard state.temperatureUploadEnabled == enabled else { return .conflict }
        if !enabled && !state.isWiFiDriverStopped { return expired ? .fail : .poll }
        return .complete
    }
}

enum CalibrationModeReadiness: Equatable {
    case unknown
    case switchRequired
    case transitioning
    case gasStopUnconfirmed
    case ready

    static func evaluate(_ state: DeviceModeState?) -> Self {
        guard let state else { return .unknown }
        if state.desired == .temperature && state.applied == .temperature &&
            !state.isTransitionPending {
            return state.isGasStopped ? .ready : .gasStopUnconfirmed
        }
        if state.desired == .temperature || state.isTransitionPending {
            return .transitioning
        }
        return .switchRequired
    }
}

enum DeviceModeConfirmation {
    enum Action: Equatable { case complete, poll, write, conflict, fail }

    static func evaluate(_ state: DeviceModeState, target: DeviceUseMode?, retryWiFi: Bool,
                         deadlineExpired: Bool, requestID: UInt16?,
                         expectedRevision: UInt32?, commandSent: Bool) -> Action {
        guard target != nil || retryWiFi else { return .complete }
        if let target, state.desired == target, state.applied == target,
           !state.isTransitionPending { return .complete }
        guard commandSent else { return .write }
        guard let requestID, let expectedRevision else { return .fail }
        if state.lastRequestID != requestID {
            if state.revision != expectedRevision { return .conflict }
            return deadlineExpired ? .fail : .poll
        }
        let acceptedRevision = expectedRevision == UInt32.max ? 1 : expectedRevision + 1
        guard state.revision == acceptedRevision else { return .conflict }
        if let target {
            guard state.desired == target else { return .conflict }
            if state.desired == target && state.applied == target && !state.isTransitionPending { return .complete }
            if deadlineExpired { return .fail }
            return .poll
        }
        if retryWiFi {
            if !state.isWiFiLatched && !state.requiresUploadIntervention { return .complete }
            return deadlineExpired ? .fail : .poll
        }
        return .complete
    }
}
