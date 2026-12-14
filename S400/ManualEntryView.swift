import S400Kit
import SwiftUI

struct ManualEntryView: View {
    private static let optionalMetrics: [Metric] = [
        .fatPercent, .muscleMass, .skeletalMuscle, .waterPercent, .bmi, .visceralFat, .bmr,
    ]

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date.now
    @State private var entries: [Metric: String] = [:]
    @State private var problem: String?
    @FocusState private var focused: Metric?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Date", selection: $date, in: ...Date.now)
                    row(.weight)
                } footer: {
                    if let problem { Text(problem) }
                }
                Section("Optional") {
                    ForEach(Self.optionalMetrics) { row($0) }
                }
            }
            .navigationTitle("Add Measurement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(parsedValues == nil)
                }
            }
            .onAppear { focused = .weight }
        }
    }

    private func row(_ metric: Metric) -> some View {
        LabeledContent(metric.label) {
            HStack(spacing: 4) {
                TextField("–", text: binding(metric))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focused, equals: metric)
                    .monospacedDigit()
                if !metric.unit.isEmpty {
                    Text(metric.unit).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func binding(_ metric: Metric) -> Binding<String> {
        Binding { entries[metric, default: ""] } set: { entries[metric] = $0 }
    }

    private var parsedValues: [Metric: Double]? {
        var values: [Metric: Double] = [:]
        for (metric, text) in entries where !text.isEmpty {
            guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value > 0 else { return nil }
            values[metric] = value
        }
        return values[.weight] == nil ? nil : values
    }

    private func save() {
        guard let values = parsedValues else { return }
        do {
            try model.addManual(at: date, values: values)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
