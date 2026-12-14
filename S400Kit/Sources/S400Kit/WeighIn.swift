import Foundation

public struct WeighIn: Identifiable, Hashable, Sendable {
    public static let fieldCount = 33
    private static let matchedField = 1
    private static let statusField = 6
    private static let timeField = 7
    private static let fatField = 8
    private static let impedanceField = 31

    public enum Kind: String, Sendable {
        case full
        case weightOnly = "weight_only"
        case impedanceOnly = "impedance_only"
    }

    public let raw: [Int]
    public let source: String

    public init?(raw: [Int], source: String) {
        guard raw.count == Self.fieldCount else { return nil }
        self.raw = raw
        self.source = source
    }

    public init?(recordText: String, source: String) {
        let values = recordText.split(separator: ",").compactMap { Int($0) }
        self.init(raw: values, source: source)
    }

    public init?(manualAt date: Date, values: [Metric: Double], owner: [Int] = [0, 0, 0]) {
        guard owner.count == 3, let weight = values[.weight], weight > 0,
              values.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        var fields = [Int](repeating: 0, count: Self.fieldCount)
        fields.replaceSubrange(Self.matchedField...(Self.matchedField + 2), with: owner)
        fields[Self.statusField] = 1
        fields[Self.timeField] = Int(date.timeIntervalSince1970)
        for (metric, value) in values {
            fields[metric.field] = Int((value * Double(metric.divisor)).rounded())
        }
        self.init(raw: fields, source: Self.manualSource)
    }

    public static let manualSource = "manual"
    public var isManual: Bool { source == Self.manualSource }

    public var id: String {
        raw.dropFirst().map(String.init).joined(separator: ",")
    }

    public var unixTime: Int { raw[Self.timeField] }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(unixTime)) }
    public var profileMatched: Bool { raw[Self.matchedField] != 0 }

    public var kind: Kind {
        if raw[Self.fatField] != 0 { return .full }
        if raw[Self.impedanceField] != 0 { return .impedanceOnly }
        return .weightOnly
    }

    public func value(_ metric: Metric) -> Double? {
        let stored = raw[metric.field]
        return stored == 0 ? nil : Double(stored) / Double(metric.divisor)
    }

    public var weightKg: Double? { value(.weight) }
}

public enum Metric: String, CaseIterable, Identifiable, Sendable {
    case weight = "weight_kg"
    case heartRate = "heart_rate"
    case fatPercent = "fat_pct"
    case fatMass = "fat_kg"
    case muscleMass = "muscle_kg"
    case musclePercent = "muscle_pct"
    case skeletalMuscle = "skeletal_muscle_kg"
    case waterPercent = "water_pct"
    case waterMass = "water_kg"
    case proteinPercent = "protein_pct"
    case proteinMass = "protein_kg"
    case boneMass = "bone_kg"
    case bonePercent = "bone_pct"
    case fatFree = "fat_free_kg"
    case bmi = "bmi"
    case visceralFat = "visceral_fat"
    case bmr = "bmr_kcal"
    case standardWeight = "standard_weight_kg"
    case weightControl = "weight_control_kg"
    case fatControl = "fat_control_kg"
    case muscleControl = "muscle_control_kg"
    case waistHip = "waist_hip_ratio"
    case bodyType = "body_type"
    case metabolicAge = "metabolic_age"
    case bodyScore = "body_score"
    case impedance = "impedance_ohm"
    case impedance2 = "impedance2_ohm"

    public var id: String { rawValue }

    var field: Int {
        switch self {
        case .weight: 4
        case .heartRate: 5
        case .fatPercent: 8
        case .muscleMass: 9
        case .waterPercent: 10
        case .boneMass: 11
        case .visceralFat: 12
        case .proteinPercent: 13
        case .skeletalMuscle: 14
        case .bmi: 15
        case .standardWeight: 16
        case .muscleControl: 17
        case .weightControl: 18
        case .fatControl: 19
        case .waistHip: 20
        case .bmr: 21
        case .bodyType: 22
        case .metabolicAge: 23
        case .bodyScore: 24
        case .musclePercent: 25
        case .bonePercent: 26
        case .fatMass: 27
        case .fatFree: 28
        case .waterMass: 29
        case .proteinMass: 30
        case .impedance: 31
        case .impedance2: 32
        }
    }

    public var divisor: Int {
        switch self {
        case .heartRate, .visceralFat, .bmr, .bodyType, .metabolicAge, .bodyScore: 1
        default: 10
        }
    }

