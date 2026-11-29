import SwiftUI

/// Pratinjau video — dipakai ulang oleh `AddDownloadSheet`.
/// Lebar mengikuti sheet (tidak fixed), tinggi/thumbnail mengikuti skala UI.
struct MediaPreviewSheet: View {
    let info: MediaInfo

    private var scale: CGFloat {
        let raw = UserDefaults.standard.object(forKey: "getto.uiScale") as? Double ?? 1.0
        return CGFloat(min(2.0, max(0.75, raw)))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: URL(string: info.thumbnailURL ?? "")) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.secondary.opacity(0.15))
                    Image(systemName: "photo")
                        .font(.title)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: (168 * scale).rounded(.toNearestOrAwayFromZero),
                   height: (96 * scale).rounded(.toNearestOrAwayFromZero))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(info.title)
                    .font(gettoFont(16, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                if let channel = info.channel {
                    Text(channel)
                        .font(gettoFont(12))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Text(info.durationString)
                    .font(gettoFont(12))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 14)
    }
}
