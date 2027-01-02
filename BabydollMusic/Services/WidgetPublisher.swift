import UIKit
import WidgetKit

@MainActor
enum WidgetPublisher {
    private static var lastKey = ""
    private static var lastTint: [Double] = WidgetStore.defaultDarkTint
    private static var lastTrackID = ""
    private static var lastArtData: Data?
    private static var lastQueueArtByTrackID: [String: Data] = [:]
    private static var queueTask: Task<Void, Never>?
    private static var coverTask: Task<Void, Never>?

    static func publish(track: PlayableTrack, playing: Bool, art: UIImage?,
                        queue: [PlayableTrack], index: Int) {
        let start = index + 1
        let next = start < queue.count ? Array(queue[start..<min(start + 6, queue.count)]) : []
        let isExplicit = track.isExplicit ?? false
        let artSig = art.map { "\(Int($0.size.width))x\(Int($0.size.height))_\($0.hash)" } ?? "nil"
        let key = "\(track.id)|\(playing)|\(isExplicit)|\(artSig)|\(index)|\(next.map(\.id).joined())"
        guard key != lastKey else { return }
        lastKey = key

        let artData: Data?
        if let art {
            let small = resize(art, 360)
            let encoded = small.jpegData(compressionQuality: 0.85)
            artData = encoded
            lastArtData = encoded
            lastTint = dominantTint(of: small)
            lastTrackID = track.id
        } else if lastTrackID == track.id {
            artData = lastArtData
        } else {
            artData = nil
            lastArtData = nil
            lastTint = WidgetStore.defaultDarkTint
            lastTrackID = track.id
        }

        let baseRows: [WidgetQueueItemPayload] = next.enumerated().map {
            WidgetQueueItemPayload(
                i: start + $0.offset,
                title: $0.element.title,
                artist: $0.element.artist,
                artData: lastQueueArtByTrackID[$0.element.id]
            )
        }

        let payload = WidgetSnapshotPayload(
            title: track.title,
            artist: track.artist,
            playing: playing,
            isExplicit: isExplicit,
            tint: lastTint,
            queue: baseRows,
            updatedAt: Date()
        )
        WidgetStore.saveSnapshot(payload, artData: artData)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.widgetKind)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.queueWidgetKind)

        // Si no llegó la carátula todavía, la buscamos en segundo plano para el widget.
        coverTask?.cancel()
        if artData == nil, let url = track.coverURL ?? track.thumbURL {
            let targetTrackID = track.id
            let targetTitle = track.title
            let targetArtist = track.artist
            let targetPlaying = playing
            let targetExplicit = isExplicit
            coverTask = Task {
                guard let image = await ImageCache.shared.load(url: url), !Task.isCancelled else { return }
                guard lastTrackID == targetTrackID else { return }
                let small = resize(image, 360)
                let fetchedData = small.jpegData(compressionQuality: 0.85)
                let computedTint = dominantTint(of: small)
                lastArtData = fetchedData
                lastTint = computedTint
                let existingQueue = WidgetStore.loadSnapshot()?.payload.queue ?? baseRows
                let updated = WidgetSnapshotPayload(
                    title: targetTitle,
                    artist: targetArtist,
                    playing: targetPlaying,
                    isExplicit: targetExplicit,
                    tint: computedTint,
                    queue: existingQueue,
                    updatedAt: Date()
                )
                WidgetStore.saveSnapshot(updated, artData: fetchedData)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.widgetKind)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.queueWidgetKind)
            }
        }

        // Las carátulas de la cola llegan después sin frenar la actualización principal.
        queueTask?.cancel()
        if !next.isEmpty {
            let targetTrackID = track.id
            let targetTitle = track.title
            let targetArtist = track.artist
            let targetPlaying = playing
            let targetExplicit = isExplicit
            queueTask = Task {
                var full = baseRows
                var changed = false
                for (n, item) in next.enumerated() {
                    if full[n].artData != nil { continue }
                    guard let url = item.thumbURL ?? item.coverURL,
                          let image = await ImageCache.shared.load(url: url) else { continue }
                    if Task.isCancelled || lastTrackID != targetTrackID { return }
                    if let thumbData = resize(image, 132).jpegData(compressionQuality: 0.8) {
                        if lastQueueArtByTrackID.count > 24 {
                            lastQueueArtByTrackID.removeAll(keepingCapacity: true)
                        }
                        lastQueueArtByTrackID[item.id] = thumbData
                        full[n] = WidgetQueueItemPayload(
                            i: full[n].i,
                            title: full[n].title,
                            artist: full[n].artist,
                            artData: thumbData
                        )
                        changed = true
                    }
                }
                guard changed, !Task.isCancelled, lastTrackID == targetTrackID else { return }
                let latestArtData = WidgetStore.loadSnapshot()?.artData
                let updated = WidgetSnapshotPayload(
                    title: targetTitle,
                    artist: targetArtist,
                    playing: targetPlaying,
                    isExplicit: targetExplicit,
                    tint: lastTint,
                    queue: full,
                    updatedAt: Date()
                )
                WidgetStore.saveSnapshot(updated, artData: latestArtData)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.widgetKind)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.queueWidgetKind)
            }
        }
    }

    private static func resize(_ image: UIImage, _ side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Extrae el tono dominante (histograma de 12 bins) y lo suaviza al estilo del widget de Apple Music.
    private static func dominantTint(of image: UIImage) -> [Double] {
        guard let cg = image.cgImage else { return WidgetStore.defaultDarkTint }
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return WidgetStore.defaultDarkTint }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let binCount = 12
        var binWeight = [Double](repeating: 0, count: binCount)
        var binR = [Double](repeating: 0, count: binCount)
        var binG = [Double](repeating: 0, count: binCount)
        var binB = [Double](repeating: 0, count: binCount)

        var fallbackR = 0.0, fallbackG = 0.0, fallbackB = 0.0, fallbackCount = 0.0

        for y in 0..<height {
            let yWeight = y < Int(Double(height) * 0.65) ? 1.2 : 0.85
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0

                fallbackR += r; fallbackG += g; fallbackB += b; fallbackCount += 1

                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &br, alpha: &a)

                // Ignora negros, blancos muy puros y grises sin saturación
                if s > 0.14 && br > 0.15 && br < 0.95 {
                    let bin = min(binCount - 1, Int(Double(h) * Double(binCount)))
                    let w = yWeight * pow(Double(s), 1.4) * (0.45 + 0.55 * Double(br))
                    binWeight[bin] += w
                    binR[bin] += r * w
                    binG[bin] += g * w
                    binB[bin] += b * w
                }
            }
        }

        let rAvg: Double
        let gAvg: Double
        let bAvg: Double
        if let bestBin = binWeight.indices.max(by: { binWeight[$0] < binWeight[$1] }),
           binWeight[bestBin] > 0.05 {
            let w = binWeight[bestBin]
            rAvg = binR[bestBin] / w
            gAvg = binG[bestBin] / w
            bAvg = binB[bestBin] / w
        } else if fallbackCount > 0 {
            rAvg = fallbackR / fallbackCount
            gAvg = fallbackG / fallbackCount
            bAvg = fallbackB / fallbackCount
        } else {
            return WidgetStore.defaultDarkTint
        }

        // Tono luminoso y suave como el fondo translúcido de Apple Music
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rAvg, green: gAvg, blue: bAvg, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let tunedSat = min(max(s * 0.62, 0.16), 0.44)
        let tunedBri = min(max(b * 0.78, 0.38), 0.56)

        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        UIColor(hue: h, saturation: tunedSat, brightness: tunedBri, alpha: 1).getRed(&r, green: &g, blue: &bl, alpha: &a)
        return [Double(r), Double(g), Double(bl)]
    }
}
