import Foundation

public func weighIns(
    _ all: [WeighIn],
    from first: Date,
    through last: Date,
    calendar: Calendar = .current
) -> [WeighIn] {
    let start = calendar.startOfDay(for: first)
    guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) else { return [] }
    return all.filter { $0.date >= start && $0.date < end }
}

public enum MeasurementCSV {
    public static func encode(_ weighIns: [WeighIn], metrics: [Metric], timeZone: TimeZone = .current) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"

        var lines = [(["time"] + metrics.map(\.rawValue)).joined(separator: ",")]
        for item in weighIns {
            let values = metrics.map { metric in item.value(metric).map { text($0, metric) } ?? "" }
            lines.append(([formatter.string(from: item.date)] + values).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func text(_ value: Double, _ metric: Metric) -> String {
        metric.divisor == 1 ? String(Int(value)) : String(value)
    }
}
