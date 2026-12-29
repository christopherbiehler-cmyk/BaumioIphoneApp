import SwiftUI
import UIKit

/// Grundriss, immer vollständig sichtbar. Zwei Finger zoomen, gezoomt verschiebt ein Finger.
/// Tipp- und Pin-Positionen sind relativ (0–1) zum ganzen Bild.
struct ZoomableFloorPlan<Pins: View>: View {
    let url: URL?
    let onTap: (Double, Double) -> Void
    @ViewBuilder let pins: (CGSize, CGFloat) -> Pins

    @State private var image: UIImage?
    @State private var failed = false
    @State private var width: CGFloat = 0
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    /// Ungezoomt höchstens ca. 62 % der Bildschirmhöhe.
    private var maxHeight: CGFloat {
        let screen = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds.height ?? 800
        return screen * 0.62
    }

    private var viewportHeight: CGFloat {
        guard let image, image.size.width > 0, width > 0 else { return min(280, maxHeight) }
        return min(maxHeight, width * image.size.height / image.size.width)
    }

    var body: some View {
        GeometryReader { geo in
            if let image {
                let fitted = fittedSize(image.size, in: geo.size)
                ZStack {
                    Image(uiImage: image).resizable()
                    pins(fitted, zoom)
                }
                .frame(width: fitted.width, height: fitted.height)
                .scaleEffect(zoom)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let x = (location.x - geo.size.width / 2 - offset.width) / zoom / fitted.width + 0.5
                    let y = (location.y - geo.size.height / 2 - offset.height) / zoom / fitted.height + 0.5
                    guard (0...1).contains(x), (0...1).contains(y) else { return }
                    onTap(Double(x), Double(y))
                }
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let newZoom = min(5, max(1, lastZoom * value.magnification))
                            // Zoom um die Stelle zwischen den Fingern: Der Punkt unter den Fingern bleibt stehen.
                            let p = CGPoint(x: value.startLocation.x - geo.size.width / 2,
                                            y: value.startLocation.y - geo.size.height / 2)
                            let ratio = newZoom / lastZoom
                            let anchored = CGSize(width: p.x - ratio * (p.x - lastOffset.width),
                                                  height: p.y - ratio * (p.y - lastOffset.height))
                            zoom = newZoom
                            offset = clamped(anchored, fitted: fitted, viewport: geo.size)
                        }
                        .onEnded { _ in
                            lastZoom = zoom
                            lastOffset = offset
                        }
                )
                // Nur gezoomt aktiv, damit die Seite sonst normal scrollt.
                .highPriorityGesture(
                    DragGesture()
                        .onChanged { value in
                            let next = CGSize(width: lastOffset.width + value.translation.width,
                                              height: lastOffset.height + value.translation.height)
                            offset = clamped(next, fitted: fitted, viewport: geo.size)
                        }
                        .onEnded { _ in lastOffset = offset },
                    including: zoom > 1 ? .all : .subviews
                )
            } else if failed {
                Rectangle().fill(BaumioTheme.surface)
                    .overlay(Label("Laden fehlgeschlagen", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(BaumioTheme.warning))
            } else {
                Rectangle().fill(BaumioTheme.surface).overlay(ProgressView())
            }
        }
        .frame(height: viewportHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: url) { await load() }
    }

    private func load() async {
        image = nil
        failed = false
        zoom = 1
        lastZoom = 1
        offset = .zero
        lastOffset = .zero
        guard let url else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard !Task.isCancelled else { return }
            image = UIImage(data: data)
            failed = image == nil
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func fittedSize(_ size: CGSize, in viewport: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return viewport }
        let scale = min(viewport.width / size.width, viewport.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    private func clamped(_ value: CGSize, fitted: CGSize, viewport: CGSize) -> CGSize {
        let maxX = max(0, (fitted.width * zoom - viewport.width) / 2)
        let maxY = max(0, (fitted.height * zoom - viewport.height) / 2)
        return CGSize(width: min(maxX, max(-maxX, value.width)),
                      height: min(maxY, max(-maxY, value.height)))
    }
}
