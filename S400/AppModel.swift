import Foundation
import Observation
import S400Kit

@MainActor
@Observable
final class AppModel {
    enum SyncStatus: Equatable {
        case idle
        case working(FetchProgress)
        case finished(added: Int)
        case failed(String)
    }

    enum TokenError: LocalizedError {
        case missing
        case invalid

        var errorDescription: String? {
            switch self {
            case .missing: "Add the token in Settings."
            case .invalid: "The token is 24 hex characters."
            }
        }
    }

    private static let rememberedScaleKey = "rememberedScale"

    private(set) var weighIns: [WeighIn] = []
    private(set) var status = SyncStatus.idle
    private(set) var hasToken = false
    private(set) var hasRememberedScale = false
    private(set) var storageNote: String?
    private(set) var healthEnabled = false
    private(set) var healthNote: String?

    private static let healthEnabledKey = "healthEnabled"
    private static let healthSavedKey = "healthSaved"
    private static let healthBatchSize = 100

    private var healthSaved: Set<String> = []
    private var isWritingToHealth = false
    private var healthNeedsAnotherPass = false

    let storeURL: URL

    init() {
        let support = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        storeURL = support.appendingPathComponent("measurements.json")
        hasToken = Keychain.readToken() != nil
        hasRememberedScale = UserDefaults.standard.string(forKey: Self.rememberedScaleKey) != nil
        healthEnabled = UserDefaults.standard.bool(forKey: Self.healthEnabledKey)
        healthSaved = Set(UserDefaults.standard.stringArray(forKey: Self.healthSavedKey) ?? [])
        loadStore()
    }

    var latest: WeighIn? { weighIns.last }
    var latestFull: WeighIn? { weighIns.last { $0.kind == .full } }

    var isSyncing: Bool {
        if case .working = status { return true }
        return false
    }

    func syncOnOpen() async {
        Task { await writeToHealth() }
        guard hasToken else { return }
        await sync()
    }

    func sync() async {
        guard !isSyncing else { return }
        status = .working(.searching)
        do {
            let fetched = try await fetchFromScale()
            let (merged, added) = mergeWeighIns(known: weighIns, incoming: fetched)
            try save(merged)
            status = .finished(added: added)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func fetchFromScale() async throws -> [WeighIn] {
        guard let token = Keychain.readToken() else { throw TokenError.missing }
        let report: @Sendable (FetchProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.apply(progress) }
        }
        let defaults = UserDefaults.standard
        let remembered = defaults.string(forKey: Self.rememberedScaleKey).flatMap(UUID.init(uuidString:))

        let link = BluetoothScaleLink()
        do {
            let identifier = try await link.connect(remembered: remembered, progress: report)
            let records = try await ScaleSession(transport: link, token: token).fetchRecords(progress: report)
            await link.disconnect()
            defaults.set(identifier.uuidString, forKey: Self.rememberedScaleKey)
            hasRememberedScale = true
            return records
        } catch {
            await link.disconnect()
            throw error
        }
    }

    private func apply(_ progress: FetchProgress) {
        guard isSyncing else { return }
        status = .working(progress)
    }

    func forgetScale() {
        UserDefaults.standard.removeObject(forKey: Self.rememberedScaleKey)
        hasRememberedScale = false
    }

    func saveToken(_ text: String) throws {
        guard let token = Self.parseToken(text) else { throw TokenError.invalid }
        try Keychain.saveToken(token)
        hasToken = true
    }

    static func parseToken(_ text: String) -> Data? {
        let bytes = Array(text.filter { !$0.isWhitespace }.utf8)
        guard bytes.count == 24 else { return nil }
        var token = Data()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard let byte = UInt8(String(decoding: bytes[index..<(index + 2)], as: UTF8.self), radix: 16) else {
                return nil
            }
            token.append(byte)
        }
        return token
    }

    func importFile(at url: URL) throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let incoming = try MeasurementFile.decode(Data(contentsOf: url))
        let (merged, added) = mergeWeighIns(known: weighIns, incoming: incoming)
        try save(merged)
        return added
    }

    func addManual(at date: Date, values: [Metric: Double]) throws {
        let owner = weighIns.last(where: \.profileMatched).map { Array($0.raw[1...3]) } ?? [0, 0, 0]
        guard let item = WeighIn(manualAt: date, values: values, owner: owner) else {
            throw ManualEntryError.invalid
        }
        try save(mergeWeighIns(known: weighIns, incoming: [item]).merged)
    }

    func deleteManual(_ item: WeighIn) throws {
        guard item.isManual else { return }
        try save(weighIns.filter { $0.id != item.id })
    }

    enum ManualEntryError: LocalizedError {
        case invalid
        var errorDescription: String? { "Enter a weight. Values must be positive." }
    }

    private func save(_ merged: [WeighIn]) throws {
        let data = try MeasurementFile.encode(merged)
        try data.write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        weighIns = merged
        Task { await writeToHealth() }
    }

    var healthProgress: (saved: Int, total: Int) {
        let wanted = weighInsForHealth(weighIns)
        return (wanted.filter { healthSaved.contains($0.healthKey) }.count, wanted.count)
    }

    func setHealthEnabled(_ enabled: Bool) async {
        healthNote = nil
        if enabled {
            do {
                try await HealthWriter.requestAccess()
            } catch {
                healthNote = error.localizedDescription
                return
            }
        } else {
            healthSaved = []
            saveHealthKeys()
        }
        healthEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.healthEnabledKey)
        await writeToHealth()
    }

    private func writeToHealth() async {
        guard healthEnabled else { return }
        guard !isWritingToHealth else {
            healthNeedsAnotherPass = true
            return
        }
        isWritingToHealth = true
        defer { isWritingToHealth = false }
        repeat {
            healthNeedsAnotherPass = false
            await reconcileHealth()
        } while healthNeedsAnotherPass && healthEnabled
    }

    private func reconcileHealth() async {
        let wanted = weighInsForHealth(weighIns)
        let stale = healthSaved.subtracting(wanted.map(\.healthKey))
        let missing = wanted.filter { !healthSaved.contains($0.healthKey) }
        guard !stale.isEmpty || !missing.isEmpty else {
            healthNote = nil
            return
        }

        let isComplete = HealthWriter.hasFullAccess
        do {
            try await HealthWriter.remove(keys: stale)
            if isComplete { healthSaved.subtract(stale) }
            for start in stride(from: 0, to: missing.count, by: Self.healthBatchSize) {
                guard healthEnabled else { return }
                let batch = Array(missing[start..<min(start + Self.healthBatchSize, missing.count)])
                try await HealthWriter.write(batch)
                if isComplete { healthSaved.formUnion(batch.map(\.healthKey)) }
                saveHealthKeys()
            }
            saveHealthKeys()
            healthNote = isComplete
                ? nil
                : "Some measurements aren't allowed. Check S400 in Health under Sharing."
        } catch {
            saveHealthKeys()
            healthNote = "Couldn't update Apple Health: \(error.localizedDescription)"
        }
    }

    private func saveHealthKeys() {
        UserDefaults.standard.set(Array(healthSaved), forKey: Self.healthSavedKey)
    }

    private func loadStore() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        do {
            weighIns = try MeasurementFile.decode(data)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = storeURL.deletingLastPathComponent().appendingPathComponent("unreadable-\(stamp).json")
            try? FileManager.default.moveItem(at: storeURL, to: aside)
            storageNote = "Couldn't read the history. It was moved to \(aside.lastPathComponent)."
        }
    }
}
