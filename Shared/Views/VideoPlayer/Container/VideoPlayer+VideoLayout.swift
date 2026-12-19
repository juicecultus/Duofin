//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import SwiftUI

extension VideoPlayer {

    struct VideoLayout {

        private let aspectRatio: CGFloat?
        private let behavior: ViewState.AspectFillBehavior
        let renderSize: CGSize
        let renderScale: CGFloat
        let renderOffset: CGSize
        private let zoomFrame: CGRect?
        private let fitAnchor: CGPoint

        init(
            videoSize: CGSize,
            viewportSize: CGSize,
            behavior: ViewState.AspectFillBehavior,
            zoom: VideoZoom = VideoZoom(),
            fitAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
        ) {
            self.aspectRatio = videoSize.aspectRatio
            self.fitAnchor = fitAnchor

            if let geometry = zoom.geometry, let transform = zoom.transform {
                let frame = geometry.frame(at: transform.scale, offset: transform.offset)
                self.behavior = .fit
                self.renderSize = geometry.fitFrame.size
                self.renderScale = transform.scale

                self.renderOffset = CGSize(
                    width: frame.midX - geometry.viewportSize.width / 2,
                    height: frame.midY - geometry.viewportSize.height / 2
                )

                self.zoomFrame = frame
            } else {
                let geometry = Self.renderGeometry(aspectRatio: aspectRatio, viewportSize: viewportSize, behavior: behavior)
                self.behavior = behavior
                self.renderSize = geometry.size
                self.renderScale = geometry.scale
                self.renderOffset = behavior == .fit ? CGSize(
                    width: (viewportSize.width - geometry.size.width * geometry.scale) * (fitAnchor.x - 0.5),
                    height: (viewportSize.height - geometry.size.height * geometry.scale) * (fitAnchor.y - 0.5)
                ) : .zero
                self.zoomFrame = nil
            }
        }

        private static func renderGeometry(
            aspectRatio: CGFloat?,
            viewportSize: CGSize,
            behavior: ViewState.AspectFillBehavior
        ) -> (size: CGSize, scale: CGFloat) {
            if let aspectRatio, viewportSize.aspectRatio != nil {
                let height = viewportSize.width / aspectRatio
                let heightScale = viewportSize.height / height

                if height.isFinite, height > 0, heightScale.isFinite {
                    return (
                        CGSize(width: viewportSize.width, height: height),
                        behavior == .fill ? max(1, heightScale) : min(1, heightScale)
                    )
                }
            }

            return (viewportSize, 1)
        }

        func videoFrame(in bounds: CGRect) -> CGRect {
            if let zoomFrame {
                return zoomFrame.offsetBy(dx: bounds.minX, dy: bounds.minY)
            }

            let geometry = Self.renderGeometry(aspectRatio: aspectRatio, viewportSize: bounds.size, behavior: behavior)
            let size = CGSize(width: geometry.size.width * geometry.scale, height: geometry.size.height * geometry.scale)
            guard size.width.isFinite, size.height.isFinite else { return bounds }

            return CGRect(
                x: bounds.minX + (bounds.width - size.width) * (behavior == .fit ? fitAnchor.x : 0.5),
                y: bounds.minY + (bounds.height - size.height) * (behavior == .fit ? fitAnchor.y : 0.5),
                width: size.width,
                height: size.height
            )
        }

        #if os(iOS)
        /// Move existing letterbox space to the camera edge, without shrinking
        /// the video canvas or applying safe-area padding.
        static func fitAnchor(
            viewportSize: CGSize,
            isHingeClosed: Bool,
            cameraInsets: EdgeInsets,
            layoutDirection: LayoutDirection = .leftToRight
        ) -> CGPoint {
            guard isHingeClosed, viewportSize.width > viewportSize.height else {
                return CGPoint(x: 0.5, y: 0.5)
            }

            if cameraInsets.top > cameraInsets.bottom {
                return CGPoint(x: 0.5, y: 1)
            }
            if cameraInsets.bottom > cameraInsets.top {
                return CGPoint(x: 0.5, y: 0)
            }
            if cameraInsets.leading != cameraInsets.trailing {
                let cameraOnLeading = cameraInsets.leading > cameraInsets.trailing
                let cameraOnLeft = layoutDirection == .leftToRight ? cameraOnLeading : !cameraOnLeading
                return CGPoint(x: cameraOnLeft ? 1 : 0, y: 0.5)
            }
            return CGPoint(x: 0.5, y: 0.5)
        }

