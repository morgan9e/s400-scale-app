import Foundation
@testable import S400Kit

final class FakeScale: ScaleTransport, @unchecked Sendable {
    enum Fault: Sendable {
        case dropRecord
        case corruptEvent
    }

    static let testToken = Data(repeating: 0x5A, count: 12)
    private static let loginOK = Data([0x21, 0, 0, 0])
    private static let recordsPerMessage = 5

    private enum LoginStep {
        case awaitingStart, awaitingAppRandHeader, awaitingAppRand, sendingDevRand, sendingProof
        case awaitingProofAck, awaitingAppProofHeader, awaitingAppProof, done
    }

    private let lock = NSLock()
    private let token: Data
    private let records: [String]
    private let fault: Fault?
    private let mailboxes: [ScaleChannel: Mailbox]

    private var step = LoginStep.awaitingStart
    private var appRand = Data()
    private let devRand = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    private var keys: SessionKeys?
    private var collected = Data()
    private var framesExpected = 0
    private var pendingFrames: [Data] = []
    private var outgoing: [Data] = []
    private var scaleIter: UInt16 = 1
    private var requests: [Data] = []

    init(token: Data = FakeScale.testToken, recordTexts: [String], fault: Fault? = nil) {
        self.token = token
        self.records = recordTexts
        self.fault = fault
        self.mailboxes = Dictionary(uniqueKeysWithValues: ScaleChannel.allCases.map { ($0, Mailbox()) })
    }

    var receivedRequests: [Data] { lock.withLock { requests } }

    func receive(on channel: ScaleChannel, timeout: Duration) async throws -> Data {
        try await mailboxes[channel]!.next(timeout: timeout)
    }

    func write(_ data: Data, to channel: ScaleChannel) async throws {
        lock.withLock {
            switch channel {
            case .upnp:
                if data == Data([0x24, 0, 0, 0]) { step = .awaitingAppRandHeader }
            case .avdtp: handleLogin(data)
            case .vend1a: handleRequest(data)
            case .cmtp: handleEventAck(data)
            }
        }
    }

    private func push(_ data: Data, _ channel: ScaleChannel) {
        mailboxes[channel]!.push(data)
    }

    private func handleLogin(_ data: Data) {
        switch step {
        case .awaitingAppRandHeader where data == Framing.header(type: 0x0B, frameCount: 1):
            push(ScaleSession.ready, .avdtp)
            step = .awaitingAppRand
        case .awaitingAppRand:
            appRand = Data(data.dropFirst(2))
            push(ScaleSession.received, .avdtp)
            pendingFrames = Framing.frames(for: devRand)
            push(Framing.header(type: 0x0D, frameCount: 1), .avdtp)
            step = .sendingDevRand
        case .sendingDevRand where data == ScaleSession.ready:
            pendingFrames.forEach { push($0, .avdtp) }
        case .sendingDevRand where data == ScaleSession.received:
            let derived = SessionKeys(token: token, appRand: appRand, devRand: devRand)
            keys = derived
            pendingFrames = Framing.frames(for: derived.scaleProof(appRand: appRand, devRand: devRand))
            push(Framing.header(type: 0x0C, frameCount: 2), .avdtp)
            step = .sendingProof
        case .sendingProof where data == ScaleSession.ready:
            pendingFrames.forEach { push($0, .avdtp) }
            step = .awaitingProofAck
        case .awaitingProofAck where data == ScaleSession.received:
            step = .awaitingAppProofHeader
        case .awaitingAppProofHeader where data == Framing.header(type: 0x0A, frameCount: 2):
            collected = Data()
            push(ScaleSession.ready, .avdtp)
            step = .awaitingAppProof
        case .awaitingAppProof:
            collected += data.dropFirst(2)
            guard collected.count == 32, let keys else { return }
            push(ScaleSession.received, .avdtp)
            if collected == keys.appProof(appRand: appRand, devRand: devRand) {
                push(Self.loginOK, .upnp)
                step = .done
            }
        default:
            break
        }
    }

    private func handleRequest(_ data: Data) {
        guard step == .done, let keys else { return }
        let bytes = Array(data)
        if bytes.count >= 6, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0 {
            framesExpected = Int(bytes[4]) | Int(bytes[5]) << 8
            collected = Data()
            push(ScaleSession.ready, .vend1a)
            return
        }
        collected += data.dropFirst(2)
        guard Int(bytes[0]) | Int(bytes[1]) << 8 >= framesExpected else { return }
        push(ScaleSession.received, .vend1a)
        guard let plain = keys.openFromApp(collected) else { return }
        requests.append(plain)
        if Data(plain.dropFirst(4)) == ScaleSession.requestOfflineData {
            queueOfflineData()
        }
    }

    private func queueOfflineData() {
        let toSend = fault == .dropRecord ? Array(records.dropLast()) : records
        outgoing = [
            Self.message([0x06, 0, 0]),
            Self.message([0x07, 9, 2, 0, 1, 3, 0, 0x01, 0x10, UInt8(records.count)]),
        ]
        let newestFirst = Array(toSend.reversed())
        for start in stride(from: 0, to: newestFirst.count, by: Self.recordsPerMessage) {
            let batch = newestFirst[start..<min(start + Self.recordsPerMessage, newestFirst.count)]
            let text = Array(batch.joined(separator: "_").utf8)
            let tag = UInt16(10 << 12) | UInt16(text.count)
            outgoing.append(Self.message(
                [0x07, 9, 1, 0, 1, 1, 0, UInt8(tag & 0xFF), UInt8(tag >> 8)] + text
            ))
        }
        sendNextEvent()
    }

    private static func message(_ body: [UInt8]) -> Data {
        let header = UInt16(0x2000) | UInt16(body.count + 4)
        return Data([UInt8(header & 0xFF), UInt8(header >> 8), 1, 0] + body)
    }

    private func sendNextEvent() {
        guard !outgoing.isEmpty, let keys else { return }
        var sealed = keys.sealFromScale(outgoing.removeFirst(), iter: scaleIter)
        scaleIter += 1
        if fault == .corruptEvent, outgoing.count == 1 {
            sealed[sealed.count - 1] ^= 0xFF
        }
        pendingFrames = Framing.frames(for: sealed)
        push(Framing.header(type: 0, frameCount: pendingFrames.count), .cmtp)
    }

    private func handleEventAck(_ data: Data) {
        if data == ScaleSession.ready {
            pendingFrames.forEach { push($0, .cmtp) }
        } else if data == ScaleSession.received {
            sendNextEvent()
        }
    }
}

extension SessionKeys {
    func sealFromScale(_ plain: Data, iter: UInt16) -> Data {
        Self.seal(plain, key: devKey, iv: devIV, iter: iter)
    }

    func openFromApp(_ wire: Data) -> Data? {
        Self.open(wire, key: appKey, iv: appIV)
    }
}