    public var label: String {
        switch self {
        case .weight: "Weight"
        case .heartRate: "Heart rate"
        case .fatPercent: "Body fat"
        case .fatMass: "Fat mass"
        case .muscleMass: "Muscle"
        case .musclePercent: "Muscle ratio"
        case .skeletalMuscle: "Skeletal muscle"
        case .waterPercent: "Body water"
        case .waterMass: "Water mass"
        case .proteinPercent: "Protein"
        case .proteinMass: "Protein mass"
        case .boneMass: "Bone mineral"
        case .bonePercent: "Bone"
        case .fatFree: "Fat-free mass"
        case .bmi: "BMI"
        case .visceralFat: "Visceral fat"
        case .bmr: "Basal metabolism"
        case .standardWeight: "Standard weight"
        case .weightControl: "Weight control"
        case .fatControl: "Fat control"
        case .muscleControl: "Muscle control"
        case .waistHip: "Waist-hip ratio"
        case .bodyType: "Body type code"
        case .metabolicAge: "Metabolic age"
        case .bodyScore: "Body score"
        case .impedance: "Impedance 1"
        case .impedance2: "Impedance 2"
        }
    }

    public var unit: String {
        switch self {
        case .weight, .fatMass, .muscleMass, .skeletalMuscle, .waterMass, .proteinMass, .boneMass,
             .fatFree, .standardWeight, .weightControl, .fatControl, .muscleControl: "kg"
        case .fatPercent, .musclePercent, .waterPercent, .proteinPercent, .bonePercent: "%"
        case .heartRate: "bpm"
        case .bmr: "kcal/day"
        case .metabolicAge: "years"
        case .impedance, .impedance2: "Ω"
        case .bmi, .visceralFat, .waistHip, .bodyType, .bodyScore: ""
        }
    }

    public func formatted(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(divisor == 1 ? 0 : 1)))
        return unit.isEmpty ? number : "\(number) \(unit)"
    }
}

public func mergeWeighIns(known: [WeighIn], incoming: [WeighIn]) -> (merged: [WeighIn], added: Int) {
    var seen = Set(known.map(\.id))
    var merged = known
    var added = 0
    for item in incoming where seen.insert(item.id).inserted {
        merged.append(item)
        added += 1
    }
    merged.sort { ($0.unixTime, $0.id) < ($1.unixTime, $1.id) }
    return (merged, added)
}

public enum MeasurementFile {
    private static let format = "s400-measurements/1"
    private static let timezone = "+09:00"
    private static let secondsFromGMT = 9 * 3600
    private static let rawFields = [
        "idx", "miid", "duid", "userType", "weight", "heartRate", "status", "time",
        "bfp", "slm", "bwp", "bmc", "vfl", "pp", "smm", "bmi", "swt", "mc", "wc", "fc",
        "whr", "bmr", "bt", "ma", "sbc", "slp", "bmcp", "bfm", "ffm", "bwm", "pm",
        "bodyRes", "bodyRes2",
    ]

    public enum ReadError: LocalizedError {
        case unknownFormat
        case badRecord

        public var errorDescription: String? {
            switch self {
            case .unknownFormat: "This isn't an S400 measurements file."
            case .badRecord: "This file contains a record in an unexpected format."
            }
        }
    }

    private struct Document: Codable {
        let format: String
        let timezone: String?
        let raw_fields: [String]?
        let measurements: [Entry]
    }

    private struct Entry: Codable {
        let time: String?
        let unix_time: Int?
        let source: String
        let kind: String?
        let profile_matched: Bool?
        let values: [String: Double?]?
        let raw: [Int]
    }

    public static func decode(_ data: Data) throws -> [WeighIn] {
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw ReadError.unknownFormat
        }
        guard document.format == format else { throw ReadError.unknownFormat }
        return try document.measurements.map {
            guard let weighIn = WeighIn(raw: $0.raw, source: $0.source) else { throw ReadError.badRecord }
            return weighIn
        }
    }

    public static func encode(_ weighIns: [WeighIn]) throws -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: secondsFromGMT)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"

        let entries = weighIns.map { item in
            Entry(
                time: formatter.string(from: item.date) + timezone,
                unix_time: item.unixTime,
                source: item.source,
                kind: item.kind.rawValue,
                profile_matched: item.profileMatched,
                values: Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0.rawValue, item.value($0)) }),
                raw: item.raw
            )
        }
        let document = Document(format: format, timezone: timezone, raw_fields: rawFields, measurements: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }
}
