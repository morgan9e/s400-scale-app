import Foundation
import Testing
@testable import S400Kit

@Suite struct MeasurementExport {
    private static let tokyo = TimeZone(secondsFromGMT: 9 * 3600)!
    private static let measurementsCSV = projectRoot.appendingPathComponent("data/measurements.csv")
    private static let hasRealData = FileManager.default.fileExists(atPath: measurementsCSV.path)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.tokyo
        return calendar
    }

    private func day(_ value: Int, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: value, hour: hour, minute: minute, second: second))!
    }

    private func record(at date: Date, weight: Int = 742, fat: Int = 0, bmr: Int = 0, muscleControl: Int = 0) -> WeighIn {
        var raw = [Int](repeating: 0, count: WeighIn.fieldCount)
        raw[1] = 5
        raw[4] = weight
        raw[7] = Int(date.timeIntervalSince1970)
        raw[8] = fat
        raw[17] = muscleControl
        raw[21] = bmr
        return WeighIn(raw: raw, source: "scale")!
    }

    @Test func wholeDays() {
        let before = record(at: day(1, hour: 23, minute: 59, second: 59))
        let firstMoment = record(at: day(2, hour: 0))
        let lastMoment = record(at: day(4, hour: 23, minute: 59, second: 59))
        let after = record(at: day(5, hour: 0))
        let result = weighIns(
            [before, firstMoment, lastMoment, after],
            from: day(2, hour: 18), through: day(4, hour: 1), calendar: calendar
        )
        #expect(result == [firstMoment, lastMoment])
    }

    @Test func singleDay() {
        let item = record(at: day(3))
        #expect(weighIns([item], from: day(3), through: day(3), calendar: calendar) == [item])
    }

    @Test func csvFields() {
        let item = record(at: day(4, hour: 9, minute: 28, second: 38), fat: 226, bmr: 1610)
        let csv = MeasurementCSV.encode([item], metrics: [.fatPercent, .bmr, .weight], timeZone: Self.tokyo)
        #expect(String(decoding: csv, as: UTF8.self) == """
        time,fat_pct,bmr_kcal,weight_kg
        2026-11-04T09:28:38+09:00,22.6,1610,74.2

        """)
    }

    @Test func csvEmptyAndNegative() {
        let item = record(at: day(4), muscleControl: -39)
        let csv = MeasurementCSV.encode([item], metrics: [.fatPercent, .muscleControl], timeZone: Self.tokyo)
        let row = String(decoding: csv, as: UTF8.self).split(separator: "\n")[1]
        #expect(row.hasSuffix(",,-3.9"))
    }

    @Test func csvHeaderOnly() {
        let csv = MeasurementCSV.encode([], metrics: [.weight], timeZone: Self.tokyo)
        #expect(String(decoding: csv, as: UTF8.self) == "time,weight_kg\n")
    }

    @Test(.enabled(if: hasRealData, "needs data/measurements.csv"))
    func matchesPython() throws {
        let text = try String(contentsOf: Self.measurementsCSV, encoding: .utf8)
        let rows = text.split(whereSeparator: \.isNewline).map { line -> [String] in
            let parts = line.components(separatedBy: ",\"")
            return parts[0].components(separatedBy: ",") + (parts.count > 1 ? [String(parts[1].dropLast())] : [])
        }
        let header = rows[0]
        let rawColumn = try #require(header.firstIndex(of: "raw"))
        var compared = 0
        for row in rows.dropFirst() {
            let raw = row[rawColumn].split(separator: ",").compactMap { Int($0) }
            let item = try #require(WeighIn(raw: raw, source: "scale"))
            let csv = MeasurementCSV.encode([item], metrics: Metric.allCases, timeZone: Self.tokyo)
            let values = String(decoding: csv, as: UTF8.self).split(separator: "\n")[1].components(separatedBy: ",")
            for (index, metric) in Metric.allCases.enumerated() {
                let column = try #require(header.firstIndex(of: metric.rawValue))
                #expect(values[index + 1] == row[column], "\(metric.rawValue) at \(row[0])")
                compared += 1
            }
        }
        #expect(compared == (rows.count - 1) * Metric.allCases.count)
    }
}
