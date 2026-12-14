import Foundation
import Security

public enum ScaleError: LocalizedError, Equatable, Sendable {
    case bluetoothOff
    case bluetoothDenied
    case bluetoothUnsupported
    case scaleNotFound
    case connectionFailed
    case disconnected
    case unexpectedLayout
    case tokenMismatch
    case loginFailed(String)
    case requestRefused(String)
    case noRecordCount
    case incomplete(reported: Int, received: Int)
    case badRecord

    public var errorDescription: String? {
        switch self {
        case .bluetoothOff: "Bluetooth is off."
        case .bluetoothDenied: "Allow Bluetooth for S400 in Settings."
        case .bluetoothUnsupported: "This device has no Bluetooth LE."
        case .scaleNotFound: "Scale not found. Step on it and try again."
        case .connectionFailed: "Couldn't connect. Close Mi Home and try again."
        case .disconnected: "The scale disconnected. Nothing was saved."
        case .unexpectedLayout: "This isn't an S400."
        case .tokenMismatch: "Wrong token. It changes when the scale is re-added in Mi Home."
        case .loginFailed(let step): "Login failed while \(step). Close Mi Home and try again."
        case .requestRefused(let reason): "The scale refused the request (\(reason))."
        case .noRecordCount: "No record count. Nothing was saved."
        case .incomplete(let reported, let received): "Got \(received) of \(reported) records. Nothing was saved."
        case .badRecord: "Unexpected record format. Nothing was saved."
        }
    }
}

public enum FetchProgress: Sendable, Equatable {
    case searching
    case connecting
    case loggingIn
    case reading(received: Int, total: Int?)
}

public struct ScaleSession: Sendable {
    static let requestOfflineData = Data([0x05, 9, 1, 0, 1, 4, 0, 0x01, 0x10, 0])

    private static let loginStart = Data([0x24, 0, 0, 0])
    private static let loginOK = Data([0x21, 0, 0, 0])
    private static let sendAppRandHeader = Data([0, 0, 0, 0x0B, 1, 0])
    private static let sendAppProofHeader = Data([0, 0, 0, 0x0A, 2, 0])
    static let ready = Data([0, 0, 1, 1])
    static let received = Data([0, 0, 1, 0])
    static let payloadLength = 18

    private static let stepTimeout: Duration = .seconds(8)
    private static let replyTimeout: Duration = .seconds(2)
    private static let silenceTimeout: Duration = .seconds(6)
    private static let framePause: Duration = .milliseconds(50)

    private let transport: ScaleTransport
    private let token: Data

    public init(transport: ScaleTransport, token: Data) {
        self.transport = transport
        self.token = token
    }

    public func fetchRecords(
        progress: @Sendable (FetchProgress) -> Void = { _ in }
    ) async throws -> [WeighIn] {
        progress(.loggingIn)
        let keys = try await login()
        progress(.reading(received: 0, total: nil))
        return try await readRecords(keys: keys, progress: progress)
    }

    func login() async throws -> SessionKeys {
        var appRand = Data(count: 16)
        let status = appRand.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw ScaleError.loginFailed("creating a random value") }

        try await transport.write(Self.loginStart, to: .upnp)
        try await transport.write(Self.sendAppRandHeader, to: .avdtp)
        try await expect(Self.ready, on: .avdtp, "starting login")
        try await sendFrames(appRand, on: .avdtp)
        try await expect(Self.received, on: .avdtp, "sending the app random")

        let devRand = try await receiveLoginData("receiving the scale's random")
        guard devRand.count == 16 else { throw ScaleError.loginFailed("receiving the scale's random") }
        try await transport.write(Self.received, to: .avdtp)
        let scaleProof = try await receiveLoginData("receiving the scale's proof")

        let keys = SessionKeys(token: token, appRand: appRand, devRand: devRand)
        guard scaleProof == keys.scaleProof(appRand: appRand, devRand: devRand) else {
            throw ScaleError.tokenMismatch
        }

