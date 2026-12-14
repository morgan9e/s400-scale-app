import S400Kit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isEditingToken = false
    @State private var isImporting = false
    @State private var isExporting = false
    @State private var importResult: String?

    var body: some View {
        NavigationStack {
            Form {
                scaleSection
                historySection
                healthSection
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $isEditingToken) {
                TokenSheet()
            }
            .sheet(isPresented: $isExporting) {
                ExportView(history: model.weighIns)
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { result in
                importResult = runImport(result)
            }
        }
    }

    private var scaleSection: some View {
        Section("Scale") {
            Button {
                isEditingToken = true
            } label: {
                LabeledContent("Token", value: model.hasToken ? "Saved" : "Not set")
            }
            .tint(.primary)
            if model.hasRememberedScale {
                Button("Forget Scale") { model.forgetScale() }
            }
        }
    }

    private var historySection: some View {
        Section {
            LabeledContent("Weigh-ins", value: model.weighIns.count.formatted())
            Button("Import") { isImporting = true }
            if !model.weighIns.isEmpty {
                Button("Export") { isExporting = true }
            }
        } header: {
            Text("History")
        } footer: {
            if let message = importResult ?? model.storageNote { Text(message) }
        }
    }

    private var healthSection: some View {
        Section {
            Toggle("Apple Health", isOn: Binding {
                model.healthEnabled
            } set: { enabled in
                Task { await model.setHealthEnabled(enabled) }
            })
            if model.healthEnabled {
                let progress = model.healthProgress
                LabeledContent("Saved", value: "\(progress.saved.formatted()) of \(progress.total.formatted())")
            }
        } footer: {
            if let note = model.healthNote { Text(note) }
        }
    }

    private func runImport(_ result: Result<URL, Error>) -> String {
        do {
            let added = try model.importFile(at: result.get())
            return "\(added) added"
        } catch {
            return error.localizedDescription
        }
    }
}

private struct TokenSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Token", text: $text)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    if let problem { Text(problem) }
                }
            }
            .navigationTitle("Token")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(AppModel.parseToken(text) == nil)
                }
            }
        }
    }

    private func save() {
        do {
            try model.saveToken(text)
            dismiss()
            Task { await model.sync() }
        } catch {
            problem = error.localizedDescription
        }
    }
}
