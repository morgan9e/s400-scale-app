import Foundation
import Testing
@testable import S400Kit

@Suite struct HealthReadings {
    private static let start = 1_793_752_118

    private func record(
        index: Int = 1, at time: Int = start, weight: Int = 742, fat: Int = 0, fatFree: Int = 0, bmi: Int = 0
    ) -> WeighIn {
        var raw = [Int](repeating: 0, count: WeighIn.fieldCount)
        raw[0] = index
        raw[1] = 5
        raw[4] = weight
        raw[7] = time
        raw[8] = fat
        raw[15] = bmi
        raw[28] = fatFree
        return WeighIn(raw: raw, source: "scale")!
    }

    @Test func fullRecord() {
        let readings = record(fat: 226, fatFree: 574, bmi: 257).healthReadings
        #expect(readings.map(\.kind) == [.bodyMass, .bodyFat, .leanMass, .bmi])
        #expect(readings.map(\.value) == [74.2, 0.226, 57.4, 25.7])
    }

    @Test func weightOnly() {
        #expect(record().healthReadings.map(\.kind) == [.bodyMass])
    }

    @Test func identifierIgnoresIndex() {
        let original = record(index: 1)
        #expect(original.healthReadings == record(index: 9).healthReadings)
        #expect(original.healthKey != record(weight: 743).healthKey)
    }

    @Test func identifierPerKind() {
        let identifiers = record(fat: 226, fatFree: 574, bmi: 257).healthReadings.map(\.syncIdentifier)
        #expect(Set(identifiers).count == 4)
    }

    @Test func sessionKeepsFull() {
        let weightOnly = record(at: Self.start)
        let full = record(at: Self.start + 19, fat: 226)
        let laterWeightOnly = record(at: Self.start + 40)
        #expect(weighInsForHealth([weightOnly, full, laterWeightOnly]) == [full])
    }

    @Test func sessionKeepsLatest() {
        let first = record(at: Self.start)
        let second = record(at: Self.start + 60, weight: 744)
        #expect(weighInsForHealth([first, second]) == [second])
    }

    @Test func sessionKeepsLatestFull() {
        let first = record(at: Self.start, fat: 226)
        let second = record(at: Self.start + 60, fat: 225)
        #expect(weighInsForHealth([first, second]) == [second])
    }

    @Test func sessionGap() {
        let first = record(at: Self.start)
        let exactlyFive = record(at: Self.start + 300, weight: 744)
        let later = record(at: Self.start + 601, weight: 745)
        #expect(weighInsForHealth([first, exactlyFive, later]) == [exactlyFive, later])
    }

    @Test func empty() {
        #expect(weighInsForHealth([]).isEmpty)
    }
}
