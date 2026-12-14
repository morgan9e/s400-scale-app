import S400Kit
import SwiftUI

struct ExportView: View {
    private enum Format: String, CaseIterable, Identifiable {
        case csv = "CSV", json = "JSON"
        var id: String { rawValue }
    }

    private struct Selection: Hashable {
        let format: Format
        let from: Date
        let through: Date
        let fields: Set<Metric>
    }

    private static let fieldsKey = "exportFields"

    let history: [WeighIn]

    @Environment(\.dismiss) private var dismiss
    @State private var format = Format.csv
    @State private var from: Date
    @State private var through: Date
    @State private var fields: Set<Metric>
    @State private var file: URL?
    @State private var problem: String?

    init(history: [WeighIn]) {
        self.history = history
        _from = State(initialValue: history.first?.date ?? .now)
        _through = State(initialValue: history.last?.date ?? .now)
        let saved = UserDefaults.standard.stringArray(forKey: Self.fieldsKey)
        _fields = State(initialValue: saved.map { Set($0.compactMap(Metric.init(rawValue:))) } ?? Set(Metric.allCases))
    }

    private var selected: [WeighIn] {
        weighIns(history, from: from, through: through)
    }

    private var selection: Selection {
        Selection(format: format, from: from, through: through, fields: fields)
    }

    private var canExport: Bool {
        !selected.isEmpty && (format == .json || !fields.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Format", selection: $format) {
                        ForEach(Format.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                Section {
                    DatePicker("From", selection: $from, in: ...through, displayedComponents: .date)
                    DatePicker("To", selection: $through, in: from..., displayedComponents: .date)
                    LabeledContent("Weigh-ins", value: selected.count.formatted())
                } footer: {
                    if let problem { Text(problem) }
                }
                if format == .csv {
                    fieldsSection
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if canExport, let file {
                        ShareLink("Export", item: file)
                    } else {
                        Button("Export") {}.disabled(true)
                    }
                }
            }
            .task(id: selection) { writeFile() }
            .onChange(of: fields) {
                UserDefaults.standard.set(fields.map(\.rawValue), forKey: Self.fieldsKey)
            }
        }
    }

    private var fieldsSection: some View {
        Section {
            ForEach(Metric.allCases) { metric in
                Toggle(isOn: binding(metric)) {
                    HStack {
                        Text(metric.label)
                        if !metric.unit.isEmpty {
                            Text(metric.unit).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Fields")
                Spacer()
                Button(fields.count == Metric.allCases.count ? "None" : "All") {
                    fields = fields.count == Metric.allCases.count ? [] : Set(Metric.allCases)
                }
                .textCase(nil)
            }
        }
    }

    private func binding(_ metric: Metric) -> Binding<Bool> {
        Binding {
            fields.contains(metric)
        } set: { isOn in
            if isOn { fields.insert(metric) } else { fields.remove(metric) }
        }
    }

    private func writeFile() {
        file = nil
        problem = nil
        guard canExport else { return }
        let dates = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
        let name = "measurements-\(from.formatted(dates))-to-\(through.formatted(dates))"
        do {
            let data: Data
            let url: URL
            switch format {
            case .csv:
                let chosen = Metric.allCases.filter(fields.contains)
                data = MeasurementCSV.encode(selected, metrics: chosen)
                url = URL.temporaryDirectory.appendingPathComponent(name + ".csv")
            case .json:
                data = try MeasurementFile.encode(selected)
                url = URL.temporaryDirectory.appendingPathComponent(name + ".json")
            }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            file = url
        } catch {
            problem = error.localizedDescription
        }
    }
}
