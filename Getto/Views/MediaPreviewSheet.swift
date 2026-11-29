import SwiftUI

/// Pratinjau video — dipakai ulang oleh `AddDownloadSheet` (dulu view ini
/// merupakan duplikat mati yang tidak pernah di-instantiate).
struct MediaPreviewSheet: View {
    let info: MediaInfo

    var body: some View {
        HStack(spacing: 12) {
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
            .frame(width: 168, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(info.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                if let channel = info.channel {
                    Text(channel).font(.system(size: 12.5)).foregroundColor(.secondary).lineLimit(1)
                }
                Text(info.durationString)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(10)
        .glassCard(radius: 14)
    }
}