        try await transport.write(Self.received, to: .avdtp)
        try await transport.write(Self.sendAppProofHeader, to: .avdtp)
        try await expect(Self.ready, on: .avdtp, "sending the app's proof")
        try await sendFrames(keys.appProof(appRand: appRand, devRand: devRand), on: .avdtp)
        try await expect(Self.received, on: .avdtp, "sending the app's proof")
        try await expect(Self.loginOK, on: .upnp, "waiting for confirmation")
        return keys
    }

    private func next(on channel: ScaleChannel, _ step: String) async throws -> Data {
        do {
            return try await transport.receive(on: channel, timeout: Self.stepTimeout)
        } catch is ReceiveTimeout {
            throw ScaleError.loginFailed(step)
        }
    }

    private func expect(_ value: Data, on channel: ScaleChannel, _ step: String) async throws {
        guard try await next(on: channel, step) == value else { throw ScaleError.loginFailed(step) }
    }

    private func receiveLoginData(_ step: String) async throws -> Data {
        let header = Array(try await next(on: .avdtp, step))
        guard header.count >= 6, header[0] == 0, header[1] == 0, header[2] == 0 else {
            throw ScaleError.loginFailed(step)
        }
        let count = Int(header[4]) | Int(header[5]) << 8
        try await transport.write(Self.ready, to: .avdtp)
        var body = Data()
        for _ in 0..<count {
            body += try await next(on: .avdtp, step).dropFirst(2)
        }
        return body
    }

    private func sendFrames(_ data: Data, on channel: ScaleChannel) async throws {
        for frame in Framing.frames(for: data) {
            try await transport.write(frame, to: channel)
            try await Task.sleep(for: Self.framePause)
        }
    }

    private func sendRequest(keys: SessionKeys) async throws {
        let plain = Data([UInt8(Self.requestOfflineData.count), 0x20, 1, 0]) + Self.requestOfflineData
        let sealed = keys.sealFromApp(plain, iter: 0)
        try await transport.write(Framing.header(type: 0, frameCount: Framing.frameCount(for: sealed)), to: .vend1a)
        try await expectReply(Self.ready, "the header")
        try await sendFrames(sealed, on: .vend1a)
        try await expectReply(Self.received, "the message")
    }

    private func expectReply(_ value: Data, _ what: String) async throws {
        let reply: Data
        do {
            reply = try await transport.receive(on: .vend1a, timeout: Self.replyTimeout)
        } catch is ReceiveTimeout {
            throw ScaleError.requestRefused("no answer to \(what)")
        }
        guard reply == value else { throw ScaleError.requestRefused("unexpected answer to \(what)") }
    }

    private func readRecords(
        keys: SessionKeys,
        progress: @Sendable (FetchProgress) -> Void
    ) async throws -> [WeighIn] {
        try await sendRequest(keys: keys)

        var reported: Int?
        var fields: [String] = []
        var expectedFrames = 0
        var buffer = Data()

        while true {
            let chunk: [UInt8]
            do {
                chunk = Array(try await transport.receive(on: .cmtp, timeout: Self.silenceTimeout))
            } catch is ReceiveTimeout {
                break
            }

            if chunk.count >= 6, chunk[0] == 0, chunk[1] == 0, chunk[2] == 0 {
                expectedFrames = Int(chunk[4]) | Int(chunk[5]) << 8
                buffer = Data()
                try await transport.write(Self.ready, to: .cmtp)
            } else if chunk.count >= 2, expectedFrames > 0, chunk[0] != 0 || chunk[1] != 0 {
                buffer += Data(chunk[2...])
                guard Int(chunk[0]) | Int(chunk[1]) << 8 >= expectedFrames else { continue }

                if let plain = keys.openFromScale(buffer) {
                    switch OfflineEvent.parse(plain) {
                    case .count(let value): reported = value
                    case .records(let items): fields += items
                    case nil: break
                    }
                }
                try await transport.write(Self.received, to: .cmtp)
                expectedFrames = 0
                buffer = Data()

                progress(.reading(received: fields.count, total: reported))
                if let reported, fields.count == reported { break }
            }
        }

        guard let reported else { throw ScaleError.noRecordCount }
        guard fields.count == reported else {
            throw ScaleError.incomplete(reported: reported, received: fields.count)
        }
        return try fields.map {
            guard let weighIn = WeighIn(recordText: $0, source: "scale") else { throw ScaleError.badRecord }
            return weighIn
        }
    }
}

enum Framing {
    static func frameCount(for data: Data) -> Int {
        (data.count + ScaleSession.payloadLength - 1) / ScaleSession.payloadLength
    }

    static func header(type: UInt8, frameCount: Int) -> Data {
        Data([0, 0, 0, type, UInt8(frameCount & 0xFF), UInt8(frameCount >> 8)])
    }

    static func frames(for data: Data) -> [Data] {
        let bytes = Array(data)
        return (0..<frameCount(for: data)).map { index in
            let number = index + 1
            let start = index * ScaleSession.payloadLength
            let end = min(start + ScaleSession.payloadLength, bytes.count)
            return Data([UInt8(number & 0xFF), UInt8(number >> 8)] + bytes[start..<end])
        }
    }
}

enum OfflineEvent: Equatable {
    case count(Int)
    case records([String])

    static func parse(_ plain: Data) -> OfflineEvent? {
        let bytes = Array(plain)
        guard bytes.count >= 14, bytes[4] == 0x07, bytes[5] == 9, bytes[7] == 0 else { return nil }
        switch bytes[6] {
        case 2:
            return .count(Int(bytes[bytes.count - 1]))
        case 1:
            let tag = Int(bytes[11]) | Int(bytes[12]) << 8
            let end = 13 + (tag & 0xFFF)
            guard end <= bytes.count, let text = String(bytes: bytes[13..<end], encoding: .ascii) else {
                return nil
            }
            return .records(text.split(separator: "_").map(String.init))
        default:
            return nil
        }
    }
}
