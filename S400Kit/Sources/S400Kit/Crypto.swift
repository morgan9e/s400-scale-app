import CommonCrypto
import CryptoKit
import Foundation

public struct SessionKeys: Sendable, Equatable {
    public let devKey: Data
    public let appKey: Data
    public let devIV: Data
    public let appIV: Data

    public init(token: Data, appRand: Data, devRand: Data) {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: token),
            salt: appRand + devRand,
            info: Data("mible-login-info".utf8),
            outputByteCount: 64
        ).withUnsafeBytes { Data($0) }
        devKey = derived.subdata(in: 0..<16)
        appKey = derived.subdata(in: 16..<32)
        devIV = derived.subdata(in: 32..<36)
        appIV = derived.subdata(in: 36..<40)
    }

    public init(devKey: Data, appKey: Data, devIV: Data, appIV: Data) {
        self.devKey = devKey
        self.appKey = appKey
        self.devIV = devIV
        self.appIV = appIV
    }

    public func scaleProof(appRand: Data, devRand: Data) -> Data {
        hmacSHA256(key: devKey, message: devRand + appRand)
    }

    public func appProof(appRand: Data, devRand: Data) -> Data {
        hmacSHA256(key: appKey, message: appRand + devRand)
    }

    public func sealFromApp(_ plain: Data, iter: UInt16) -> Data {
        Self.seal(plain, key: appKey, iv: appIV, iter: iter)
    }

    public func openFromScale(_ wire: Data) -> Data? {
        Self.open(wire, key: devKey, iv: devIV)
    }

    private static func nonce(iv: Data, iter: [UInt8]) -> [UInt8] {
        Array(iv) + [0, 0, 0, 0] + iter + [0, 0]
    }

    static func seal(_ plain: Data, key: Data, iv: Data, iter: UInt16) -> Data {
        let iterBytes = [UInt8(iter & 0xFF), UInt8(iter >> 8)]
        let sealed = AESCCM.seal(Array(plain), key: Array(key), nonce: nonce(iv: iv, iter: iterBytes))
        return Data(iterBytes + sealed)
    }

    static func open(_ wire: Data, key: Data, iv: Data) -> Data? {
        let bytes = Array(wire)
        guard bytes.count >= 2 + AESCCM.tagLength else { return nil }
        let plain = AESCCM.open(Array(bytes[2...]), key: Array(key), nonce: nonce(iv: iv, iter: Array(bytes[..<2])))
        return plain.map { Data($0) }
    }
}

func hmacSHA256(key: Data, message: Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
}

enum AESCCM {
    static let tagLength = 4
    private static let nonceLength = 12
    private static let blockLength = 16

    static func seal(_ plain: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        let cipher = applyKeystream(plain, key: key, nonce: nonce)
        return cipher + tag(for: plain, key: key, nonce: nonce)
    }

    static func open(_ sealed: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8]? {
        guard sealed.count >= tagLength else { return nil }
        let cipher = Array(sealed[..<(sealed.count - tagLength)])
        let received = Array(sealed[(sealed.count - tagLength)...])
        let plain = applyKeystream(cipher, key: key, nonce: nonce)
        let expected = tag(for: plain, key: key, nonce: nonce)
        let difference = zip(received, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        return difference == 0 ? plain : nil
    }

    private static func encryptBlock(_ block: [UInt8], key: [UInt8]) -> [UInt8] {
        precondition(block.count == blockLength && key.count == blockLength)
        var output = [UInt8](repeating: 0, count: blockLength)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, key.count, nil, block, block.count, &output, output.count, &moved
        )
        precondition(status == kCCSuccess, "AES-ECB failed with valid inputs")
        return output
    }

    private static func counterBlock(_ counter: Int, nonce: [UInt8]) -> [UInt8] {
        precondition(nonce.count == nonceLength)
        return [0x02] + nonce + [UInt8((counter >> 16) & 0xFF), UInt8((counter >> 8) & 0xFF), UInt8(counter & 0xFF)]
    }

    private static func applyKeystream(_ input: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        var counter = 1
        var offset = 0
        while offset < input.count {
            let stream = encryptBlock(counterBlock(counter, nonce: nonce), key: key)
            for index in 0..<min(blockLength, input.count - offset) {
                output.append(input[offset + index] ^ stream[index])
            }
            offset += blockLength
            counter += 1
        }
        return output
    }

    private static func tag(for plain: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        let flags = UInt8(((tagLength - 2) / 2) << 3 | 2)
        let length = plain.count
        let first = [flags] + nonce + [UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]

        var mac = encryptBlock(first, key: key)
        var offset = 0
        while offset < plain.count {
            var block = [UInt8](repeating: 0, count: blockLength)
            for index in 0..<min(blockLength, plain.count - offset) {
                block[index] = plain[offset + index]
            }
            mac = encryptBlock(zip(mac, block).map { $0 ^ $1 }, key: key)
            offset += blockLength
        }
        let stream = encryptBlock(counterBlock(0, nonce: nonce), key: key)
        return (0..<tagLength).map { mac[$0] ^ stream[$0] }
    }
}
