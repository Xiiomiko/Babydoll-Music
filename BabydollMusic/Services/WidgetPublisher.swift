import UIKit
import WidgetKit

@MainActor
enum WidgetPublisher {
    private static var last = ""
    private static var queueTask: Task<Void, Never>?

    static func publish(track: PlayableTrack, playing: Bool, art: UIImage?,
                        queue: [PlayableTrack], index: Int) {
        let start = index + 1
        let next = start < queue.count ? Array(queue[start..<min(start + 3, queue.count)]) : []
        let key = "\(track.id)|\(playing)|\(art?.hash ?? 0)|\(index)|\(next.map(\.id).joined())"
        guard key != last, let d = WidgetStore.defaults else { return }
        last = key
        d.set(track.title, forKey: "w.title")
        d.set(track.artist, forKey: "w.artist")
        d.set(playing, forKey: "w.playing")
        if let art {
            let small = resize(art, 400)
            d.set(small.jpegData(compressionQuality: 0.85), forKey: "w.art")
            d.set(tint(of: small), forKey: "w.tint")
        } else {
            d.removeObject(forKey: "w.art")
        }
        let rows: [[String: Any]] = next.enumerated().map {
            ["i": start + $0.offset, "title": $0.element.title, "artist": $0.element.artist]
        }
        d.set(rows, forKey: "w.queue")
        WidgetCenter.shared.reloadAllTimelines()

        // Las carátulas de la cola llegan después, sin frenar el resto.
        queueTask?.cancel()
        queueTask = Task {
            var full = rows
            for (n, item) in next.enumerated() {
                guard let url = item.thumbURL ?? item.coverURL,
                      let image = await ImageCache.shared.load(url: url) else { continue }
                if Task.isCancelled { return }
                full[n]["art"] = resize(image, 138).jpegData(compressionQuality: 0.8)
            }
            d.set(full, forKey: "w.queue")
            WidgetCenter.shared.reloadAllTimelines()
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

    /// Color promedio, más saturado y oscurecido, como el fondo de Apple Music.
    private static func tint(of image: UIImage) -> [Double] {
        var p = [UInt8](repeating: 0, count: 4)
        guard let cg = image.cgImage,
              let ctx = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [0.32, 0.18, 0.30] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[2]) / 255, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        UIColor(hue: h, saturation: min(s * 1.25, 0.75), brightness: min(max(b, 0.28), 0.4), alpha: 1)
            .getRed(&r, green: &g, blue: &bl, alpha: &a)
        return [Double(r), Double(g), Double(bl)]
    }
}
