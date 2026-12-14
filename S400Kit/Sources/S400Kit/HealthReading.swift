import CryptoKit
import Foundation

public struct HealthReading: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case bodyMass
        case bodyFat
        case leanMass
        case bmi
    }

    public let kind: Kind
    public let value: Double
    public let syncIdentifier: String

    public static func syncIdentifier(key: String, kind: Kind) -> String {
        "\(key).\(kind.rawValue)"
    }
}

extension WeighIn {
    public var healthKey: String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var healthReadings: [HealthReading] {
        let values: [(HealthReading.Kind, Double?)] = [
            (.bodyMass, value(.weight)),
            (.bodyFat, value(.fatPercent).map { $0 / 100 }),
            (.leanMass, value(.fatFree)),
            (.bmi, value(.bmi)),
        ]
        let key = healthKey
        return values.compactMap { kind, value in
            value.map {
                HealthReading(kind: kind, value: $0, syncIdentifier: HealthReading.syncIdentifier(key: key, kind: kind))
            }
        }
    }
}

public let sessionGapSeconds = 300

public func weighInsForHealth(_ weighIns: [WeighIn]) -> [WeighIn] {
    var chosen: [WeighIn] = []
    var session: [WeighIn] = []

    func closeSession() {
        if let pick = session.last(where: { $0.kind == .full }) ?? session.last {
            chosen.append(pick)
        }
        session = []
    }

    for item in weighIns {
        if let previous = session.last, item.unixTime - previous.unixTime > sessionGapSeconds {
            closeSession()
        }
        session.append(item)
    }
    closeSession()
    return chosen
}
