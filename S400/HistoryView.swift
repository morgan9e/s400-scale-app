import S400Kit
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var problem: String?

    private struct Month: Identifiable {
        let start: Date
        let items: [WeighIn]
        var id: Date { start }
    }

    private var months: [Month] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: model.weighIns) {
            calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date
        }
        return grouped
            .map { Month(start: $0.key, items: $0.value.reversed()) }
            .sorted { $0.start > $1.start }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.weighIns.isEmpty {
                    ContentUnavailableView("No weigh-ins yet", systemImage: "list.bullet")
                } else {
                    List(months) { month in
                        Section {
                            ForEach(month.items) { item in
                                NavigationLink {
                                    MeasurementDetailView(weighIn: item)
                                } label: {
                                    HistoryRow(weighIn: item)
                                }
                                .swipeActions(allowsFullSwipe: false) {
                                    if item.isManual {
                                        Button("Delete", role: .destructive) { delete(item) }
                                    }
                                }
                            }
                        } header: {
                            Text(month.start, format: .dateTime.year().month(.wide))
                        }
                    }
                }
            }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { isAdding = true } label: {
                        Label("Add Measurement", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAdding) { ManualEntryView() }
            .alert("Couldn't delete", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func delete(_ item: WeighIn) {
        do {
            try model.deleteManual(item)
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct HistoryRow: View {
    let weighIn: WeighIn

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(weighIn.weightKg.map(Metric.weight.formatted) ?? "–")
                    .font(.body.weight(.medium))
                    .monospacedDigit()
                Text(weighIn.date, format: .dateTime.weekday().day().hour().minute())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        switch weighIn.kind {
        case .full: "Fat \(weighIn.value(.fatPercent).map(Metric.fatPercent.formatted) ?? "–")"
        case .weightOnly: weighIn.isManual ? "Manually entered" : "Weight only"
        case .impedanceOnly: "No body values"
        }
    }
}

struct MeasurementDetailView: View {
    let weighIn: WeighIn

    private static let sections: [(title: String, metrics: [Metric])] = [
        ("Summary", [.weight, .bmi, .bodyScore, .metabolicAge, .bmr, .heartRate]),
        ("Composition", [
            .fatPercent, .fatMass, .muscleMass, .musclePercent, .skeletalMuscle, .waterPercent, .waterMass,
            .proteinPercent, .proteinMass, .boneMass, .bonePercent, .fatFree, .visceralFat, .waistHip,
        ]),
        ("Targets", [.standardWeight, .weightControl, .fatControl, .muscleControl]),
        ("Measured", [.impedance, .impedance2, .bodyType]),
    ]

    private var isFromS400: Bool { weighIn.source == "cloud" || weighIn.source == "scale" }

    private var sourceName: String {
        switch weighIn.source {
        case "cloud": "Mi Home history"
        case "scale": "Read from scale"
        case WeighIn.manualSource: "Manually entered"
        default: weighIn.source
        }
    }

    var body: some View {
        Form {
            ForEach(Self.sections, id: \.title) { section in
                let present = section.metrics.filter { weighIn.value($0) != nil }
                if !present.isEmpty {
                    Section(section.title) {
                        ForEach(present) { metric in
                            LabeledContent(metric.label, value: metric.formatted(weighIn.value(metric)!))
                                .monospacedDigit()
                        }
                    }
                }
            }
            Section("Record") {
                LabeledContent("Source", value: sourceName)
                if isFromS400 {
                    LabeledContent("Matched to profile", value: weighIn.profileMatched ? "Yes" : "No")
                }
            }
        }
        .navigationTitle(Text(weighIn.date, format: .dateTime.month().day().hour().minute()))
        .navigationBarTitleDisplayMode(.inline)
    }
}
