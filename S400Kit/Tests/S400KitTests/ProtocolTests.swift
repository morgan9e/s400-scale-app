import Foundation
import Testing
@testable import S400Kit

let projectRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func hex(_ text: String) -> Data {
    let bytes = Array(text.utf8)
    return Data(stride(from: 0, to: bytes.count, by: 2).map {
        UInt8(String(decoding: bytes[$0..<($0 + 2)], as: UTF8.self), radix: 16)!
    })
}

@Suite struct Messages {
    @Test func request() {
        #expect(ScaleSession.requestOfflineData == hex("05090100010400011000"))
    }

    @Test func header() {
        #expect(Framing.header(type: 0, frameCount: 2) == hex("000000000200"))
    }

    @Test func countEvent() {
        #expect(OfflineEvent.parse(hex("1020000007090200010300011023")) == .count(35))
    }

    @Test func recordEvent() {
        let text = Array("1,2_3,4".utf8)
        let body: [UInt8] = [0x07, 9, 1, 0, 1, 1, 0, UInt8(text.count), 0xA0] + text + [0xFF]
        #expect(OfflineEvent.parse(Data([0, 0x20, 1, 0] + body)) == .records(["1,2", "3,4"]))
    }

    @Test func ignoresOthers() {
        #expect(OfflineEvent.parse(hex("07200100060000")) == nil)
    }

    @Test func recordKinds() throws {
        var raw = [Int](repeating: 0, count: 33)
        raw[1] = 5; raw[4] = 742; raw[7] = 1_793_752_118
        var item = try #require(WeighIn(raw: raw, source: "scale"))
        #expect(item.kind == .weightOnly)
        #expect(item.weightKg == 74.2)
        #expect(item.value(.fatPercent) == nil)

        raw[31] = 4646
        item = try #require(WeighIn(raw: raw, source: "scale"))
        #expect(item.kind == .impedanceOnly)

        raw[8] = 226; raw[17] = -39
        item = try #require(WeighIn(raw: raw, source: "scale"))
        #expect(item.kind == .full)
        #expect(item.value(.muscleControl) == -3.9)
        #expect(WeighIn(recordText: "1,2,3", source: "scale") == nil)
    }
}

@Suite struct FullExchange {
    private let records = (0..<12).map { index -> String in
        var raw = [Int](repeating: 0, count: 33)
        raw[0] = index; raw[1] = 5; raw[4] = 740 + index; raw[7] = 1_790_000_000 + index
        return raw.map(String.init).joined(separator: ",")
    }

    @Test func readsAll() async throws {
        let scale = FakeScale(recordTexts: records)
        let session = ScaleSession(transport: scale, token: FakeScale.testToken)
        let fetched = try await session.fetchRecords()
        #expect(fetched.count == 12)
        #expect(Set(fetched.map(\.unixTime)) == Set((0..<12).map { 1_790_000_000 + $0 }))
        #expect(fetched.allSatisfy { $0.source == "scale" })
    }

    @Test func onlyReadRequest() async throws {
        let scale = FakeScale(recordTexts: records)
        _ = try await ScaleSession(transport: scale, token: FakeScale.testToken).fetchRecords()
        #expect(scale.receivedRequests == [hex("0a200100") + ScaleSession.requestOfflineData])
    }

    @Test func noRecords() async throws {
        let scale = FakeScale(recordTexts: [])
        #expect(try await ScaleSession(transport: scale, token: FakeScale.testToken).fetchRecords().isEmpty)
    }

    @Test func wrongToken() async throws {
        let scale = FakeScale(recordTexts: records)
        let session = ScaleSession(transport: scale, token: Data(repeating: 1, count: 12))
        await #expect(throws: ScaleError.tokenMismatch) { try await session.fetchRecords() }
        #expect(scale.receivedRequests.isEmpty)
    }

    @Test func missingRecord() async throws {
        let scale = FakeScale(recordTexts: records, fault: .dropRecord)
        let session = ScaleSession(transport: scale, token: FakeScale.testToken)
        await #expect(throws: ScaleError.incomplete(reported: 12, received: 11)) { try await session.fetchRecords() }
    }

