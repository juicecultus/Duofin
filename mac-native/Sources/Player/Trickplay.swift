import AppKit
import JellyfinAPI
import SwiftUI

/// Loads the server's scrubbing-preview thumbnails ("trickplay") for one video.
/// Thumbnails arrive as sheets of tiles; each sheet is fetched once and cropped.
@MainActor
final class Trickplay {

    private let library: Library
    private let itemID: String
    private let sourceID: String?
    private let width: Int
    private let info: TrickplayInfoDto
    private var sheets: [Int: CGImage] = [:]
    private var loading: [Int: Task<CGImage?, Never>] = [:]

    /// Seconds between thumbnails.
    var interval: Double { Double(info.interval ?? 10000) / 1000 }
    var aspectRatio: CGFloat {
        guard let w = info.width, let h = info.height, h > 0 else { return 16.0 / 9.0 }
        return CGFloat(w) / CGFloat(h)
    }

    init?(item: BaseItemDto, library: Library) {
        guard let id = item.id, let manifest = item.trickplay, !manifest.isEmpty else { return nil }
        let source = item.mediaSources?.first?.id
        guard let widths = (source.flatMap { manifest[$0] }) ?? manifest.values.first, !widths.isEmpty else { return nil }

        // The smallest width that still looks sharp in the preview bubble.
        let available = widths.keys.compactMap(Int.init).sorted()
        guard let chosen = available.first(where: { $0 >= 300 }) ?? available.last, let info = widths[String(chosen)],
              (info.tileWidth ?? 0) > 0, (info.tileHeight ?? 0) > 0, (info.interval ?? 0) > 0 else { return nil }

        self.library = library
        itemID = id
        sourceID = source
        width = chosen
        self.info = info
    }

    func image(at position: Duration) async -> NSImage? {
        let columns = info.tileWidth ?? 1, rows = info.tileHeight ?? 1
        let perSheet = columns * rows
        let count = max(1, info.thumbnailCount ?? Int.max)
        let index = min(count - 1, max(0, Int(position.seconds / interval)))
        let local = index % perSheet

        guard let sheet = await sheet(index / perSheet) else { return nil }
        let tileWidth = sheet.width / columns, tileHeight = sheet.height / rows
        let rect = CGRect(x: (local % columns) * tileWidth, y: (local / columns) * tileHeight, width: tileWidth, height: tileHeight)
        guard let tile = sheet.cropping(to: rect) else { return nil }
        return NSImage(cgImage: tile, size: NSSize(width: tileWidth, height: tileHeight))
    }

    private func sheet(_ number: Int) async -> CGImage? {
        if let cached = sheets[number] { return cached }
        if let running = loading[number] { return await running.value }

        let request = Paths.getTrickplayTileImage(itemID: itemID, width: width, index: number, mediaSourceID: sourceID)
        guard let url = library.client.url(with: request, queryAPIKey: true) else { return nil }

        let task = Task<CGImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = NSImage(data: data) else { return nil }
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        loading[number] = task
        let image = await task.value
        loading[number] = nil
        if let image { sheets[number] = image }
        return image
    }
}

/// The floating thumbnail and time shown while hovering or dragging the scrubber.
struct ScrubPreview: View {

    let trickplay: Trickplay?
    let time: Duration
    let chapter: String?

    @State
    private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            if let trickplay {
                ZStack {
                    Rectangle().fill(.black)
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    }
                }
                .frame(width: 220, height: 220 / trickplay.aspectRatio)
                .clipShape(.rect(cornerRadius: 8))
                .task(id: Int(time.seconds / trickplay.interval)) {
                    image = await trickplay.image(at: time)
                }
            }
            if let chapter {
                Text(chapter).font(.caption).lineLimit(1).frame(maxWidth: 210)
            }
            Text(time.clock).font(.callout.weight(.semibold).monospacedDigit())
        }
        .padding(6)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .allowsHitTesting(false)
    }
}
