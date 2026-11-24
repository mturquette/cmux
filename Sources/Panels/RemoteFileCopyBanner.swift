import SwiftUI

/// The line above a remote copy in the Markdown viewer: where the copy came from,
/// when it was fetched, and a Refresh button that fetches it again. After an edit
/// attempt it also says where to edit the file.
struct RemoteFileCopyBanner: View {
    let origin: RemoteFileCopyOrigin
    let showsEditNotice: Bool
    let foregroundColor: NSColor

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "network")
                    .foregroundColor(.secondary)
                Text(origin.bannerText())
                    .cmuxFont(size: 12)
                    .foregroundColor(Color(nsColor: foregroundColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button {
                    origin.refresh()
                } label: {
                    Label(
                        String(localized: "filePreview.refresh", defaultValue: "Refresh"),
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            if showsEditNotice {
                Text(RemoteFileCopyOrigin.editNotice(hostName: origin.hostName))
                    .cmuxFont(size: 12, weight: .medium)
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
