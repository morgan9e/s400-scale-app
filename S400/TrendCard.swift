import Charts
import S400Kit
import SwiftUI

struct TrendCard: View {
    private enum Range: String, CaseIterable, Identifiable {
        case month = "1M", quarter = "3M", all = "All"

        var id: String { rawValue }

        var days: Int? {
            switch self {
            case .month: 30
            case .quarter: 91
            case .all: nil
            }
        }
    }

    private struct Point: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    private static let metrics: [Metric] = [.weight, .fatPercent, .muscleMass]

    @Environment(AppModel.self) private var model
    @State private var metric = Metric.weight
    @State private var range = Range.quarter
    @State private var touchedDate: Date?

    private var points: [Point] {
        let cutoff = range.days.map { Date.now.addingTimeInterval(-Double($0) * 86_400) } ?? .distantPast
        return model.weighIns.compactMap { item in
            guard item.date >= cutoff, let value = item.value(metric) else { return nil }
            return Point(date: item.date, value: value)
        }
    }

    var body: some View {
        let points = points
        let touched = touchedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let highlighted = touched ?? points.last

        VStack(alignment: .leading, spacing: 12) {
            Picker("Metric", selection: $metric) {
                ForEach(Self.metrics) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            readout(highlighted)

            if points.isEmpty {
                Text("Nothing in this range.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                chart(points, touched: touched, highlighted: highlighted)
            }

            Picker("Range", selection: $range) {
                ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(14)
        .background(.fill.quinary, in: .rect(cornerRadius: 16))
    }

    private func readout(_ point: Point?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(point.map { metric.formatted($0.value) } ?? "–")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Spacer()
            if let point {
                Text(point.date, format: .dateTime.year().month().day())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func chart(_ points: [Point], touched: Point?, highlighted: Point?) -> some View {
        Chart {
            ForEach(points) { point in
                LineMark(x: .value("Date", point.date), y: .value(metric.label, point.value))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Color.accentColor)
            }
            if let touched {
                RuleMark(x: .value("Selected", touched.date))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(.secondary)
            }
            if let highlighted {
                PointMark(x: .value("Date", highlighted.date), y: .value(metric.label, highlighted.value))
                    .symbolSize(110)
                    .foregroundStyle(Color(.systemBackground))
                PointMark(x: .value("Date", highlighted.date), y: .value(metric.label, highlighted.value))
                    .symbolSize(55)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $touchedDate)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel()
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) {
                AxisValueLabel(format: axisFormat(points))
            }
        }
        .frame(height: 220)
    }

    private func axisFormat(_ points: [Point]) -> Date.FormatStyle {
        guard let first = points.first?.date, let last = points.last?.date,
              last.timeIntervalSince(first) > 400 * 86_400 else {
            return .dateTime.month().day()
        }
        return .dateTime.year()
    }
}
