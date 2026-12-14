import S400Kit
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 60

    private static let compositionMetrics: [Metric] = [
        .fatPercent, .muscleMass, .waterPercent, .bmi, .visceralFat, .bodyScore,
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SyncFailureRow()
                    if let latest = model.latest {
                        hero(latest)
                        TrendCard()
                        if let full = model.latestFull {
                            composition(full)
                        }
                    } else {
                        emptyState
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.sync() }
                    } label: {
                        Label("Read scale", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isSyncing || !model.hasToken)
                }
            }
            .refreshable { await Task { await model.sync() }.value }
        }
    }

    private func hero(_ latest: WeighIn) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(latest.weightKg?.formatted(.number.precision(.fractionLength(1))) ?? "–")
                    .font(.system(size: heroSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("kg")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)
            HStack(spacing: 6) {
                Text(latest.date, format: .dateTime.weekday(.wide).month().day().hour().minute())
                Spacer(minLength: 8)
                SyncStatusBadge()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if let change = weightChange {
                Label(change.text, systemImage: change.symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var weightChange: (text: String, symbol: String)? {
        guard let latest = model.latest, let weight = latest.weightKg,
              let previous = model.weighIns.last(where: {
                  latest.unixTime - $0.unixTime > sessionGapSeconds && $0.weightKg != nil
              }), let earlier = previous.weightKg else { return nil }
        let change = weight - earlier
        let size = abs(change).formatted(.number.precision(.fractionLength(1)))
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .numeric
        let when = formatter.localizedString(for: previous.date, relativeTo: .now)
        let symbol = abs(change) < 0.05 ? "equal" : change < 0 ? "arrow.down" : "arrow.up"
        return ("\(size) kg since \(when)", symbol)
    }

    private func composition(_ full: WeighIn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                MeasurementDetailView(weighIn: full)
            } label: {
                HStack {
                    Text("Latest full measurement").font(.headline)
                    Spacer()
                    Text(full.date, format: .dateTime.month().day())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(Self.compositionMetrics) { metric in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(metric.label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(full.value(metric).map(metric.formatted) ?? "–")
                            .font(.title3.weight(.medium))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.fill.quinary, in: .rect(cornerRadius: 12))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No weigh-ins yet", systemImage: "scalemass")
        } description: {
            Text(model.hasToken
                 ? "Step on the scale, then read it."
                 : "Add the token in Settings.")
        }
    }
}

private struct SyncStatusBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.status {
            case .idle, .failed:
                EmptyView()
            case .working(let progress):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(Self.describe(progress))
                }
            case .finished(let added):
                Label(added == 0 ? "Updated" : "\(added) new", systemImage: "checkmark.circle")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private static func describe(_ progress: FetchProgress) -> String {
        switch progress {
        case .searching: "Searching"
        case .connecting: "Connecting"
        case .loggingIn: "Logging in"
        case .reading(let received, let total?): "\(received)/\(total)"
        case .reading: "Reading"
        }
    }
}

private struct SyncFailureRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .failed(let message) = model.status {
            Label {
                Text(message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.subheadline)
        }
    }
}