        static func padding(
            insets: EdgeInsets,
            behavior: ViewState.AspectFillBehavior,
            respectsSafeArea: Bool = true
        ) -> EdgeInsets {
            guard respectsSafeArea, behavior == .fit else { return .init() }

            let horizontalInset = max(insets.leading, insets.trailing)
            let verticalInset = max(insets.top, insets.bottom)

            return EdgeInsets(
                top: verticalInset,
                leading: horizontalInset,
                bottom: verticalInset,
                trailing: horizontalInset
            )
        }
        #endif
    }

    struct VideoViewport<Content: View>: View {

        @Environment(ViewState.self)
        private var viewState

        @Environment(\.layoutDirection)
        private var layoutDirection

        let videoSize: () -> CGSize

        @ViewBuilder
        let content: (VideoLayout) -> Content

        private func viewport(fitAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> some View {
            GeometryReader { viewport in
                content(VideoLayout(
                    videoSize: videoSize(),
                    viewportSize: viewport.size,
                    behavior: viewState.aspectFillBehavior,
                    zoom: viewState.zoom,
                    fitAnchor: fitAnchor
                ))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transaction { transaction in
                    if viewState.zoom.isInteracting {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
            }
        }

        var body: some View {
            #if os(iOS)
            NotchReader { notchMeasurement in
                GeometryReader { geometry in
                    let usesSystemSafeArea = viewState.isCompact && notchMeasurement?.cutout == nil
                    let measuredInsets = notchMeasurement?.videoInsets ?? (usesSystemSafeArea
                        ? (notchMeasurement?.systemInsets ?? geometry.safeAreaInsets)
                        : (notchMeasurement?.insets ?? .init()))
                    let fitInsets = VideoLayout.padding(
                        insets: measuredInsets,
                        behavior: .fit,
                        respectsSafeArea: notchMeasurement?.hasHinge != true
                    )
                    let fitAnchor = VideoLayout.fitAnchor(
                        viewportSize: geometry.size,
                        isHingeClosed: notchMeasurement?.isHingeClosed == true,
                        cameraInsets: notchMeasurement?.videoInsets ??
                            (notchMeasurement.flatMap { $0.cutout == nil ? nil : $0.insets } ?? .init()),
                        layoutDirection: layoutDirection
                    )

                    let zoomGeometry = VideoZoom.Geometry(
                        videoSize: videoSize(),
                        viewportSize: geometry.size,
                        fitViewport: CGRect(
                            x: fitInsets.leading,
                            y: fitInsets.top,
                            width: geometry.size.width - fitInsets.leading - fitInsets.trailing,
                            height: geometry.size.height - fitInsets.top - fitInsets.bottom
                        ),
                        fitAnchor: fitAnchor
                    )

                    viewport(fitAnchor: fitAnchor)
                        .padding(viewState.zoom.transform == nil && viewState.aspectFillBehavior == .fit ? fitInsets : .init())
                        .opacity(viewState.aspectFillBehavior != .fit || notchMeasurement != nil ? 1 : 0)
                        .animation(.easeInOut(duration: 0.2), value: viewState.aspectFillBehavior)
                        .onChange(of: zoomGeometry, initial: true) { _, value in
                            if viewState.zoom.geometry != value {
                                viewState.resetZoom()
                                viewState.zoom = VideoZoom(geometry: value)
                            }
                        }
                }
                .ignoresSafeArea(.container)
            }
            #else
            viewport()
                .animation(.easeInOut(duration: 0.2), value: viewState.aspectFillBehavior)
                .ignoresSafeArea(.container)
            #endif
        }
    }
}
