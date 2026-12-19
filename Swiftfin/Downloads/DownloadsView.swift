//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import JellyfinAPI
import SwiftUI

struct OriginalDownloadButton: View {
    @ObservedObject
    private var downloads = VideoDownloads.shared
    let item: BaseItemDto

    var body: some View {
        if let video = downloads.library.first(where: { $0.itemID == item.id }) {
            DownloadControls(video: video)
                .buttonStyle(.bordered)
        } else if item.canBeDownloaded, !item.isLiveStream, let source = item.mediaSources?.first {
            Button {
                downloads.start(item)
            } label: {
                HStack {
                    Label(L10n.download, systemImage: "arrow.down.circle")
                    if let bytes = source.size, bytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("download.original")
        }
    }
}

/// Downloads everything inside a series, season or collection.
struct BatchDownloadButton: View {
    @ObservedObject
    private var downloads = VideoDownloads.shared
    @State
    private var isQueueing = false
    @State
    private var queued: Int?
    let item: BaseItemDto

    private var title: String {
        if isQueueing { return "Adding…" }
        if let queued { return queued == 0 ? "Already Downloaded" : "Downloading \(queued)" }
        switch item.type {
        case .series: return "Download Series"
        case .season: return "Download Season"
        default: return "Download All"
        }
    }

    var body: some View {
        Button {
            guard !isQueueing else { return }

            isQueueing = true
            Task {
                queued = await downloads.startAll(in: item)
                isQueueing = false
            }
        } label: {
            Label(title, systemImage: queued == nil ? "arrow.down.circle" : "checkmark.circle")
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .disabled(isQueueing)
        .accessibilityIdentifier("download.batch")
    }
}

private struct DownloadControls: View {
    @ObservedObject
    private var downloads = VideoDownloads.shared
    @PlayMedia
    private var playMedia
    @State
    private var confirmingRemoval = false
    let video: SavedVideo

    var body: some View {
        HStack {
            if video.bytes > 0 {
                Button {
                    var intent = PlaybackIntent(item: video.item)
                    intent.configuration.downloadID = video.id
                    playMedia(intent: intent)
                } label: {
                    Label("Play download", systemImage: "play.fill")
                }
                .accessibilityIdentifier("download.play")
            } else if video.failure != nil {
                Button("Retry", systemImage: "arrow.clockwise") {
                    Task { await downloads.retry(video) }
                }
            } else {
                let paused = downloads.paused.contains(video.id)
                Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                    downloads.togglePause(video.id)
                }
                if let fraction = downloads.progress[video.id] {
                    ProgressView(value: fraction)
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                } else {
                    Text(paused ? "Paused" : "Waiting for Wi-Fi").font(.caption)
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
                if video.bytes > 0 { confirmingRemoval = true } else { downloads.remove(video) }
            } label: {
                Label(
                    video.bytes > 0 ? "Remove download" : "Cancel download",
                    systemImage: video.bytes > 0 ? "trash" : "xmark.circle"
                ).labelStyle(.iconOnly)
            }
            .confirmationDialog("Remove this download from this device?", isPresented: $confirmingRemoval) {
                Button("Remove download", role: .destructive) { downloads.remove(video) }
            }
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    }
}

struct DownloadsView: View {
    @ObservedObject
    private var downloads = VideoDownloads.shared

    var body: some View {
        List {
            Section {
                ForEach(downloads.library) { video in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(video.title).font(.headline)
                        if let failure = video.failure {
                            Text(failure).font(.caption).foregroundStyle(.secondary)
                        } else if video.bytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: video.bytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        DownloadControls(video: video)
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                if !downloads.library.isEmpty {
                    let total = downloads.library.reduce(Int64(0)) { $0 + $1.bytes }
                    Text("\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) downloaded · Original quality · Wi-Fi only")
                }
            }
        }
        .overlay {
            if downloads.library.isEmpty {
                ContentUnavailableView(
                    "No downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Open a movie or episode and tap Download to save the original video over Wi-Fi.")
                )
            }
        }
        .navigationTitle(L10n.downloads)
        .onAppear { downloads.syncProgress() }
    }
}
