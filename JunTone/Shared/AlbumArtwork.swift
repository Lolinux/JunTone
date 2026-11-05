import AppKit
import SwiftUI

struct AlbumArtwork: View {
    let data: Data?
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.4)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(image == nil ? "暂无专辑封面" : "专辑封面")
        .onChange(of: data, initial: true) { image = data.flatMap { NSImage(data: $0) } }
    }
}
