@preconcurrency import HealthKit
import S400Kit

@MainActor
enum HealthWriter {
    private static let store = HKHealthStore()
    private static let scale = HKDevice(
        name: "Xiaomi Body Composition Scale S400", manufacturer: "Xiaomi", model: "S400",
        hardwareVersion: nil, firmwareVersion: nil, softwareVersion: nil,
        localIdentifier: nil, udiDeviceIdentifier: nil
    )

    private static func type(_ kind: HealthReading.Kind) -> HKQuantityType {
        switch kind {
        case .bodyMass: HKQuantityType(.bodyMass)
        case .bodyFat: HKQuantityType(.bodyFatPercentage)
        case .leanMass: HKQuantityType(.leanBodyMass)
        case .bmi: HKQuantityType(.bodyMassIndex)
        }
    }

    private static func unit(_ kind: HealthReading.Kind) -> HKUnit {
        switch kind {
        case .bodyMass, .leanMass: .gramUnit(with: .kilo)
        case .bodyFat: .percent()
        case .bmi: .count()
        }
    }

    private static func isAllowed(_ kind: HealthReading.Kind) -> Bool {
        store.authorizationStatus(for: type(kind)) == .sharingAuthorized
    }

    static var hasFullAccess: Bool {
        HealthReading.Kind.allCases.allSatisfy(isAllowed)
    }

    static func requestAccess() async throws {
        let types = Set<HKSampleType>(HealthReading.Kind.allCases.map(type))
        try await store.requestAuthorization(toShare: types, read: [])
    }

    static func write(_ items: [WeighIn]) async throws {
        var samples: [HKObject] = []
        for item in items {
            for reading in item.healthReadings where isAllowed(reading.kind) {
                var metadata: [String: Any] = [
                    HKMetadataKeySyncIdentifier: reading.syncIdentifier,
                    HKMetadataKeySyncVersion: NSNumber(value: 1),
                ]
                if item.isManual { metadata[HKMetadataKeyWasUserEntered] = true }
                samples.append(HKQuantitySample(
                    type: type(reading.kind),
                    quantity: HKQuantity(unit: unit(reading.kind), doubleValue: reading.value),
                    start: item.date,
                    end: item.date,
                    device: item.isManual ? nil : scale,
                    metadata: metadata
                ))
            }
        }
        guard !samples.isEmpty else { return }
        try await store.save(samples)
    }

    static func remove(keys: Set<String>) async throws {
        guard !keys.isEmpty else { return }
        for kind in HealthReading.Kind.allCases where isAllowed(kind) {
            let identifiers = keys.map { HealthReading.syncIdentifier(key: $0, kind: kind) }
            let predicate = HKQuery.predicateForObjects(
                withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: identifiers
            )
            _ = try await store.deleteObjects(of: type(kind), predicate: predicate)
        }
    }
}
