#!/usr/bin/env python3
"""Compile the production layout and zoom math on the Max without a simulator."""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[2]
layout = (root / 'Shared/Views/VideoPlayer/Container/VideoPlayer+VideoLayout.swift').read_text().split('    struct VideoViewport')[0] + '}\n'
# Exercise iOS padding policy alongside the shared math in this macOS harness.
layout = layout.replace('#if os(iOS)', '#if true')
size = (root / 'Shared/Extensions/CGSize.swift').read_text().replace('import UIKit', 'import CoreGraphics')
zoom = (root / 'Shared/Objects/VideoZoom.swift').read_text()
tests = '''
let sizes = [CGSize(width: 951, height: 669), CGSize(width: 669, height: 951), CGSize(width: 669, height: 455.5), CGSize(width: 678, height: 466), CGSize(width: 466, height: 678)]
for viewport in sizes {
    for video in [CGSize(width: 2400, height: 1000), CGSize(width: 1920, height: 1080), CGSize(width: 3840, height: 2160), CGSize(width: 1080, height: 1920)] {
        let bounds = CGRect(origin: .zero, size: viewport)
        let fit = VideoPlayer.VideoLayout(videoSize: video, viewportSize: viewport, behavior: .fit).videoFrame(in: bounds)
        precondition(fit.width <= viewport.width + 0.001 && fit.height <= viewport.height + 0.001)
        let fill = VideoPlayer.VideoLayout(videoSize: video, viewportSize: viewport, behavior: .fill).videoFrame(in: bounds)
        precondition(fill.width >= viewport.width - 0.001 && fill.height >= viewport.height - 0.001)
        var zoom = VideoZoom(geometry: VideoZoom.Geometry(videoSize: video, viewportSize: viewport, fitViewport: bounds))
        precondition(zoom.beginPinch(input: 1, location: CGPoint(x: bounds.midX, y: bounds.midY), fillsViewport: true))
        let pinched = VideoPlayer.VideoLayout(videoSize: video, viewportSize: viewport, behavior: .fill, zoom: zoom).videoFrame(in: bounds)
        precondition(abs(pinched.width - fill.width) < 0.001, "Pinch must start at the displayed fill")
    }
}
let measuredInsets = EdgeInsets(top: 34, leading: 0, bottom: 12, trailing: 66)
let ordinaryFit = VideoPlayer.VideoLayout.padding(insets: measuredInsets, behavior: .fit)
precondition(ordinaryFit == EdgeInsets(top: 34, leading: 66, bottom: 34, trailing: 66))
for behavior in [VideoPlayer.ViewState.AspectFillBehavior.fit, .fill] {
    let duoInsets = VideoPlayer.VideoLayout.padding(insets: measuredInsets, behavior: behavior, respectsSafeArea: false)
    precondition(duoInsets == EdgeInsets(), "Duo video must not reserve safe-area margins")
    for viewport in sizes {
        let bounds = CGRect(origin: .zero, size: viewport)
        let hd = VideoPlayer.VideoLayout(videoSize: CGSize(width: 1920, height: 1080), viewportSize: viewport, behavior: behavior).videoFrame(in: bounds)
        let uhd = VideoPlayer.VideoLayout(videoSize: CGSize(width: 3840, height: 2160), viewportSize: viewport, behavior: behavior).videoFrame(in: bounds)
        precondition(hd == uhd, "4K and 1080p must use identical displayed bounds")
        precondition(uhd.width >= viewport.width - 0.001, "16:9 video must span these Duo viewports")
    }
}
let landscape = CGSize(width: 678, height: 466)
let bounds = CGRect(origin: .zero, size: landscape)
for (camera, expectedY) in [(EdgeInsets(top: 35, leading: 0, bottom: 0, trailing: 0), CGFloat(1)), (EdgeInsets(top: 0, leading: 0, bottom: 35, trailing: 0), CGFloat(0))] {
    let anchor = VideoPlayer.VideoLayout.fitAnchor(viewportSize: landscape, isHingeClosed: true, cameraInsets: camera)
    precondition(anchor.y == expectedY)
    for video in [CGSize(width: 1920, height: 1080), CGSize(width: 3840, height: 2160)] {
        let layout = VideoPlayer.VideoLayout(videoSize: video, viewportSize: landscape, behavior: .fit, fitAnchor: anchor)
        let frame = layout.videoFrame(in: bounds)
        precondition(abs(frame.width - landscape.width) < 0.001)
        precondition(abs(expectedY == 0 ? frame.minY : frame.maxY - landscape.height) < 0.001)
        precondition(abs(frame.midY - bounds.midY - layout.renderOffset.height) < 0.001, "Subtitles and rendered video must use the same aligned frame")
        let geometry = VideoZoom.Geometry(videoSize: video, viewportSize: landscape, fitViewport: bounds, fitAnchor: anchor)!
        precondition(geometry.frame(at: 1) == frame, "Pinch must begin at the aligned fit frame")
        let filled = geometry.frame(at: geometry.fillScale)
        precondition(abs(filled.midY - bounds.midY) < 0.001, "Fill recenters rather than leaving an edge gap")
    }
    precondition(VideoPlayer.VideoLayout.fitAnchor(viewportSize: landscape, isHingeClosed: false, cameraInsets: camera) == CGPoint(x: 0.5, y: 0.5))
    precondition(VideoPlayer.VideoLayout.fitAnchor(viewportSize: CGSize(width: 466, height: 678), isHingeClosed: true, cameraInsets: camera) == CGPoint(x: 0.5, y: 0.5))
}
let leftCamera = EdgeInsets(top: 0, leading: 30, bottom: 0, trailing: 0)
precondition(VideoPlayer.VideoLayout.fitAnchor(viewportSize: landscape, isHingeClosed: true, cameraInsets: leftCamera).x == 1)
precondition(VideoPlayer.VideoLayout.fitAnchor(viewportSize: landscape, isHingeClosed: true, cameraInsets: leftCamera, layoutDirection: .rightToLeft).x == 0)
print("Passed camera-opposite alignment, matched subtitle frames, pinch/fill continuity, portrait/open exclusions, and RTL direction")
precondition(VideoPlayer.VideoLayout.padding(insets: measuredInsets, behavior: .fill) == EdgeInsets())
print("Passed 20 layout/pinch cases, 10 HD/4K comparisons, and Duo/ordinary safe-area policies")
'''
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / 'main.swift'
    source.write_text('import SwiftUI\nenum VideoPlayer { enum ViewState { enum AspectFillBehavior { case fit, fill } } }\n' + size + zoom + layout + tests)
    binary = Path(tmp) / 'checks'
    subprocess.run(['xcrun', 'swiftc', str(source), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