    @Test func corruptMessage() async throws {
        let scale = FakeScale(recordTexts: records, fault: .corruptEvent)
        let session = ScaleSession(transport: scale, token: FakeScale.testToken)
        await #expect(throws: ScaleError.self) { try await session.fetchRecords() }
    }
}

@Suite struct Storage {
    private static let measurements = projectRoot.appendingPathComponent("data/measurements.json")
    private static let hasRealData = FileManager.default.fileExists(atPath: measurements.path)

    private func item(_ index: Int, time: Int, source: String = "scale") -> WeighIn {
        var raw = [Int](repeating: 0, count: 33)
        raw[0] = index; raw[4] = 700; raw[7] = time
        return WeighIn(raw: raw, source: source)!
    }

    @Test func merge() {
        let known = [item(1, time: 200, source: "cloud")]
        let (merged, added) = mergeWeighIns(known: known, incoming: [item(9, time: 200), item(2, time: 100)])
        #expect(added == 1)
        #expect(merged.map(\.unixTime) == [100, 200])
        #expect(merged[1].source == "cloud")
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: MeasurementFile.ReadError.self) { try MeasurementFile.decode(Data("{}".utf8)) }
        #expect(throws: MeasurementFile.ReadError.self) {
            try MeasurementFile.decode(Data(#"{"format":"other","measurements":[]}"#.utf8))
        }
        #expect(throws: MeasurementFile.ReadError.self) {
            try MeasurementFile.decode(Data(#"{"format":"s400-measurements/1","measurements":[{"source":"scale","raw":[1]}]}"#.utf8))
        }
    }

    @Test func manualRecord() throws {
        let date = Date(timeIntervalSince1970: 1_793_752_118)
        let item = try #require(WeighIn(
            manualAt: date,
            values: [.weight: 74.2, .fatPercent: 22.6, .bmr: 1610],
            owner: [5, 1, 1]
        ))
        #expect(item.isManual)
        #expect(item.raw.count == 33)
        #expect(item.unixTime == 1_793_752_118)
        #expect(item.profileMatched)
        #expect(item.kind == .full)
        #expect(item.weightKg == 74.2)
        #expect(item.value(.fatPercent) == 22.6)
        #expect(item.value(.bmr) == 1610)
        #expect(item.value(.muscleMass) == nil)

        let weightOnly = try #require(WeighIn(manualAt: date, values: [.weight: 74.2]))
        #expect(weightOnly.kind == .weightOnly)
    }

    @Test func manualNeedsWeight() {
        let date = Date.now
        #expect(WeighIn(manualAt: date, values: [.fatPercent: 22.6]) == nil)
        #expect(WeighIn(manualAt: date, values: [.weight: 0]) == nil)
        #expect(WeighIn(manualAt: date, values: [.weight: 74, .fatPercent: -1]) == nil)
    }

    @Test func manualRoundTrip() throws {
        let item = try #require(WeighIn(manualAt: Date(timeIntervalSince1970: 1_793_752_118), values: [.weight: 74.2]))
        let reread = try MeasurementFile.decode(MeasurementFile.encode([item]))
        #expect(reread == [item])
    }

    @Test(.enabled(if: hasRealData, "needs data/measurements.json"))
    func realHistoryRoundTrip() throws {
        let original = try Data(contentsOf: Self.measurements)
        let weighIns = try MeasurementFile.decode(original)
        #expect(weighIns.count == 360)
        #expect(weighIns.filter { $0.kind == .full }.count == 117)
        #expect(weighIns.filter { !$0.profileMatched }.count == 6)
        #expect(weighIns.filter { $0.source == "manual" }.count == 10)

        let rewritten = try MeasurementFile.encode(weighIns)
        let before = try JSONSerialization.jsonObject(with: original) as! NSDictionary
        let after = try JSONSerialization.jsonObject(with: rewritten) as! NSDictionary
        #expect(before == after)

        let (merged, added) = mergeWeighIns(known: weighIns, incoming: weighIns)
        #expect(added == 0)
        #expect(merged.count == 360)
    }
}
