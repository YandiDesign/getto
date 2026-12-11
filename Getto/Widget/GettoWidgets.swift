import SwiftUI
import WidgetKit

struct GettoEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedInbox.Snapshot
}

struct GettoProvider: TimelineProvider {
    func placeholder(in context: Context) -> GettoEntry {
        GettoEntry(date: Date(), snapshot: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (GettoEntry) -> Void) {
        completion(GettoEntry(date: Date(), snapshot: SharedInbox.readSnapshot() ?? .empty))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GettoEntry>) -> Void) {
        let entry = GettoEntry(date: Date(), snapshot: SharedInbox.readSnapshot() ?? .empty)
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60))))
    }
}

struct GettoWidgetView: View {
    let entry: GettoEntry

    private var snapshot: SharedInbox.Snapshot { entry.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.blue)
                Text("Getto")
                    .font(.headline)
            }
            Text("\(snapshot.active)")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text("aktif · \(snapshot.queued) antre")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(formatBytes(snapshot.speed) + "/s")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text("\(snapshot.completed) di riwayat")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func formatBytes(_ n: Int64) -> String {
        guard n > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB"]
        var value = Double(n)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: unit == 0 ? "%.0f %@" : "%.1f %@", value, units[unit])
    }
}

struct GettoStatusWidget: Widget {
    let kind = "GettoStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GettoProvider()) { entry in
            GettoWidgetView(entry: entry)
        }
        .configurationDisplayName("Status Getto")
        .description("Unduhan aktif, antrean, dan kecepatan.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct GettoWidgets: WidgetBundle {
    var body: some Widget {
        GettoStatusWidget()
    }
}
