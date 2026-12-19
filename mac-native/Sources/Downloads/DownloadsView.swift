import JellyfinAPI
import SwiftUI

/// Saved videos, grouped by series, with their download state.
struct DownloadsView: View {

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player

    private var downloads: DownloadManager { .shared }

    @State
    private var confirmingRemoveAll = false

    private struct Shelf: Identifiable {
        let id: String
        let title: String?
        var records: [DownloadRecord]
    }

    /// Movies first as one untitled group, then one group per series in episode order.
    private var groups: [Shelf] {
        var movies = Shelf(id: "movies", title: nil, records: [])
        var series: [String: Shelf] = [:]
        var order: [String] = []

        for record in downloads.records {
            if record.item.type == .episode, let name = record.item.seriesName {
                let key = record.item.seriesID ?? name
                if series[key] == nil {
                    series[key] = Shelf(id: key, title: name, records: [])
                    order.append(key)
                }
                series[key]?.records.append(record)
            } else {
                movies.records.append(record)
            }
        }

        let sorted = order.compactMap { series[$0] }.map { group in
            var group = group
            group.records.sort {
                ($0.item.parentIndexNumber ?? 0, $0.item.indexNumber ?? 0) < ($1.item.parentIndexNumber ?? 0, $1.item.indexNumber ?? 0)
            }
            return group
        }
        return (movies.records.isEmpty ? [] : [movies]) + sorted
    }

    var body: some View {
        Group {
            if downloads.records.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download a movie, an episode, or a whole series or collection to watch it offline in original quality.")
                )
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.records) { record in
                                DownloadRow(record: record)
                            }
                        } header: {
                            if let title = group.title {
                                HStack {
                                    Text(title)
                                    Spacer()
                                    Button("Remove Series") { downloads.removeAll(group.records.map(\.id)) }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .navigationTitle("Downloads")
        .navigationSubtitle(subtitle)
        .toolbar {
            if !downloads.records.isEmpty {
                ToolbarItemGroup {
                    if downloads.records.contains(where: { $0.status == .downloading || $0.status == .queued }) {
                        Button("Pause All", systemImage: "pause.circle") { downloads.pauseAll() }
                    } else if downloads.records.contains(where: { $0.status == .paused || $0.status == .failed }) {
                        Button("Resume All", systemImage: "arrow.down.circle") {
                            if let library { downloads.resumeAll(library: library) }
                        }
                    }
                    Button("Remove All", systemImage: "trash") { confirmingRemoveAll = true }
                }
            }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmingRemoveAll) {
            Button("Remove All", role: .destructive) { downloads.removeAll(downloads.records.map(\.id)) }
        } message: {
            Text("The saved files are deleted from this Mac. Your library on the server is not changed.")
        }
    }

    private var subtitle: String {
        guard !downloads.records.isEmpty else { return "" }
        let size = ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file)
        let waiting = downloads.records.filter { $0.status != .done }.count
        return waiting > 0 ? "\(size) saved · \(waiting) in progress" : "\(size) saved"
    }
}

private struct DownloadRow: View {

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player

    let record: DownloadRecord

    private var downloads: DownloadManager { .shared }

    var body: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: 128, height: 72)
                .overlay {
                    Artwork(
                        url: downloads.artworkURL(for: record.id) ?? library?.landscapeURL(for: record.item),
                        systemImage: record.item.type == .episode ? "tv" : "film"
                    )
                }
                .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text([record.item.episodeLabel, record.item.name].compactMap(\.self).joined(separator: " · "))
                    .font(.headline)
                    .lineLimit(1)
                status
            }

            Spacer(minLength: 8)
            controls
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") {
                if let url = downloads.localURL(for: record.id) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            .disabled(record.status != .done)
            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove(record.id) }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch record.status {
        case .done:
            Label("Available offline · \(ByteCountFormatter.string(fromByteCount: record.bytes, countStyle: .file))", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .downloading:
            let fraction = downloads.progress[record.id] ?? 0
            HStack(spacing: 8) {
                ProgressView(value: fraction).frame(maxWidth: 220)
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                if record.total > 0 {
                    Text("of \(ByteCountFormatter.string(fromByteCount: record.total, countStyle: .file))")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case .queued:
            Text("Waiting to download").font(.callout).foregroundStyle(.secondary)
        case .paused:
            Text("Paused").font(.callout).foregroundStyle(.secondary)
        case .failed:
            Label(record.failure ?? "Download failed", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 6) {
            switch record.status {
            case .done:
                Button("Play", systemImage: "play.fill") {
                    guard let library else { return }
                    player.play(record.item, library: library)
                }
                .buttonStyle(.glassProminent)
            case .downloading, .queued:
                Button("Pause", systemImage: "pause.fill") { downloads.pause(record.id) }
                    .labelStyle(.iconOnly)
            case .paused, .failed:
                Button(record.status == .failed ? "Retry" : "Resume", systemImage: "arrow.down") {
                    if let library { downloads.resume(record.id, library: library) }
                }
                .labelStyle(.iconOnly)
            }
            Button("Remove", systemImage: "trash", role: .destructive) { downloads.remove(record.id) }
                .labelStyle(.iconOnly)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }
}

/// The download control shown on item pages: one video, or everything inside a
/// series, season or collection.
struct DownloadButton: View {

    @Environment(\.library)
    private var library

    let item: BaseItemDto

    private var downloads: DownloadManager { .shared }

    @State
    private var isQueueing = false
    @State
    private var queuedCount: Int?

    var body: some View {
        if DownloadManager.isContainer(item) {
            Button {
                guard let library, !isQueueing else { return }
                isQueueing = true
                Task {
                    queuedCount = await downloads.downloadAll(in: item, library: library)
                    isQueueing = false
                }
            } label: {
                Label(containerTitle, systemImage: queuedCount == nil ? "arrow.down.circle" : "checkmark.circle")
            }
            .disabled(isQueueing)
            .help("Save every video in this \(noun) for offline playback")
        } else if item.isPlayable {
            let record = downloads.record(for: item.id)
            Button {
                guard let library, let id = item.id else { return }
                switch record?.status {
                case nil: downloads.download(item, library: library)
                case .downloading, .queued: downloads.pause(id)
                case .paused, .failed: downloads.resume(id, library: library)
                case .done: downloads.remove(id)
                }
            } label: {
                Label(title(for: record), systemImage: symbol(for: record))
            }
            .help(record?.status == .done ? "Remove the saved copy from this Mac" : "Save for offline playback")
        }
    }

    private var noun: String {
        switch item.type {
        case .series: "series"
        case .season: "season"
        default: "collection"
        }
    }

    private var containerTitle: String {
        if isQueueing { return "Adding…" }
        if let queuedCount { return queuedCount == 0 ? "Already Downloaded" : "Downloading \(queuedCount)" }
        switch item.type {
        case .series: return "Download Series"
        case .season: return "Download Season"
        default: return "Download All"
        }
    }

    private func title(for record: DownloadRecord?) -> String {
        switch record?.status {
        case nil: "Download"
        case .queued: "Waiting"
        case .downloading:
            (downloads.progress[item.id ?? ""] ?? 0).formatted(.percent.precision(.fractionLength(0)))
        case .paused: "Resume Download"
        case .failed: "Retry Download"
        case .done: "Downloaded"
        }
    }

    private func symbol(for record: DownloadRecord?) -> String {
        switch record?.status {
        case nil, .paused, .failed: "arrow.down.circle"
        case .queued, .downloading: "pause.circle"
        case .done: "checkmark.circle.fill"
        }
    }
}
