import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct CachedCoverImage: View {
    let url: URL?
    var fallbackURLs: [URL] = []
    var cornerRadius: CGFloat = 12
    var placeholderIcon: String = "music.note"

    @State private var image: UIImage?

    private var allURLs: [URL] {
        var list: [URL] = []
        if let url { list.append(url) }
        list.append(contentsOf: fallbackURLs)
        return list
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.18)
                        Image(systemName: placeholderIcon)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
        .task(id: allURLs.map(\.absoluteString).joined(separator: "|")) {
            let candidates = allURLs
            guard !candidates.isEmpty else {
                image = nil
                return
            }
            for c in candidates {
                if let cached = ImageCache.shared.image(for: c) {
                    image = cached
                    return
                }
            }
            image = await ImageCache.shared.loadFirstAvailable(urls: candidates)
        }
    }
}

struct CornerPalette: Equatable {
    struct RawRGB: Equatable {
        var r: Double
        var g: Double
        var b: Double
    }

    // Existing public Color properties (kept for compatibility across the app)
    var topLeft: Color = Color(red: 0.14, green: 0.14, blue: 0.14)
    var topRight: Color = Color(red: 0.11, green: 0.11, blue: 0.11)
    var bottomLeft: Color = Color(red: 0.08, green: 0.08, blue: 0.08)
    var bottomRight: Color = Color(red: 0.10, green: 0.10, blue: 0.10)
    var centerGlow: Color = Color(red: 0.12, green: 0.12, blue: 0.12)

    // Exact raw mesh inputs matching index.html (#bm-np-mesh-canvas / bm-vib-tuner-js)
    var rawTL: RawRGB = RawRGB(r: 36, g: 36, b: 36)
    var rawTR: RawRGB = RawRGB(r: 28, g: 28, b: 28)
    var rawBL: RawRGB = RawRGB(r: 20, g: 20, b: 20)
    var rawBR: RawRGB = RawRGB(r: 26, g: 26, b: 26)
    var rawAcc1: RawRGB? = nil
    var rawAcc2: RawRGB? = nil
    var rawHi: RawRGB = RawRGB(r: 60, g: 60, b: 60)
    var avgLum: Double = 42.0
    var coverLum: Double = 42.0
    var darkBoost: Double = 0.0

    /// Exact 1-to-1 port of `getColorPalette` from the user's index.html:
    /// 64×64 grid, 40% corner bands, dark/light guards, 12 hue buckets (30° each)
    /// selecting the most populated bucket (no saturation sorting), plus weighted
    /// whole-image secondary accents and 84th-percentile highlight tone.
    static func extract(from image: UIImage) -> CornerPalette {
        guard let cg = image.cgImage else { return CornerPalette() }
        let size = 64
        var data = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &data,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return CornerPalette()
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        let band = Int((Double(size) * 0.4).rounded())

        func hueDegrees(r: Double, g: Double, b: Double, mx: Double, mn: Double) -> Double {
            let diff = mx - mn
            guard diff > 0 else { return 0.0 }
            var h = 0.0
            if mx == r {
                h = 60.0 * (((g - b) / diff).truncatingRemainder(dividingBy: 6.0))
            } else if mx == g {
                h = 60.0 * ((b - r) / diff + 2.0)
            } else {
                h = 60.0 * ((r - g) / diff + 4.0)
            }
            if h < 0.0 { h += 360.0 }
            return h
        }

        func sample(x0: Int, x1: Int, y0: Int, y1: Int) -> RawRGB {
            var candidates: [(r: Double, g: Double, b: Double, h: Double)] = []
            var total = 0
            var darkCount = 0
            var lightCount = 0
            var chromaticCount = 0
            var darkR = 0.0, darkG = 0.0, darkB = 0.0
            var lightR = 0.0, lightG = 0.0, lightB = 0.0

            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = (y * size + x) * 4
                    let r = Double(data[i])
                    let g = Double(data[i + 1])
                    let b = Double(data[i + 2])
                    let lum = r * 0.3 + g * 0.59 + b * 0.11
                    total += 1
                    if lum <= 18.0 {
                        darkCount += 1
                        darkR += r; darkG += g; darkB += b
                        if lum <= 5.0 { continue }
                    } else if lum >= 242.0 {
                        lightCount += 1
                        lightR += r; lightG += g; lightB += b
                        if lum >= 251.0 { continue }
                    }
                    let mx = max(r, max(g, b))
                    let mn = min(r, min(g, b))
                    let satPx = mx > 0.0 ? (mx - mn) / mx : 0.0
                    if satPx >= 0.16 && (mx - mn) >= 18.0 {
                        chromaticCount += 1
                    }
                    let h = hueDegrees(r: r, g: g, b: b, mx: mx, mn: mn)
                    candidates.append((r, g, b, h))
                }
            }

            if total > 0 && Double(darkCount) / Double(total) >= 0.55 && Double(chromaticCount) / Double(total) < 0.18 {
                let dc = Double(max(darkCount, 1))
                let dr = darkR / dc, dg = darkG / dc, db = darkB / dc
                let dMax = max(dr, max(dg, db))
                let lift = dMax < 26.0 ? (26.0 - dMax) : 0.0
                return RawRGB(
                    r: (dr + lift).rounded(),
                    g: (dg + lift).rounded(),
                    b: (db + lift).rounded()
                )
            }
            if total > 0 && Double(lightCount) / Double(total) >= 0.65 && Double(chromaticCount) / Double(total) < 0.18 {
                let lc = Double(max(lightCount, 1))
                return RawRGB(
                    r: (lightR / lc).rounded(),
                    g: (lightG / lc).rounded(),
                    b: (lightB / lc).rounded()
                )
            }
            if candidates.isEmpty {
                return RawRGB(r: 16, g: 16, b: 18)
            }

            var buckets: [Int: [(r: Double, g: Double, b: Double, h: Double)]] = [:]
            for p in candidates {
                let bi = min(11, max(0, Int(floor(p.h / 30.0))))
                buckets[bi, default: []].append(p)
            }
            var dominant = candidates
            var bestSize = 0
            for arr in buckets.values where arr.count > bestSize {
                bestSize = arr.count
                dominant = arr
            }
            let n = Double(max(dominant.count, 1))
            var sr = 0.0, sg = 0.0, sb = 0.0
            for p in dominant {
                sr += p.r; sg += p.g; sb += p.b
            }
            return RawRGB(
                r: (sr / n).rounded(),
                g: (sg / n).rounded(),
                b: (sb / n).rounded()
            )
        }

        // Secondary accents across the entire artwork (step 2), matching index.html
        struct HueBin { var w: Double = 0; var r: Double = 0; var g: Double = 0; var b: Double = 0; var n: Int = 0 }
        var hueBins = Array(repeating: HueBin(), count: 12)
        var lumSamples: [(r: Double, g: Double, b: Double, lum: Double)] = []
        lumSamples.reserveCapacity((size / 2) * (size / 2))

        var y = 0
        while y < size {
            var x = 0
            while x < size {
                let i = (y * size + x) * 4
                let r = Double(data[i])
                let g = Double(data[i + 1])
                let b = Double(data[i + 2])
                let lum = r * 0.3 + g * 0.59 + b * 0.11
                lumSamples.append((r, g, b, lum))
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let diff = mx - mn
                if diff >= 22.0 && lum >= 16.0 && lum <= 246.0 {
                    let h = hueDegrees(r: r, g: g, b: b, mx: mx, mn: mn)
                    let bi = Int(floor(h / 30.0)) % 12
                    let w = (diff / 255.0) * (0.4 + 0.6 * sin((lum / 255.0) * .pi))
                    hueBins[bi].w += w
                    hueBins[bi].r += r * w
                    hueBins[bi].g += g * w
                    hueBins[bi].b += b * w
                    hueBins[bi].n += 1
                }
                x += 2
            }
            y += 2
        }

        struct RankedBin { let idx: Int; let w: Double; let c: RawRGB }
        var rankedBins: [RankedBin] = []
        for idx in 0..<12 {
            let bn = hueBins[idx]
            if bn.w >= 1.2 && bn.n >= 6 {
                rankedBins.append(RankedBin(
                    idx: idx,
                    w: bn.w,
                    c: RawRGB(
                        r: (bn.r / bn.w).rounded(),
                        g: (bn.g / bn.w).rounded(),
                        b: (bn.b / bn.w).rounded()
                    )
                ))
            }
        }
        rankedBins.sort { $0.w > $1.w }

        var pickedAccents: [RankedBin] = []
        for bn in rankedBins {
            if pickedAccents.count >= 2 { break }
            let tooClose = pickedAccents.contains { p in
                let dist = abs(p.idx - bn.idx)
                return min(dist, 12 - dist) <= 1
            }
            if !tooClose {
                pickedAccents.append(bn)
            }
        }

        lumSamples.sort { $0.lum < $1.lum }
        let coverLum: Double = {
            guard !lumSamples.isEmpty else { return 64.0 }
            let sum = lumSamples.reduce(0.0) { $0 + $1.lum }
            return (sum / Double(lumSamples.count)).rounded()
        }()
        let hiIdx = min(lumSamples.count - 1, max(0, Int(floor(Double(lumSamples.count) * 0.84))))
        let hiRGB: RawRGB = lumSamples.isEmpty
            ? RawRGB(r: 52, g: 52, b: 52)
            : RawRGB(r: lumSamples[hiIdx].r, g: lumSamples[hiIdx].g, b: lumSamples[hiIdx].b)

        let tlRaw = sample(x0: 0, x1: band, y0: 0, y1: band)
        let trRaw = sample(x0: size - band, x1: size, y0: 0, y1: band)
        let blRaw = sample(x0: 0, x1: band, y0: size - band, y1: size)
        let brRaw = sample(x0: size - band, x1: size, y0: size - band, y1: size)

        func lumOf(_ p: RawRGB) -> Double { p.r * 0.3 + p.g * 0.59 + p.b * 0.11 }
        let avgLum = (lumOf(tlRaw) + lumOf(trRaw) + lumOf(blRaw) + lumOf(brRaw)) / 4.0
        let darkBoost = max(0.0, min(1.0, (avgLum - 110.0) / 140.0))

        func toSwiftUIColor(_ rgb: RawRGB) -> Color {
            Color(
                red: max(0.0, min(1.0, rgb.r / 255.0)),
                green: max(0.0, min(1.0, rgb.g / 255.0)),
                blue: max(0.0, min(1.0, rgb.b / 255.0))
            )
        }

        let midRaw = RawRGB(
            r: (tlRaw.r + trRaw.r + blRaw.r + brRaw.r) * 0.25,
            g: (tlRaw.g + trRaw.g + blRaw.g + brRaw.g) * 0.25,
            b: (tlRaw.b + trRaw.b + blRaw.b + brRaw.b) * 0.25
        )

        return CornerPalette(
            topLeft: toSwiftUIColor(tlRaw),
            topRight: toSwiftUIColor(trRaw),
            bottomLeft: toSwiftUIColor(blRaw),
            bottomRight: toSwiftUIColor(brRaw),
            centerGlow: toSwiftUIColor(midRaw),
            rawTL: tlRaw,
            rawTR: trRaw,
            rawBL: blRaw,
            rawBR: brRaw,
            rawAcc1: pickedAccents.count > 0 ? pickedAccents[0].c : nil,
            rawAcc2: pickedAccents.count > 1 ? pickedAccents[1].c : nil,
            rawHi: hiRGB,
            avgLum: avgLum,
            coverLum: coverLum,
            darkBoost: darkBoost
        )
    }
}

/// Multi-engine ambient background controlled by `BackgroundTuning` (6 selectable engines,
/// edge-to-edge bleed with zero safe-area cutoffs, high-precision `.extendedLinear` compositing).
private final class VideoFramePaletteCache {
    static let shared = VideoFramePaletteCache()
    private var cache: [String: UIImage] = [:]
    private let lock = NSLock()

    func image(for key: String) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    func set(_ image: UIImage, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        cache[key] = image
    }

    func extractFrame(from url: URL) async -> UIImage? {
        let key = url.absoluteString
        if let cached = image(for: key) { return cached }
        return await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 160)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)
            let candidateTimes = [
                CMTime(seconds: 0.8, preferredTimescale: 600),
                CMTime(seconds: 0.2, preferredTimescale: 600),
                .zero
            ]
            for time in candidateTimes {
                if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
                    let uiImage = UIImage(cgImage: cgImage)
                    VideoFramePaletteCache.shared.set(uiImage, for: key)
                    return uiImage
                }
            }
            return nil
        }.value
    }
}

struct DynamicAmbientBackground: View {
    let url: URL?
    var videoURL: URL? = nil
    var isAnimating: Bool = true
    var isCrossfading: Bool = false
    var tuning: BackgroundTuning = .albumNormalDefault

    @State private var palette = CornerPalette()
    @State private var coverImage: UIImage?
    @State private var pausedElapsed: Double = 0.0
    @State private var lastResumeDate: Date? = nil

    private var shouldAnimate: Bool {
        isAnimating && tuning.animateMotion && tuning.speed > 0.001
    }

    private func color(from raw: CornerPalette.RawRGB, factor: Double = 1.0) -> Color {
        Color(
            red: min(1.0, max(0.0, (raw.r / 255.0) * factor)),
            green: min(1.0, max(0.0, (raw.g / 255.0) * factor)),
            blue: min(1.0, max(0.0, (raw.b / 255.0) * factor))
        )
    }

    private var baseColor: Color {
        let avg = palette.rawHi
        let lum = (avg.r * 0.3 + avg.g * 0.59 + avg.b * 0.11) / 255.0
        let dark = min(1.0, max(0.06, lum * tuning.baseTint))
        return Color(
            red: (palette.rawTL.r * 0.5 + palette.rawBR.r * 0.5) / 255.0 * dark,
            green: (palette.rawTL.g * 0.5 + palette.rawBR.g * 0.5) / 255.0 * dark,
            blue: (palette.rawTL.b * 0.5 + palette.rawBR.b * 0.5) / 255.0 * dark
        )
    }

    var body: some View {
        let effectiveBlur = max(0.0, tuning.blur)
        let pad = max(effectiveBlur * 1.4, 24.0)

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                baseColor

                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { timeline in
                    let activeElapsed: Double = {
                        if let resume = lastResumeDate, shouldAnimate {
                            return pausedElapsed + max(0.0, timeline.date.timeIntervalSince(resume))
                        }
                        return pausedElapsed
                    }()
                    let t = activeElapsed * tuning.speed

                    Group {
                        if tuning.style == .lnPopupBlur {
                            // Exact LNPopupUIExample PlayerView.swift: no extendedLinear drawingGroup
                            lnPopupBlurBackground(w: w, h: h)
                        } else if tuning.style == .indexMesh {
                            indexMeshBackground(w: w, h: h, t: t, blur: effectiveBlur)
                                .contrast(tuning.contrast)
                                .brightness(tuning.brightness)
                                .opacity(tuning.washOpacity)
                                .drawingGroup(opaque: true, colorMode: .extendedLinear)
                        } else {
                            backgroundContent(w: w, h: h, pad: pad, t: t, blur: effectiveBlur)
                                .saturation(tuning.saturation)
                                .contrast(tuning.contrast)
                                .brightness(tuning.brightness)
                                .opacity(tuning.washOpacity)
                                .drawingGroup(opaque: true, colorMode: .extendedLinear)
                        }
                    }
                    .frame(width: w, height: h)
                    .clipped()
                }
                .animation(.easeInOut(duration: isCrossfading ? 1.1 : 0.45), value: tuning.style)

                if tuning.scrimOpacity > 0.005 && tuning.style != .indexMesh && tuning.style != .lnPopupBlur {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(tuning.scrimTop), location: 0.0),
                            .init(color: Color.black.opacity(tuning.scrimMid), location: 0.58),
                            .init(color: Color.black.opacity(tuning.scrimBottom), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .opacity(tuning.scrimOpacity)
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: isCrossfading ? 1.15 : 0.55), value: palette)
        .onAppear {
            lastResumeDate = shouldAnimate ? .now : nil
        }
        .onChange(of: shouldAnimate) { _, playing in
            if playing {
                lastResumeDate = .now
            } else if let resume = lastResumeDate {
                pausedElapsed += max(0.0, Date.now.timeIntervalSince(resume))
                lastResumeDate = nil
            }
        }
        .task(id: "\(videoURL?.absoluteString ?? "")|\(url?.absoluteString ?? "")") {
            if let videoURL {
                if let cachedFrame = VideoFramePaletteCache.shared.image(for: videoURL.absoluteString) {
                    coverImage = cachedFrame
                    palette = CornerPalette.extract(from: cachedFrame)
                    return
                }
                if let extractedFrame = await VideoFramePaletteCache.shared.extractFrame(from: videoURL) {
                    guard !Task.isCancelled else { return }
                    coverImage = extractedFrame
                    palette = CornerPalette.extract(from: extractedFrame)
                    return
                }
            }
            guard let url else {
                coverImage = nil
                palette = CornerPalette()
                return
            }
            if let cached = ImageCache.shared.image(for: url) {
                coverImage = cached
                palette = CornerPalette.extract(from: cached)
                return
            }
            if let loaded = await ImageCache.shared.load(url: url) {
                guard !Task.isCancelled else { return }
                coverImage = loaded
                palette = CornerPalette.extract(from: loaded)
            }
        }
    }

    /// Exact 1-to-1 port of LNPopupUIExample's MusicScene PlayerView background:
    /// artwork + 40% dark systemBackground veil composited together and blurred at radius 90.
    private func lnPopupBlurBackground(w: CGFloat, h: CGFloat) -> some View {
        return Group {
            if let coverImage {
                ZStack {
                    Image(uiImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: w, height: h)
                    Color(uiColor: .systemBackground)
                        .opacity(0.4)
                        .frame(width: w, height: h)
                }
                .compositingGroup()
                .blur(radius: 90, opaque: true)
                .frame(width: w, height: h)
                .clipped()
            } else {
                Color(uiColor: .systemBackground)
                    .frame(width: w, height: h)
            }
        }
    }

    /// Exact 1-to-1 port of `#bm-vib-tuner-js` (`bm-np-mesh-canvas`) from the user's index.html.
    private func indexMeshBackground(w: CGFloat, h: CGFloat, t: Double, blur: Double) -> some View {
        let sat = tuning.saturation
        let radNorm = max(0.45, min(1.4, 59.0 / 70.0))
        let briMul = 1.16 // CSS brightness(1.16) multiplier (keeps blacks deep unlike additive brightness)
        let avgLum = palette.avgLum
        let darkFade = max(0.0, min(1.0, (85.0 - avgLum) / 55.0))
        let cLum = palette.coverLum
        let isVeryBlack = cLum < 38.0

        func clamp255(_ v: Double) -> Double { max(0.0, min(255.0, v)) }

        func boostSat(_ p: CornerPalette.RawRGB, _ f: Double) -> CornerPalette.RawRGB {
            let m = max(max(p.r, max(p.g, p.b)), 1.0)
            return CornerPalette.RawRGB(
                r: clamp255((p.r + (p.r - m) * (f - 1.0)).rounded()),
                g: clamp255((p.g + (p.g - m) * (f - 1.0)).rounded()),
                b: clamp255((p.b + (p.b - m) * (f - 1.0)).rounded())
            )
        }

        func liftDark(_ c: CornerPalette.RawRGB) -> CornerPalette.RawRGB {
            if darkFade <= 0.0 { return c }
            let mx = max(c.r, max(c.g, c.b))
            let mn = min(c.r, min(c.g, c.b))
            if (mx - mn) >= 12.0 {
                let target = max(mx, 44.0)
                let scaleC = mx > 0.0 ? min(2.4, 1.0 + ((target / mx) - 1.0) * darkFade) : 1.0
                return CornerPalette.RawRGB(
                    r: min(255.0, (c.r * scaleC).rounded()),
                    g: min(255.0, (c.g * scaleC).rounded()),
                    b: min(255.0, (c.b * scaleC).rounded())
                )
            }
            let gVal = (max(c.r, 18.0) * (1.0 + 0.25 * darkFade)).rounded()
            return CornerPalette.RawRGB(r: gVal, g: gVal, b: gVal)
        }

        func tint(_ a: CornerPalette.RawRGB, _ b: CornerPalette.RawRGB, _ mult: Double) -> CornerPalette.RawRGB {
            CornerPalette.RawRGB(
                r: clamp255(((a.r + b.r) * 0.5 * mult).rounded()),
                g: clamp255(((a.g + b.g) * 0.5 * mult).rounded()),
                b: clamp255(((a.b + b.b) * 0.5 * mult).rounded())
            )
        }

        // Exact default order from index.html: 'flipH' (swaps tl<->tr, bl<->br)
        let bTL = liftDark(boostSat(palette.rawTR, sat))
        let bTR = liftDark(boostSat(palette.rawTL, sat))
        let bBL = liftDark(boostSat(palette.rawBR, sat))
        let bBR = liftDark(boostSat(palette.rawBL, sat))

        let isMono = [bTL, bTR, bBL, bBR].allSatisfy { c in
            (max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b))) < 16.0
        }

        let hiSrc = palette.rawHi
        let rawHiLum = hiSrc.r * 0.3 + hiSrc.g * 0.59 + hiSrc.b * 0.11
        let hiCap = isVeryBlack
            ? min(72.0, max(36.0, rawHiLum * 0.52))
            : min(132.0, max(52.0, rawHiLum * 0.78))
        let hiLum = hiCap.rounded()
        let monoLight = CornerPalette.RawRGB(r: hiLum, g: hiLum, b: hiLum)
        let monoMid = CornerPalette.RawRGB(r: (hiLum * 0.55).rounded(), g: (hiLum * 0.55).rounded(), b: (hiLum * 0.55).rounded())

        let bAcc1: CornerPalette.RawRGB = palette.rawAcc1.map { liftDark(boostSat($0, sat)) }
            ?? (isMono ? monoLight : tint(bTL, bBR, 1.12))
        let bAcc2: CornerPalette.RawRGB = palette.rawAcc2.map { liftDark(boostSat($0, sat)) }
            ?? (isMono ? monoMid : tint(bTR, bBL, 0.86))

        let baseMul = isVeryBlack ? 0.10 : (0.14 + 0.06 * darkFade)
        let baseC = CornerPalette.RawRGB(
            r: (bTL.r + bTR.r + bBL.r + bBR.r) * baseMul,
            g: (bTL.g + bTR.g + bBL.g + bBR.g) * baseMul,
            b: (bTL.b + bTR.b + bBL.b + bBR.b) * baseMul
        )

        let aTop = max(0.0, min(1.0, tuning.layer2Opacity))
        let aBot = max(0.0, min(1.0, tuning.layer3Opacity))
        let aTL = min(1.0, aTop)
        let aTR = min(1.0, aTop * 0.94)
        let aBL = min(1.0, aBot)
        let aBR = min(1.0, aBot * 0.96)
        let aAcc1 = palette.rawAcc1 != nil
            ? (isVeryBlack ? 0.24 : min(0.38, aTL * (isMono ? 0.30 : 0.42)))
            : (isVeryBlack ? 0.20 : (isMono ? 0.28 : 0.34))
        let aAcc2 = palette.rawAcc2 != nil
            ? (isVeryBlack ? 0.16 : min(0.28, aBL * (isMono ? 0.22 : 0.32)))
            : (isVeryBlack ? 0.14 : (isMono ? 0.20 : 0.26))

        let phase = t * 0.95
        let drift = max(0.0, tuning.drift)
        let pad = max(blur * 1.4, 24.0)

        struct MeshBlobSpec {
            let c: CornerPalette.RawRGB
            let a: Double
            let rMul: Double
            let bx: Double
            let by: Double
            let rx: Double
            let ry: Double
            let sx: Double
            let sy: Double
            let ph: Double
        }

        var blobs: [MeshBlobSpec] = [
            MeshBlobSpec(c: bTL,   a: aTL,   rMul: 1.00, bx: 0.22, by: 0.20, rx: 0.26, ry: 0.18, sx: 0.43, sy: 0.31, ph: 0.0),
            MeshBlobSpec(c: bTR,   a: aTR,   rMul: 1.00, bx: 0.78, by: 0.22, rx: 0.24, ry: 0.20, sx: 0.37, sy: 0.47, ph: 1.7),
            MeshBlobSpec(c: bBL,   a: aBL,   rMul: 1.00, bx: 0.24, by: 0.78, rx: 0.28, ry: 0.17, sx: 0.33, sy: 0.41, ph: 3.1),
            MeshBlobSpec(c: bBR,   a: aBR,   rMul: 1.00, bx: 0.76, by: 0.80, rx: 0.25, ry: 0.19, sx: 0.41, sy: 0.29, ph: 4.4),
            MeshBlobSpec(c: bAcc1, a: aAcc1, rMul: 0.72, bx: 0.46, by: 0.42, rx: 0.32, ry: 0.24, sx: 0.29, sy: 0.37, ph: 2.3),
            MeshBlobSpec(c: bAcc2, a: aAcc2, rMul: 0.66, bx: 0.56, by: 0.64, rx: 0.30, ry: 0.22, sx: 0.31, sy: 0.25, ph: 5.2)
        ]
        if isMono && palette.rawAcc1 != nil && !isVeryBlack {
            blobs.append(MeshBlobSpec(c: monoLight, a: 0.22, rMul: 0.76, bx: 0.34, by: 0.28, rx: 0.28, ry: 0.24, sx: 0.25, sy: 0.33, ph: 0.9))
        }

        // Proportional scrim matching index.html (keeps dark covers dark, stops mid-gray covers from muddying)
        let scrimKeep = isVeryBlack ? 0.72 : (1.0 - 0.52 * darkFade)
        let db = palette.darkBoost * tuning.baseTint
        let sT = min(0.95, tuning.scrimTop * scrimKeep + db * 0.40)
        let sM = min(0.95, tuning.scrimMid * scrimKeep + db * 0.55)
        let sE = min(0.95, tuning.scrimBottom * scrimKeep + db * 0.62)

        return ZStack {
            Canvas { context, size in
                let W = size.width
                let H = size.height
                let fullRect = CGRect(origin: .zero, size: size)
                context.fill(Path(fullRect), with: .color(color(from: baseC, factor: briMul)))

                let baseR = max(W, H) * 0.62 * radNorm
                for b in blobs {
                    let x = (b.bx + sin(phase * b.sx + b.ph) * b.rx * drift) * W
                    let y = (b.by + cos(phase * b.sy + b.ph * 1.3) * b.ry * drift) * H
                    let r = baseR * b.rMul * (0.94 + 0.14 * sin(phase * 0.38 + b.ph))
                    let col = color(from: b.c, factor: briMul)
                    let grad = Gradient(stops: [
                        .init(color: col.opacity(b.a), location: 0.0),
                        .init(color: col.opacity(b.a * 0.55), location: 0.45),
                        .init(color: col.opacity(0.0), location: 1.0)
                    ])
                    context.fill(
                        Path(fullRect),
                        with: .radialGradient(grad, center: CGPoint(x: x, y: y), startRadius: 0, endRadius: max(1.0, r))
                    )
                }
            }
            .frame(width: w + pad * 2, height: h + pad * 2)
            .blur(radius: blur, opaque: true)
            .scaleEffect(max(1.0, tuning.scale))

            if tuning.scrimOpacity > 0.005 {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(sT), location: 0.0),
                        .init(color: Color(red: 10.0/255.0, green: 10.0/255.0, blue: 10.0/255.0).opacity(sM), location: 0.60),
                        .init(color: Color(red: 8.0/255.0, green: 8.0/255.0, blue: 8.0/255.0).opacity(sE), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .opacity(tuning.scrimOpacity)
                .frame(width: w, height: h)
            }
        }
        .frame(width: w, height: h)
        .clipped()
    }

    @ViewBuilder
    private func backgroundContent(w: CGFloat, h: CGFloat, pad: CGFloat, t: Double, blur: Double) -> some View {
        let diag = hypot(w, h) * max(1.0, tuning.scale)

        switch tuning.style {
        case .lnPopupBlur:
            lnPopupBlurBackground(w: w, h: h)
        case .indexMesh:
            indexMeshBackground(w: w, h: h, t: t, blur: blur)
        case .ikodaMesh:
            if #available(iOS 18.0, *) {
                let a = Float(sin(t * 0.35)) * 0.12
                let b = Float(cos(t * 0.27)) * 0.12
                let tl = color(from: palette.rawTL)
                let tr = color(from: palette.rawTR)
                let bl = color(from: palette.rawBL)
                let br = color(from: palette.rawBR)
                let acc1 = palette.rawAcc1.map { color(from: $0) } ?? color(from: palette.rawHi, factor: 0.78)
                let acc2 = palette.rawAcc2.map { color(from: $0) } ?? baseColor
                let mid = color(from: palette.rawHi, factor: 0.65)
                let points: [SIMD2<Float>] = [
                    [0, 0], [0.5 + a * 0.5, 0], [1, 0],
                    [0, 0.5 + b * 0.5], [0.5 + a, 0.5 + b], [1, 0.5 - a * 0.5],
                    [0, 1], [0.5 - b * 0.5, 1], [1, 1]
                ]
                let colors: [Color] = [
                    tl, acc1, tr,
                    acc2, mid, acc1,
                    bl, acc2, br
                ]
                MeshGradient(width: 3, height: 3, points: points, colors: colors)
                    .overlay(Color.black.opacity(0.18))
                    .frame(width: w + pad * 2, height: h + pad * 2)
                    .animation(.easeInOut(duration: 0.8), value: palette)
            } else {
                LinearGradient(
                    colors: [color(from: palette.rawTL), color(from: palette.rawBR)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(Color.black.opacity(0.18))
                .frame(width: w + pad * 2, height: h + pad * 2)
            }
        case .shaderWarp:
            if let coverImage {
                let targetSize = CGSize(width: max(1.0, w + pad * 2), height: max(1.0, h + pad * 2))
                let warpStrength = Float(min(220.0, max(0.0, 175.0 * tuning.drift)))
                let freq: Float = 1.65

                Image(uiImage: coverImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(max(1.12, tuning.scale))
                    .frame(width: targetSize.width, height: targetSize.height)
                    .clipped()
                    .blur(radius: max(18.0, blur), opaque: true)
                    .layerEffect(
                        ShaderLibrary.backgroundWarp(
                            .float2(targetSize),
                            .float(Float(t * 0.65)),
                            .float(warpStrength),
                            .float(freq)
                        ),
                        maxSampleOffset: .zero
                    )
            } else {
                baseColor
            }

        case .animatedMesh:
            if #available(iOS 18.0, *) {
                AnimatedMesh(
                    theme: .fromPalette(palette),
                    isAnimating: shouldAnimate,
                    speed: tuning.speed,
                    drift: tuning.drift,
                    hueAmount: 0.08 * min(1.5, max(0.0, tuning.drift))
                )
                .frame(width: w + pad * 2, height: h + pad * 2)
                .blur(radius: blur * 0.25, opaque: true)
            } else {
                LinearGradient(
                    colors: [color(from: palette.rawTL), color(from: palette.rawBR)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: w + pad * 2, height: h + pad * 2)
            }

        case .rotatingLayers:
            if let coverImage {
                let a1 = t * 0.11
                let a2 = -t * 0.085 + 2.1
                let a3 = t * 0.065 + 4.0

                ZStack {
                    Image(uiImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: diag * 1.38 + pad * 2, height: diag * 1.38 + pad * 2)
                        .rotationEffect(.radians(a1))
                        .offset(
                            x: sin(t * 0.19) * w * 0.09 * tuning.drift,
                            y: cos(t * 0.15) * h * 0.06 * tuning.drift
                        )

                    if tuning.layer2Opacity > 0.01 {
                        Image(uiImage: coverImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: diag * 1.02 + pad, height: diag * 1.02 + pad)
                            .rotationEffect(.radians(a2))
                            .offset(
                                x: -w * 0.14 + cos(t * 0.17) * w * 0.14 * tuning.drift,
                                y: -h * 0.14 + sin(t * 0.14) * h * 0.09 * tuning.drift
                            )
                            .opacity(tuning.layer2Opacity)
                            .blendMode(tuning.layerBlend.blendMode)
                    }

                    if tuning.layer3Opacity > 0.01 {
                        Image(uiImage: coverImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: diag * 0.96 + pad, height: diag * 0.96 + pad)
                            .rotationEffect(.radians(a3))
                            .offset(
                                x: w * 0.14 + sin(t * 0.13 + 1.2) * w * 0.13 * tuning.drift,
                                y: h * 0.16 + cos(t * 0.16 + 0.7) * h * 0.09 * tuning.drift
                            )
                            .opacity(tuning.layer3Opacity)
                            .blendMode(tuning.layerBlend.blendMode)
                    }
                }
                .frame(width: w + pad * 2, height: h + pad * 2)
                .clipped()
                .blur(radius: blur, opaque: true)
            } else {
                baseColor
            }

        case .staticBlurred:
            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(max(1.05, tuning.scale))
                    .frame(width: w + pad * 2, height: h + pad * 2)
                    .clipped()
                    .blur(radius: blur, opaque: true)
            } else {
                baseColor
            }

        case .verticalMelt:
            let topC = color(from: palette.rawTL, factor: 0.92)
            let midC = color(from: palette.rawTR, factor: 0.85)
            let botC = color(from: palette.rawBL, factor: 0.82)
            let endC = color(from: palette.rawBR, factor: 0.74)

            ZStack {
                LinearGradient(
                    colors: [topC, midC, botC, endC],
                    startPoint: .top,
                    endPoint: .bottom
                )
                if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(max(1.12, tuning.scale))
                        .frame(width: w + pad * 2, height: h + pad * 2)
                        .clipped()
                        .blur(radius: max(blur, 44.0), opaque: true)
                        .opacity(tuning.layer2Opacity)
                        .blendMode(tuning.layerBlend.blendMode)
                }
            }
            .frame(width: w + pad * 2, height: h + pad * 2)

        case .cornerGradient:
            let tl = color(from: palette.rawTL)
            let tr = color(from: palette.rawTR)
            let bl = color(from: palette.rawBL)
            let br = color(from: palette.rawBR)

            ZStack {
                LinearGradient(colors: [tl, br], startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(colors: [tr, bl], startPoint: .topTrailing, endPoint: .bottomLeading)
                    .opacity(max(0.35, tuning.layer2Opacity))
                    .blendMode(tuning.layerBlend.blendMode)
                if tuning.layer3Opacity > 0.01 {
                    RadialGradient(
                        colors: [color(from: palette.rawHi).opacity(tuning.layer3Opacity), .clear],
                        center: UnitPoint(
                            x: 0.5 + sin(t * 0.22) * 0.22 * tuning.drift,
                            y: 0.45 + cos(t * 0.18) * 0.20 * tuning.drift
                        ),
                        startRadius: 20,
                        endRadius: max(w, h) * 0.85
                    )
                }
            }
            .frame(width: w + pad * 2, height: h + pad * 2)
            .blur(radius: max(blur * 0.55, 24.0), opaque: true)

        case .softAura:
            let c1 = color(from: palette.rawTL)
            let c2 = color(from: palette.rawTR)
            let c3 = color(from: palette.rawBL)
            let c4 = color(from: palette.rawBR)

            ZStack {
                baseColor
                Circle()
                    .fill(c1)
                    .frame(width: max(w, h) * 0.95 * tuning.scale)
                    .offset(x: -w * 0.25 + sin(t * 0.21) * w * 0.18 * tuning.drift, y: -h * 0.22 + cos(t * 0.17) * h * 0.14 * tuning.drift)
                Circle()
                    .fill(c2)
                    .frame(width: max(w, h) * 0.90 * tuning.scale)
                    .offset(x: w * 0.28 + cos(t * 0.19) * w * 0.16 * tuning.drift, y: -h * 0.14 + sin(t * 0.16) * h * 0.12 * tuning.drift)
                    .opacity(max(0.4, tuning.layer2Opacity))
                    .blendMode(tuning.layerBlend.blendMode)
                Circle()
                    .fill(c3)
                    .frame(width: max(w, h) * 0.92 * tuning.scale)
                    .offset(x: -w * 0.20 + cos(t * 0.15) * w * 0.15 * tuning.drift, y: h * 0.26 + sin(t * 0.18) * h * 0.12 * tuning.drift)
                    .opacity(max(0.4, tuning.layer3Opacity))
                    .blendMode(tuning.layerBlend.blendMode)
                Circle()
                    .fill(c4)
                    .frame(width: max(w, h) * 0.85 * tuning.scale)
                    .offset(x: w * 0.24 + sin(t * 0.14) * w * 0.15 * tuning.drift, y: h * 0.22 + cos(t * 0.20) * h * 0.12 * tuning.drift)
                    .opacity(0.65)
            }
            .frame(width: w + pad * 2, height: h + pad * 2)
            .blur(radius: max(blur, 65.0), opaque: true)

        case .solidTint:
            let avgR = (palette.rawTL.r + palette.rawTR.r + palette.rawBL.r + palette.rawBR.r) / 4.0
            let avgG = (palette.rawTL.g + palette.rawTR.g + palette.rawBL.g + palette.rawBR.g) / 4.0
            let avgB = (palette.rawTL.b + palette.rawTR.b + palette.rawBL.b + palette.rawBR.b) / 4.0
            Color(red: avgR / 255.0, green: avgG / 255.0, blue: avgB / 255.0)
                .frame(width: w + pad * 2, height: h + pad * 2)
        }
    }
}

/// Tactile Apple Music press animation for transport buttons
struct TactileScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.86

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// Original solid white Play capsule button with subtle vibrancy on the inner icon and label only.
struct VibrantPlayPillButton: View {
    let title: String
    var height: CGFloat = 48
    var horizontalPadding: CGFloat = 26
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Capsule(style: .continuous)
                    .fill(Color.white)

                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                }
                .padding(.horizontal, horizontalPadding)
                .foregroundStyle(Color.black)
                .blendMode(.destinationOut)
            }
            .compositingGroup()
            .frame(minWidth: 158)
            .frame(height: height)
            .fixedSize(horizontal: true, vertical: false)
            .blendMode(.plusLighter)
            .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.94))
    }
}

/// Large solid white circular Play button for artist hero headers (no text label),
/// matching Apple Music with subtle vibrancy on the inner play arrow only.
struct VibrantPlayCircleButton: View {
    var size: CGFloat = 68
    var iconSize: CGFloat = 30
    var fillColor: Color = Color.white
    var iconTint: Color = Color.black
    var accessibilityLabel: String = "Reproducir"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fillColor)

                Image(systemName: "play.fill")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(Color.black)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .frame(width: size, height: size)
            .blendMode(.plusLighter)
            .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.92))
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Translucent Apple Music-style circular action button using native Liquid Glass on iOS 26+
/// (zero dark-mode `.ultraThinMaterial` gray backing) with crisp legible glyph on both light & dark covers.
struct VibrantIconCircleButton: View {
    let systemName: String
    var size: CGFloat = 48
    var iconSize: CGFloat = 17
    var tint: Color = .white
    var accessibilityLabel: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if #available(iOS 26.0, *) {
                    Color.clear
                        .frame(width: size, height: size)
                        .glassEffect(.clear.interactive(), in: Circle())
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: size, height: size)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
                        )
                }

                Image(systemName: systemName)
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .blendMode(.normal)
                    .frame(width: size, height: size)
            }
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
        .accessibilityLabel(accessibilityLabel)
    }
}


/// Real-time progressive/variable blur using Apple's internal `CAFilter("variableBlur")`
/// on `UIVisualEffectView`'s `CABackdropLayer` (same technique as Apple Music & `nikstar/VariableBlur`).
/// Works seamlessly over both static images and live `AVPlayerLayer` video.
/// Uniform real-time GPU gaussian blur over live `AVPlayerLayer` video without tint overlay.
/// Drives `inputRadius` directly on `CABackdropLayer` so scrolling never flickers or leaves
/// the bottom portion of the video unblurred.
struct UniformBlurView: UIViewRepresentable {
    var maxBlurRadius: CGFloat = 24
    var progress: CGFloat

    func makeUIView(context: Context) -> UniformBlurUIView {
        UniformBlurUIView(maxBlurRadius: maxBlurRadius, progress: progress)
    }

    func updateUIView(_ uiView: UniformBlurUIView, context: Context) {
        uiView.update(maxBlurRadius: maxBlurRadius, progress: progress)
    }
}

/// Pure GPU backdrop blur that attaches a single static `gaussianBlur` CAFilter once
/// and crossfades `alpha` on scroll (`0...1`). Avoids re-assigning `backdropLayer.filters`
/// per frame, which caused flicker and unblur/reblur drops over live `AVPlayerLayer` video.
final class UniformBlurUIView: UIVisualEffectView {
    private var blurFilter: NSObject?
    private var maxBlurRadius: CGFloat
    private var currentProgress: CGFloat

    init(maxBlurRadius: CGFloat, progress: CGFloat) {
        self.maxBlurRadius = max(1, maxBlurRadius)
        self.currentProgress = min(1, max(0, progress))
        super.init(effect: UIBlurEffect(style: .regular))
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isHidden = false
        alpha = self.currentProgress > 0.002 ? 1.0 : 0.0
        setupFilter()
        hideTintSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, let backdropLayer = subviews.first?.layer else { return }
        backdropLayer.setValue(window.traitCollection.displayScale, forKey: "scale")
        if blurFilter == nil || (backdropLayer.filters?.isEmpty ?? true) {
            setupFilter()
        }
        hideTintSubviews()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        // Avoid CAFilter crash on trait changes.
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hideTintSubviews()
        if let backdropLayer = subviews.first?.layer,
           (backdropLayer.filters?.isEmpty ?? true) {
            setupFilter()
        }
    }

    private func hideTintSubviews() {
        for subview in subviews.dropFirst() {
            subview.alpha = 0
            subview.isHidden = true
        }
    }

    private func setupFilter() {
        let filterClassName = String(bytes: [67, 65, 70, 105, 108, 116, 101, 114], encoding: .utf8) ?? "CAFilter"
        guard let filterClass = NSClassFromString(filterClassName) as? NSObject.Type else { return }
        let selector = NSSelectorFromString("filterWithType:")
        guard filterClass.responds(to: selector),
              let result = filterClass.perform(selector, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else {
            return
        }
        result.setValue("gaussianBlur", forKey: "name")
        result.setValue(true, forKey: "inputNormalizeEdges")
        result.setValue(currentProgress * maxBlurRadius, forKey: "inputRadius")
        blurFilter = result
        if let backdropLayer = subviews.first?.layer {
            backdropLayer.filters = [result]
        }
        hideTintSubviews()
    }

    func update(maxBlurRadius: CGFloat, progress: CGFloat) {
        let clampedRadius = max(1, maxBlurRadius)
        let clampedProgress = min(1, max(0, progress))

        if abs(self.maxBlurRadius - clampedRadius) > 0.5 {
            self.maxBlurRadius = clampedRadius
            setupFilter()
        }

        if abs(currentProgress - clampedProgress) > 0.002 {
            currentProgress = clampedProgress
            let targetRadius = clampedProgress * self.maxBlurRadius
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let backdropLayer = subviews.first?.layer {
                backdropLayer.setValue(targetRadius, forKeyPath: "filters.gaussianBlur.inputRadius")
            }
            // Keep blur layer fully opaque while active so it blurs the image cleanly
            // instead of overlaying a translucent foggy haze over a sharp image.
            alpha = clampedProgress > 0.002 ? 1.0 : 0.0
            CATransaction.commit()
        }
        hideTintSubviews()
    }
}

struct VariableBlurView: UIViewRepresentable {
    enum Direction {
        case blurredTopClearBottom
        case blurredBottomClearTop
    }

    var maxBlurRadius: CGFloat = 34
    var direction: Direction = .blurredBottomClearTop
    /// Normalized location (0...1 from top) where the blur begins ramping up.
    var startOffset: CGFloat = 0.0
    /// Normalized location (0...1 from top) where the blur reaches maxBlurRadius.
    var fullBlurOffset: CGFloat = 1.0

    func makeUIView(context: Context) -> VariableBlurUIView {
        VariableBlurUIView(
            maxBlurRadius: maxBlurRadius,
            direction: direction,
            startOffset: startOffset,
            fullBlurOffset: fullBlurOffset
        )
    }

    func updateUIView(_ uiView: VariableBlurUIView, context: Context) {
        uiView.update(
            maxBlurRadius: maxBlurRadius,
            direction: direction,
            startOffset: startOffset,
            fullBlurOffset: fullBlurOffset
        )
    }
}

final class VariableBlurUIView: UIVisualEffectView {
    private var maxBlurRadius: CGFloat
    private var direction: VariableBlurView.Direction
    private var startOffset: CGFloat
    private var fullBlurOffset: CGFloat

    init(maxBlurRadius: CGFloat, direction: VariableBlurView.Direction, startOffset: CGFloat, fullBlurOffset: CGFloat) {
        self.maxBlurRadius = maxBlurRadius
        self.direction = direction
        self.startOffset = startOffset
        self.fullBlurOffset = fullBlurOffset
        super.init(effect: UIBlurEffect(style: .regular))
        isUserInteractionEnabled = false
        backgroundColor = .clear
        applyVariableBlur()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Fixes visible pixelization at unblurred edge (nikstar/VariableBlur#1)
        guard let window, let backdropLayer = subviews.first?.layer else { return }
        backdropLayer.setValue(window.traitCollection.displayScale, forKey: "scale")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        // `super.traitCollectionDidChange` can crash with CAFilter on UIVisualEffectView (nikstar/VariableBlur)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Hide the UIVisualEffectView tint overlay so only pure real-time blur renders.
        for subview in subviews.dropFirst() {
            subview.alpha = 0
        }
    }

    func update(maxBlurRadius: CGFloat, direction: VariableBlurView.Direction, startOffset: CGFloat, fullBlurOffset: CGFloat) {
        guard self.maxBlurRadius != maxBlurRadius
                || self.direction != direction
                || self.startOffset != startOffset
                || self.fullBlurOffset != fullBlurOffset else {
            return
        }
        self.maxBlurRadius = maxBlurRadius
        self.direction = direction
        self.startOffset = startOffset
        self.fullBlurOffset = fullBlurOffset
        applyVariableBlur()
    }

    private func applyVariableBlur() {
        let filterClassName = String(bytes: [67, 65, 70, 105, 108, 116, 101, 114], encoding: .utf8) ?? "CAFilter"
        guard let filterClass = NSClassFromString(filterClassName) as? NSObject.Type else { return }
        let selector = NSSelectorFromString("filterWithType:")
        guard filterClass.responds(to: selector),
              let result = filterClass.perform(selector, with: "variableBlur")?.takeUnretainedValue() as? NSObject else {
            return
        }

        let gradientCG = Self.makeGradientMask(direction: direction, startOffset: startOffset, fullBlurOffset: fullBlurOffset)
        result.setValue(maxBlurRadius, forKey: "inputRadius")
        result.setValue(gradientCG, forKey: "inputMaskImage")
        result.setValue(true, forKey: "inputNormalizeEdges")

        if let backdropLayer = subviews.first?.layer {
            backdropLayer.filters = [result]
        }
        for subview in subviews.dropFirst() {
            subview.alpha = 0
        }
    }

    private static func makeGradientMask(direction: VariableBlurView.Direction, startOffset: CGFloat, fullBlurOffset: CGFloat) -> CGImage {
        let width = 1
        let height = 256
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!

        let clampedStart = min(max(startOffset, 0.0), 0.9)
        let colors: [CGColor]
        let locations: [CGFloat]
        switch direction {
        case .blurredTopClearBottom:
            // CGContext y=0 is bottom (clear); y=1 is top (full blur).
            // Smooth 32-step easeInOut ramp (matching SmoothGradient) removes Mach bands at the top edge.
            let steps = 32
            let span = max(0.01, 1.0 - clampedStart)
            var cList: [CGColor] = [UIColor.black.withAlphaComponent(0.0).cgColor]
            var lList: [CGFloat] = [0.0]
            if clampedStart > 0.001 {
                cList.append(UIColor.black.withAlphaComponent(0.0).cgColor)
                lList.append(clampedStart)
            }
            for i in 1..<steps {
                let p = Double(i) / Double(steps)
                let eased = UnitCurve.easeInOut.value(at: p)
                let alpha = CGFloat(max(0.0, min(1.0, eased)))
                cList.append(UIColor.black.withAlphaComponent(alpha).cgColor)
                lList.append(clampedStart + span * CGFloat(p))
            }
            cList.append(UIColor.black.withAlphaComponent(1.0).cgColor)
            lList.append(1.0)
            colors = cList
            locations = lList
        case .blurredBottomClearTop:
            // CGContext y=0 is bottom (full blur); y=1 is top (clear).
            // Smooth 32-step easeInOut ramp (matching SmoothGradient) eliminates Mach-band edges inside the blur itself.
            let clampedFull = min(max(fullBlurOffset, clampedStart + 0.05), 1.0)
            let fullLoc = 1.0 - clampedFull
            let endLoc = 1.0 - clampedStart
            let span = max(0.01, endLoc - fullLoc)
            let steps = 32
            var cList: [CGColor] = [UIColor.black.withAlphaComponent(1.0).cgColor]
            var lList: [CGFloat] = [0.0]
            if fullLoc > 0.001 {
                cList.append(UIColor.black.withAlphaComponent(1.0).cgColor)
                lList.append(fullLoc)
            }
            for i in 1..<steps {
                let p = Double(i) / Double(steps)
                let eased = UnitCurve.easeInOut.value(at: p)
                let alpha = CGFloat(max(0.0, min(1.0, 1.0 - eased)))
                cList.append(UIColor.black.withAlphaComponent(alpha).cgColor)
                lList.append(fullLoc + span * CGFloat(p))
            }
            cList.append(UIColor.black.withAlphaComponent(0.0).cgColor)
            lList.append(endLoc)
            if endLoc < 0.999 {
                cList.append(UIColor.black.withAlphaComponent(0.0).cgColor)
                lList.append(1.0)
            }
            colors = cList
            locations = lList
        }
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations)!
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: CGFloat(height)),
            options: []
        )
        return ctx.makeImage()!
    }
}

/// Eased linear gradient based on `raymondjavaxx/SmoothGradient` (MIT License)
/// that eliminates perceptible Mach-band / hard stop transitions using `UnitCurve`.
struct SmoothLinearGradient: ShapeStyle, View {
    let from: Gradient.Stop
    let to: Gradient.Stop
    let startPoint: UnitPoint
    let endPoint: UnitPoint
    let curve: UnitCurve
    let steps: Int

    init(
        from: Color,
        to: Color,
        startPoint: UnitPoint = .top,
        endPoint: UnitPoint = .bottom,
        curve: UnitCurve = .easeInOut,
        steps: Int = 24
    ) {
        self.init(
            from: Gradient.Stop(color: from, location: 0),
            to: Gradient.Stop(color: to, location: 1),
            startPoint: startPoint,
            endPoint: endPoint,
            curve: curve,
            steps: steps
        )
    }

    init(
        from: Gradient.Stop,
        to: Gradient.Stop,
        startPoint: UnitPoint = .top,
        endPoint: UnitPoint = .bottom,
        curve: UnitCurve = .easeInOut,
        steps: Int = 24
    ) {
        self.from = from
        self.to = to
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.curve = curve
        self.steps = max(2, steps)
    }

    func resolve(in environment: EnvironmentValues) -> LinearGradient {
        LinearGradient(
            gradient: .smooth(from: from, to: to, curve: curve, steps: steps),
            startPoint: startPoint,
            endPoint: endPoint
        )
    }
}

extension Gradient {
    static func smooth(
        from: Color,
        to: Color,
        curve: UnitCurve = .easeInOut,
        steps: Int = 24
    ) -> Gradient {
        smooth(
            from: Stop(color: from, location: 0),
            to: Stop(color: to, location: 1),
            curve: curve,
            steps: steps
        )
    }

    static func smooth(
        from: Stop,
        to: Stop,
        curve: UnitCurve = .easeInOut,
        steps: Int = 24
    ) -> Gradient {
        let count = max(2, steps)
        let c1 = UIColor(from.color)
        let c2 = UIColor(to.color)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        c1.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        c2.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)

        let stops = (0..<count).map { index -> Stop in
            let p = Double(index) / Double(count - 1)
            let v = CGFloat(curve.value(at: p))
            let color = Color(
                UIColor(
                    red: r1 + (r2 - r1) * v,
                    green: g1 + (g2 - g1) * v,
                    blue: b1 + (b2 - b1) * v,
                    alpha: a1 + (a2 - a1) * v
                )
            )
            return Stop(color: color, location: from.location + CGFloat(p) * (to.location - from.location))
        }
        return Gradient(stops: stops)
    }

    /// Seamless mask gradient: stays 100% opaque until `opaqueUntil`, then eases to clear at `clearAt`.
    static func smoothMask(
        opaqueUntil: CGFloat,
        clearAt: CGFloat = 1.0,
        curve: UnitCurve = .easeInOut,
        steps: Int = 24
    ) -> LinearGradient {
        let start = min(max(opaqueUntil, 0.0), 0.98)
        let end = min(max(clearAt, start + 0.02), 1.0)
        var allStops: [Stop] = start > 0.001 ? [Stop(color: .black, location: 0.0)] : []
        let eased = Gradient.smooth(
            from: Stop(color: .black, location: start),
            to: Stop(color: .black.opacity(0.0), location: end),
            curve: curve,
            steps: steps
        ).stops
        allStops.append(contentsOf: eased)
        if end < 1.0 {
            allStops.append(Stop(color: .black.opacity(0.0), location: 1.0))
        }
        return LinearGradient(gradient: Gradient(stops: allStops), startPoint: .top, endPoint: .bottom)
    }
}

/// Animated equalizer bars for the currently playing track
struct AnimatedEQBars: View {
    let isPlaying: Bool
    var tint: Color = .white
    @State private var animate = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            bar(minH: 4, maxH: 13, duration: 0.42, delay: 0.0)
            bar(minH: 4, maxH: 16, duration: 0.36, delay: 0.14)
            bar(minH: 4, maxH: 11, duration: 0.48, delay: 0.08)
        }
        .frame(height: 16, alignment: .bottom)
        .onAppear {
            if isPlaying { animate = true }
        }
        .onChange(of: isPlaying) { _, playing in
            animate = playing
        }
    }

    private func bar(minH: CGFloat, maxH: CGFloat, duration: Double, delay: Double) -> some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(tint)
            .frame(width: 3, height: animate ? maxH : minH)
            .animation(
                animate
                    ? .easeInOut(duration: duration).repeatForever(autoreverses: true).delay(delay)
                    : .easeOut(duration: 0.2),
                value: animate
            )
    }
}

/// Apple Music AutoMix ("Mixing"-inspired) sweeping light shimmer Crossfade label (no pill box)
struct CrossfadePulseBadge: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let period = 2.35
            let raw = now.truncatingRemainder(dividingBy: period) / period
            // Smooth eased beam sweep from left to right
            let eased = raw < 0.5 ? 2.0 * raw * raw : 1.0 - pow(-2.0 * raw + 2.0, 2.0) / 2.0
            let center = -0.30 + eased * 1.60
            let wide0 = max(0.0, min(1.0, center - 0.34))
            let wide1 = max(0.0, min(1.0, center))
            let wide2 = max(0.0, min(1.0, center + 0.34))
            let core0 = max(0.0, min(1.0, center - 0.14))
            let core1 = max(0.0, min(1.0, center))
            let core2 = max(0.0, min(1.0, center + 0.14))
            let breath = 0.5 - 0.5 * cos((now.truncatingRemainder(dividingBy: 2.0) / 2.0) * 2.0 * .pi)
            let labelScale = 1.0 + 0.018 * breath

            ZStack {
                // Base translucent frosted text
                Text("Crossfade")
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.22)
                    .foregroundStyle(Color.white.opacity(0.42))

                // Soft wide glow sweep
                Text("Crossfade")
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.22)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: wide0),
                                .init(color: .white, location: wide1),
                                .init(color: .clear, location: wide2)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .blur(radius: 1.4)

                // Crisp bright core sweep
                Text("Crossfade")
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.22)
                    .foregroundStyle(Color.white)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: core0),
                                .init(color: .white, location: core1),
                                .init(color: .clear, location: core2)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
            }
            .scaleEffect(labelScale)
            .shadow(color: Color.white.opacity(0.22 + 0.24 * breath), radius: 5, x: 0, y: 0)
        }
        .fixedSize()
        .allowsHitTesting(false)
    }
}

enum AirPlayPickerBridge {
    private static let sharedPicker: AVRoutePickerView = {
        let p = AVRoutePickerView(frame: CGRect(x: -2000, y: -2000, width: 44, height: 44))
        p.alpha = 0.01
        p.prioritizesVideoDevices = false
        p.isHidden = false
        return p
    }()

    @MainActor
    static func present() {
        if sharedPicker.superview == nil,
           let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
           let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            window.addSubview(sharedPicker)
        }
        if let btn = sharedPicker.subviews.compactMap({ $0 as? UIButton }).first {
            btn.sendActions(for: .touchUpInside)
        } else {
            for sub in sharedPicker.subviews {
                if let btn = sub.subviews.compactMap({ $0 as? UIButton }).first {
                    btn.sendActions(for: .touchUpInside)
                    break
                }
            }
        }
    }
}

struct AirPlayButton: UIViewRepresentable {
    var tintColor: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = UIColor(red: 0.039, green: 0.518, blue: 1.0, alpha: 1.0)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
    }
}

enum SystemVolumeBridge {
    private static let sharedView: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        v.alpha = 0.01
        v.clipsToBounds = true
        return v
    }()

    @MainActor
    static func setVolume(_ value: Float) {
        let clamped = max(0.0, min(1.0, value))
        if sharedView.superview == nil,
           let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
           let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            window.addSubview(sharedView)
        }
        if let slider = sharedView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            slider.value = clamped
        }
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = UIColor.white
        view.showsVolumeSlider = true
        // Clear thumb for sleek Apple Music bar appearance
        let thumb = UIImage()
        view.setVolumeThumbImage(thumb, for: .normal)
        view.setMinimumVolumeSliderImage(nil, for: .normal)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        uiView.tintColor = UIColor.white
        uiView.transform = CGAffineTransform(scaleX: 1.0, y: 1.75)
    }
}

struct ProfileAvatarView: View {
    let image: UIImage?
    let name: String
    var size: CGFloat = 44

    var body: some View {
        let inner = Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.92))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())

        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            inner
                .background(Color.primary.opacity(0.06), in: Circle())
                .glassEffect(.regular.interactive(), in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.32), .white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                )
        } else {
            inner
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
                )
        }
        #else
        inner
            .background(.ultraThinMaterial, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
            )
        #endif
    }
}

/// Large hero album card matching `.am-card` in index.html
struct HeroAlbumCardView: View {
    let node: CatalogNode
    var width: CGFloat = 278

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedCoverImage(url: node.cardCoverURL, fallbackURLs: node.candidateCoverURLs(preferLarge: true), cornerRadius: 10)
                .frame(width: width, height: width)

            // Bottom progressive dark gradient overlay for overlay typography
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.28), location: 0.45),
                    .init(color: .black.opacity(0.82), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: width * 0.48)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))

            VStack(alignment: .leading, spacing: 2) {
                Text(node.displayTitle)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(artistSubtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 15)
        }
        .frame(width: width, height: width)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .circular))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 8)
    }

    private var artistSubtitle: String {
        "Ariana Grande"
    }
}

/// Compact square card matching `.collab-card` in index.html
struct CollectionCardView: View {
    let node: CatalogNode
    var width: CGFloat = 166
    var useVibrancy: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            CachedCoverImage(url: node.cardCoverURL, fallbackURLs: node.candidateCoverURLs(preferLarge: false), cornerRadius: 8)
                .frame(width: width, height: width)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .circular)
                        .strokeBorder(.white.opacity(0.07), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)

            if useVibrancy {
                Text(node.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.92))
                    .blendMode(.plusLighter)

                if let year = node.year, !year.isEmpty {
                    Text(year)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.58))
                        .vibrantSecondary(.plusLighter)
                        .lineLimit(1)
                }
            } else {
                Text(node.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                if let year = node.year, !year.isEmpty {
                    Text(year)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

/// 16:9 video card matching `.video-card-art` in index.html
struct VideoCardView: View {
    let video: VideoNode
    var width: CGFloat = 232

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                CachedCoverImage(url: video.bestCoverURL, cornerRadius: 8, placeholderIcon: "film")
                    .frame(width: width, height: width * 0.5625)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .circular)
                            .strokeBorder(.white.opacity(0.07), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)

                Image(systemName: "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(8)
            }

            Text(video.title)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.primary)

            if let year = video.year, !year.isEmpty {
                Text(year)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

struct TrackMenuContent: View {
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.openURL) private var openURL

    let track: PlayableTrack
    let player: AudioPlayerManager
    var onPlay: () -> Void
    var onAddToPlaylist: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil
    var showPlayAction: Bool = true

    var body: some View {
        // Top quick-action icon row rendered natively in Liquid Glass on iOS 26/27 (matches Apple Music!)
        ControlGroup {
            Button {
                userStore.toggleFavorite(track.id)
            } label: {
                Label(
                    userStore.isFavorite(track.id)
                        ? userStore.t("Deshacer", "Undo", "Desfazer")
                        : userStore.t("Favorito", "Favorite", "Favorito"),
                    systemImage: userStore.isFavorite(track.id) ? "star.slash.fill" : "star"
                )
            }

            if let shareURL = track.shareableURL {
                ShareLink(item: shareURL, message: Text("\(track.title) — \(track.artist)")) {
                    Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
                }
            }

            if track.code != "yt", (track.downloadURL ?? track.streamURL) != nil {
                Button {
                    YouTubeDirectDownloader.shared.downloadBabydollTrack(track)
                } label: {
                    Label(userStore.t("Descargar", "Download", "Baixar"), systemImage: "arrow.down.circle")
                }
            } else if track.code == "yt" {
                Button {
                    YouTubeDirectDownloader.shared.downloadAndShare(track: track)
                } label: {
                    Label(userStore.t("Descargar", "Download", "Baixar"), systemImage: "arrow.down.circle")
                }
            }
        }
        .symbolVariant(.fill)
        .tint(.primary)

        Section {
            if showPlayAction {
                Button(action: onPlay) {
                    Label(userStore.t("Reproducir", "Play", "Tocar"), systemImage: "play.fill")
                }
            }

            Button {
                player.playShuffled(list: [track] + player.queue.filter { $0.id != track.id },
                                    source: player.queueSourceName, artistOnly: player.currentArtistOnly)
            } label: {
                Label(userStore.t("Aleatorio", "Shuffle", "Aleatório"), systemImage: "shuffle")
            }

            Button {
                player.playNextInQueue(track)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: {
                Label(
                    userStore.t("Reproducir siguiente", "Play Next", "Tocar a seguir"),
                    systemImage: "text.line.first.and.arrowtriangle.forward"
                )
            }

            Button {
                player.appendToQueue(track)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: {
                Label(
                    userStore.t("Añadir a la cola", "Add to Queue", "Adicionar à fila"),
                    systemImage: "text.append"
                )
            }
        }

        Section {
            if let onAddToPlaylist {
                Button(action: onAddToPlaylist) {
                    Label(
                        userStore.t("Añadir a playlist", "Add to Playlist", "Adicionar à Playlist"),
                        systemImage: "text.badge.plus"
                    )
                }
            }

            if !track.isMusicVideo && !(player.currentTrack?.id == track.id && player.isNextTrackVideo) {
                Button {
                    userStore.crossfadeEnabled.toggle()
                } label: {
                    Label {
                        Text(
                            userStore.crossfadeEnabled
                                ? "Crossfade: \(Int(userStore.crossfadeDuration)) s"
                                : userStore.t("Crossfade: Apagado", "Crossfade: Off", "Crossfade: Desligado")
                        )
                    } icon: {
                        Image(uiImage: CrossfadeMenuIcon.image)
                    }
                }
            }
        }

        Section {
            let isHidden = userStore.isTrackIDNotRecommended(track.id)
            Button {
                userStore.toggleNotRecommendedTrack(track)
            } label: {
                Label(
                    isHidden
                        ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                        : (track.isMusicVideo
                            ? userStore.t("No recomendar este video", "Suggest Less Like This Video", "Sugerir menos este vídeo")
                            : userStore.t("No recomendar esta canción", "Suggest Less Like This", "Sugerir menos esta música")),
                    systemImage: isHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                )
            }
        }

        if let onRemoveFromPlaylist {
            Section {
                Button(role: .destructive, action: onRemoveFromPlaylist) {
                    Label {
                        Text(userStore.t("Quitar de la playlist", "Remove from Playlist", "Remover da playlist"))
                    } icon: {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(.red)
                }
                .tint(.red)
            }
        }
    }
}

/// Native Apple Music-style explicit content badge (`e.square.fill`).
struct ExplicitBadge: View {
    var useVibrancy: Bool = false
    var size: CGFloat = 10.5
    var body: some View {
        Image(systemName: "e.square.fill")
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(useVibrancy ? Color.white.opacity(0.62) : Color.secondary)
            .offset(y: 0.6)
            .queueFade()
            .vibrantSecondary(useVibrancy ? .plusLighter : .normal)
            .accessibilityLabel("Explícito")
    }
}


// MARK: - Native UIKit Context Menu Overlay (eliminates SwiftUI double-text lift ghosting)

private struct TrackContextPreviewCard: View {
    let track: PlayableTrack
    let useVibrancy: Bool

    var body: some View {
        let albumSubtitle = YouTubeMusicService.displayAlbumName(for: track.collectionTitle)
        HStack(alignment: .center, spacing: 14) {
            CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 11)
                .frame(width: 82, height: 82)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 4) {
                    Text(track.title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(useVibrancy ? Color.white : Color.primary)
                        .lineLimit(1)
                    if track.isExplicit == true {
                        ExplicitBadge(useVibrancy: false, size: 11)
                    }
                }
                Text(track.artist)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(useVibrancy ? Color.white.opacity(0.76) : Color.secondary)
                    .lineLimit(1)
                if !albumSubtitle.isEmpty {
                    Text(albumSubtitle)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(useVibrancy ? Color.white.opacity(0.56) : Color.secondary.opacity(0.85))
                        .lineLimit(2)
                        .padding(.top, 1)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(width: 340, alignment: .leading)
        .background(
            useVibrancy
                ? Color(red: 0.13, green: 0.13, blue: 0.14)
                : Color(.secondarySystemGroupedBackground)
        )
    }
}

private struct NativeTrackContextMenuOverlay: UIViewRepresentable {
    let track: PlayableTrack
    let player: AudioPlayerManager
    let userStore: UserStore
    let useVibrancy: Bool
    let onTap: () -> Void
    let onAddToPlaylist: (() -> Void)?
    let onRemoveFromPlaylist: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PassTrailingMenuView {
        let view = PassTrailingMenuView()
        view.backgroundColor = .clear
        let interaction = UIContextMenuInteraction(delegate: context.coordinator)
        view.addInteraction(interaction)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: PassTrailingMenuView, context: Context) {
        context.coordinator.parent = self
    }

    final class PassTrailingMenuView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            // Let the trailing "..." SwiftUI Menu button receive taps directly
            if point.x >= bounds.width - 44 {
                return nil
            }
            return super.hitTest(point, with: event)
        }
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var parent: NativeTrackContextMenuOverlay

        init(parent: NativeTrackContextMenuOverlay) {
            self.parent = parent
        }

        @objc func handleTap() {
            parent.onTap()
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            let p = parent
            let track = p.track
            let player = p.player
            let userStore = p.userStore
            let useVibrancy = p.useVibrancy

            return UIContextMenuConfiguration(
                identifier: nil,
                previewProvider: {
                    let previewView = TrackContextPreviewCard(track: track, useVibrancy: useVibrancy)
                    let host = UIHostingController(rootView: previewView)
                    host.view.backgroundColor = .clear
                    let targetWidth: CGFloat = 340
                    let targetSize = host.view.systemLayoutSizeFitting(
                        CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
                        withHorizontalFittingPriority: .required,
                        verticalFittingPriority: .fittingSizeLevel
                    )
                    host.preferredContentSize = CGSize(width: targetWidth, height: max(114, targetSize.height))
                    return host
                },
                actionProvider: { _ in
                    var children: [UIMenuElement] = []

                    // 1. Top compact icon row (Favorite/Undo, Share, Download)
                    let isFav = userStore.isFavorite(track.id)
                    var quickActions: [UIAction] = [
                        UIAction(
                            title: isFav
                                ? userStore.t("Deshacer", "Undo", "Desfazer")
                                : userStore.t("Favorito", "Favorite", "Favorito"),
                            image: UIImage(systemName: isFav ? "star.slash.fill" : "star.fill")
                        ) { _ in
                            userStore.toggleFavorite(track.id)
                        }
                    ]

                    if let shareURL = track.shareableURL {
                        quickActions.append(
                            UIAction(
                                title: userStore.t("Compartir", "Share", "Compartilhar"),
                                image: UIImage(systemName: "square.and.arrow.up")
                            ) { _ in
                                let items: [Any] = ["\(track.title) — \(track.artist)", shareURL]
                                let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
                                if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                                   let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                                    var top = root
                                    while let presented = top.presentedViewController { top = presented }
                                    activity.popoverPresentationController?.sourceView = top.view
                                    top.present(activity, animated: true)
                                }
                            }
                        )
                    }

                    if track.code != "yt", (track.downloadURL ?? track.streamURL) != nil {
                        quickActions.append(
                            UIAction(
                                title: userStore.t("Descargar", "Download", "Baixar"),
                                image: UIImage(systemName: "arrow.down.circle.fill")
                            ) { _ in
                                YouTubeDirectDownloader.shared.downloadBabydollTrack(track)
                            }
                        )
                    } else if track.code == "yt" {
                        quickActions.append(
                            UIAction(
                                title: userStore.t("Descargar", "Download", "Baixar"),
                                image: UIImage(systemName: "arrow.down.circle.fill")
                            ) { _ in
                                YouTubeDirectDownloader.shared.downloadAndShare(track: track)
                            }
                        )
                    }

                    let quickMenu = UIMenu(title: "", options: .displayInline, children: quickActions)
                    quickMenu.preferredElementSize = .small
                    children.append(quickMenu)

                    // 2. Playback actions
                    let playbackActions: [UIAction] = [
                        UIAction(
                            title: userStore.t("Reproducir", "Play", "Tocar"),
                            image: UIImage(systemName: "play.fill")
                        ) { _ in
                            p.onTap()
                        },
                        UIAction(
                            title: userStore.t("Aleatorio", "Shuffle", "Aleatório"),
                            image: UIImage(systemName: "shuffle")
                        ) { _ in
                            player.playShuffled(
                                list: [track] + player.queue.filter { $0.id != track.id },
                                source: player.queueSourceName,
                                artistOnly: player.currentArtistOnly
                            )
                        },
                        UIAction(
                            title: userStore.t("Reproducir siguiente", "Play Next", "Tocar a seguir"),
                            image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
                        ) { _ in
                            player.playNextInQueue(track)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        },
                        UIAction(
                            title: userStore.t("Añadir a la cola", "Add to Queue", "Adicionar à fila"),
                            image: UIImage(systemName: "text.append")
                        ) { _ in
                            player.appendToQueue(track)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    ]
                    children.append(UIMenu(title: "", options: .displayInline, children: playbackActions))

                    // 3. Playlist & Crossfade
                    var libraryActions: [UIAction] = []
                    if let onAddToPlaylist = p.onAddToPlaylist {
                        libraryActions.append(
                            UIAction(
                                title: userStore.t("Añadir a playlist", "Add to Playlist", "Adicionar à Playlist"),
                                image: UIImage(systemName: "text.badge.plus")
                            ) { _ in
                                onAddToPlaylist()
                            }
                        )
                    }
                    if !track.isMusicVideo && !(player.currentTrack?.id == track.id && player.isNextTrackVideo) {
                        libraryActions.append(
                            UIAction(
                                title: userStore.crossfadeEnabled
                                    ? "Crossfade: \(Int(userStore.crossfadeDuration)) s"
                                    : userStore.t("Crossfade: Apagado", "Crossfade: Off", "Crossfade: Desligado"),
                                image: CrossfadeMenuIcon.image
                            ) { _ in
                                userStore.crossfadeEnabled.toggle()
                            }
                        )
                    }
                    if !libraryActions.isEmpty {
                        children.append(UIMenu(title: "", options: .displayInline, children: libraryActions))
                    }

                    // 4. Suggest less / Recommend again
                    let isHidden = userStore.isTrackIDNotRecommended(track.id)
                    let feedbackAction = UIAction(
                        title: isHidden
                            ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                            : (track.isMusicVideo
                                ? userStore.t("No recomendar este video", "Suggest Less Like This Video", "Sugerir menos este vídeo")
                                : userStore.t("No recomendar esta canción", "Suggest Less Like This", "Sugerir menos esta música")),
                        image: UIImage(systemName: isHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    ) { _ in
                        userStore.toggleNotRecommendedTrack(track)
                    }
                    children.append(UIMenu(title: "", options: .displayInline, children: [feedbackAction]))

                    // 5. Optional destructive remove from playlist
                    if let onRemoveFromPlaylist = p.onRemoveFromPlaylist {
                        let removeAction = UIAction(
                            title: userStore.t("Quitar de la playlist", "Remove from Playlist", "Remover da playlist"),
                            image: UIImage(systemName: "trash"),
                            attributes: .destructive
                        ) { _ in
                            onRemoveFromPlaylist()
                        }
                        children.append(UIMenu(title: "", options: .displayInline, children: [removeAction]))
                    }

                    return UIMenu(title: "", children: children)
                }
            )
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            guard let view = interaction.view else { return nil }
            let params = UIPreviewParameters()
            params.backgroundColor = .clear
            params.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: 12)
            return UITargetedPreview(view: view, parameters: params)
        }
    }
}

struct TrackRowView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore

    let track: PlayableTrack
    var indexNumber: Int? = nil
    var showArtwork: Bool = false
    var useVibrancy: Bool = false
    var onAddToPlaylist: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil
    var onTap: () -> Void

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            if showArtwork {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(
                            useVibrancy
                                ? Color.white.opacity(userStore.isFavorite(track.id) ? 0.60 : 0.0)
                                : Color(red: 1.0, green: 0.84, blue: 0.04).opacity(userStore.isFavorite(track.id) ? 1.0 : 0.0)
                        )
                        .blendMode(useVibrancy ? .plusLighter : .normal)
                        .frame(width: 12, alignment: .center)

                    CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                        .frame(width: track.isMusicVideo ? 86 : 48, height: 48)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            } else if let indexNumber {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(
                            useVibrancy
                                ? Color.white.opacity(userStore.isFavorite(track.id) ? 0.60 : 0.0)
                                : Color(red: 1.0, green: 0.84, blue: 0.04).opacity(userStore.isFavorite(track.id) ? 1.0 : 0.0)
                        )
                        .blendMode(useVibrancy ? .plusLighter : .normal)
                        .frame(width: 12, alignment: .center)
                    Text("\(indexNumber)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .vibrantSecondary(.plusLighter)
                        .frame(width: 22, alignment: .center)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                if useVibrancy {
                    HStack(spacing: 6) {
                        if track.isMusicVideo {
                            Image(systemName: "music.note.tv")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.62))
                                .vibrantSecondary(.plusLighter)
                        }
                        Text(track.title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(.white.opacity(0.92))
                            .blendMode(.plusLighter)
                            .lineLimit(1)
                        if track.isExplicit == true {
                            ExplicitBadge(useVibrancy: true)
                        }
                    }

                    Text(track.artist)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.58))
                        .vibrantSecondary(.plusLighter)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        if track.isMusicVideo {
                            Image(systemName: "music.note.tv")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(track.title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if track.isExplicit == true {
                            ExplicitBadge(useVibrancy: false)
                        }
                    }

                    Text(track.artist)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)



            if isCurrent {
                AnimatedEQBars(isPlaying: player.isPlaying, tint: .white.opacity(0.62))
                    .blendMode(.plusLighter)
                    .frame(height: 14)
            }

            if !track.formattedDuration.isEmpty {
                if useVibrancy {
                    Text(track.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.58))
                        .vibrantSecondary(.plusLighter)
                } else {
                    Text(track.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(useVibrancy ? Color.white.opacity(0.62) : Color.secondary)
                .vibrantSecondary(useVibrancy ? .plusLighter : .normal)
                .frame(width: 36, height: 36)
                .overlay {
                    Menu {
                        TrackMenuContent(
                            track: track,
                            player: player,
                            onPlay: onTap,
                            onAddToPlaylist: onAddToPlaylist,
                            onRemoveFromPlaylist: onRemoveFromPlaylist
                        )
                    } label: {
                        Color.clear
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .tint(.primary)
                }
        }
        .contentShape(Rectangle())
        .overlay {
            NativeTrackContextMenuOverlay(
                track: track,
                player: player,
                userStore: userStore,
                useVibrancy: useVibrancy,
                onTap: onTap,
                onAddToPlaylist: onAddToPlaylist,
                onRemoveFromPlaylist: onRemoveFromPlaylist
            )
        }
        .padding(.vertical, 5)
    }
}

struct PlaylistPickerSheet: View {
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.dismiss) private var dismiss

    let track: PlayableTrack
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(
                            userStore.t("Nueva playlist...", "New playlist...", "Nova playlist..."),
                            text: $newName
                        )
                        Button(userStore.t("Crear", "Create", "Criar")) {
                            userStore.createPlaylist(name: newName, initialTrackID: track.id)
                            newName = ""
                            dismiss()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section(userStore.t("Tus playlists", "Your playlists", "Suas playlists")) {
                    if userStore.playlists.isEmpty {
                        Text(userStore.t("Aún no tienes playlists.", "No playlists yet.", "Você ainda não tem playlists."))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(userStore.playlists) { playlist in
                            Button {
                                userStore.addTrack(track.id, to: playlist.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "music.note.list")
                                        .foregroundStyle(.primary)
                                    Text(playlist.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if playlist.trackIDs.contains(track.id) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.primary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(userStore.t("Agregar a Playlist", "Add to Playlist", "Adicionar à Playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(userStore.t("Cerrar", "Close", "Fechar")) { dismiss() }
                }
            }
        }
    }
}

/// Faithful UIKit port of LNPopupController's `_LNPopupTitlesPagingController.m`
/// (UIPageViewControllerTransitionStyleScroll, interPageSpacing: 8, decelerationRate: .fast,
/// edge effects hidden on iOS 26, haptic feedback on page snap, adjacent track previews).
private final class MiniPlayerTrackPageVC: UIViewController {
    let track: PlayableTrack
    let queueIndex: Int
    let isInline: Bool

    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private var loadTask: Task<Void, Never>?

    init(track: PlayableTrack, queueIndex: Int, isInline: Bool) {
        self.track = track
        self.queueIndex = queueIndex
        self.isInline = isInline
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let coverSize: CGFloat = 30
        let coverRadius: CGFloat = 6

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = coverRadius
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = UIColor.secondarySystemFill
        imageView.image = UIImage(systemName: "music.note")
        imageView.tintColor = .secondaryLabel

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.numberOfLines = 1
        titleLabel.text = track.title

        artistLabel.translatesAutoresizingMaskIntoConstraints = false
        artistLabel.font = UIFont.preferredFont(forTextStyle: .caption2)
        artistLabel.textColor = .secondaryLabel
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.numberOfLines = 1
        artistLabel.text = track.artist

        let textStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.alignment = .fill
        textStack.distribution = .fill

        let hStack = UIStackView(arrangedSubviews: [imageView, textStack])
        hStack.translatesAutoresizingMaskIntoConstraints = false
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = isInline ? 9 : 10

        view.addSubview(hStack)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: coverSize),
            imageView.heightAnchor.constraint(equalToConstant: coverSize),
            hStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            hStack.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor),
            hStack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
        ])

        loadArtwork()
    }

    private func loadArtwork() {
        let candidates = [track.thumbURL, track.coverURL].compactMap { $0 }
        guard !candidates.isEmpty else { return }
        for url in candidates {
            if let cached = ImageCache.shared.image(for: url) {
                imageView.image = cached
                return
            }
        }
        loadTask = Task { [weak self] in
            guard let img = await ImageCache.shared.loadFirstAvailable(urls: candidates) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                UIView.transition(with: self.imageView, duration: 0.18, options: .transitionCrossDissolve) {
                    self.imageView.image = img
                }
            }
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return UIFont(descriptor: desc, size: pointSize)
    }
}

private final class MiniPlayerPagingController: UIPageViewController,
    UIPageViewControllerDataSource,
    UIPageViewControllerDelegate,
    UIScrollViewDelegate,
    UIGestureRecognizerDelegate {

    var queue: [PlayableTrack] = []
    var currentIndex: Int = 0
    var currentTrackID: String?
    var repeatAll: Bool = false
    var isInline: Bool = false
    var onSelectIndex: ((Int) -> Void)?
    var onOpenNowPlaying: (() -> Void)?

    private weak var internalScrollView: UIScrollView?
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var lastSyncedTrackID: String?
    private var lastSyncedIndex: Int = -1
    private var lastSyncedInline: Bool = false
    private var lastSyncedCoverKey: String?

    init() {
        super.init(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: CGFloat(8)]
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var navigationController: UINavigationController? { nil }
    override var splitViewController: UISplitViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        delegate = self
        dataSource = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        let verticalPan = UIPanGestureRecognizer(target: self, action: #selector(handleVerticalPan(_:)))
        verticalPan.delegate = self
        verticalPan.cancelsTouchesInView = false
        view.addGestureRecognizer(verticalPan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if internalScrollView == nil, let sv = view.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
            internalScrollView = sv
            sv.delegate = self
            sv.decelerationRate = .fast
            sv.showsHorizontalScrollIndicator = false
            sv.showsVerticalScrollIndicator = false
            sv.clipsToBounds = true
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                sv.topEdgeEffect.isHidden = true
                sv.leftEdgeEffect.isHidden = true
                sv.bottomEdgeEffect.isHidden = true
                sv.rightEdgeEffect.isHidden = true
            }
            #endif
        }
    }

    func sync(queue: [PlayableTrack], currentIndex: Int, currentTrack: PlayableTrack?, repeatAll: Bool, isInline: Bool) {
        self.queue = queue
        self.currentIndex = currentIndex
        self.currentTrackID = currentTrack?.id
        self.repeatAll = repeatAll
        self.isInline = isInline

        let canPage = queue.count > 1
        dataSource = canPage ? self : nil

        let currentCoverKey = currentTrack?.coverURL?.absoluteString ?? currentTrack?.thumbURL?.absoluteString
        let needsReplace =
            lastSyncedTrackID != currentTrack?.id ||
            lastSyncedIndex != currentIndex ||
            lastSyncedInline != isInline ||
            lastSyncedCoverKey != currentCoverKey ||
            viewControllers?.isEmpty != false

        guard needsReplace, let currentTrack else { return }
        lastSyncedTrackID = currentTrack.id
        lastSyncedIndex = currentIndex
        lastSyncedInline = isInline
        lastSyncedCoverKey = currentCoverKey

        let page = MiniPlayerTrackPageVC(track: currentTrack, queueIndex: currentIndex, isInline: isInline)
        setViewControllers([page], direction: .forward, animated: false, completion: nil)
    }

    private func adjacentIndex(from idx: Int, offset: Int) -> Int? {
        guard queue.count > 1 else { return nil }
        let target = idx + offset
        if target >= 0 && target < queue.count {
            return target
        }
        if offset > 0 {
            return 0
        }
        if offset < 0 && repeatAll {
            return queue.count - 1
        }
        return nil
    }

    // MARK: - UIPageViewControllerDataSource
    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? MiniPlayerTrackPageVC,
              let prevIdx = adjacentIndex(from: current.queueIndex, offset: -1) else {
            return nil
        }
        return MiniPlayerTrackPageVC(track: queue[prevIdx], queueIndex: prevIdx, isInline: isInline)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? MiniPlayerTrackPageVC,
              let nextIdx = adjacentIndex(from: current.queueIndex, offset: 1) else {
            return nil
        }
        return MiniPlayerTrackPageVC(track: queue[nextIdx], queueIndex: nextIdx, isInline: isInline)
    }

    // MARK: - UIPageViewControllerDelegate
    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let newCurrent = viewControllers?.first as? MiniPlayerTrackPageVC else { return }
        lastSyncedTrackID = newCurrent.track.id
        lastSyncedIndex = newCurrent.queueIndex
        currentIndex = newCurrent.queueIndex
        currentTrackID = newCurrent.track.id
        onSelectIndex?(newCurrent.queueIndex)
    }

    // MARK: - UIScrollViewDelegate (matches _LNPopupTitlesPagingController.m)
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        scrollView.isUserInteractionEnabled = false
        if !decelerate {
            haptic.impactOccurred()
            scrollView.isUserInteractionEnabled = true
        }
    }

    func scrollViewWillBeginDecelerating(_ scrollView: UIScrollView) {
        haptic.impactOccurred()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        scrollView.isUserInteractionEnabled = true
        // Re-query data source cleanly for the next swipe, matching _LNPopupTitlesPagingController.m
        dataSource = nil
        if queue.count > 1 {
            dataSource = self
        }
    }

    // MARK: - Tap & Vertical Swipe-Up to Open Now Playing
    @objc private func handleTap() {
        haptic.impactOccurred()
        onOpenNowPlaying?()
    }

    @objc private func handleVerticalPan(_ gr: UIPanGestureRecognizer) {
        if gr.state == .ended {
            let translation = gr.translation(in: view)
            let velocity = gr.velocity(in: view)
            if translation.y < -22 || (translation.y < -10 && velocity.y < -240) {
                haptic.impactOccurred()
                onOpenNowPlaying?()
            }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let vel = pan.velocity(in: view)
        return abs(vel.y) > abs(vel.x) * 1.15 && vel.y < 0
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

private struct MiniPlayerTrackPager: UIViewControllerRepresentable {
    let queue: [PlayableTrack]
    let currentIndex: Int
    let currentTrack: PlayableTrack?
    let repeatAll: Bool
    let isInline: Bool
    let onSelectIndex: (Int) -> Void
    let onOpenNowPlaying: () -> Void

    func makeUIViewController(context: Context) -> MiniPlayerPagingController {
        let vc = MiniPlayerPagingController()
        vc.onSelectIndex = onSelectIndex
        vc.onOpenNowPlaying = onOpenNowPlaying
        vc.sync(
            queue: queue,
            currentIndex: currentIndex,
            currentTrack: currentTrack,
            repeatAll: repeatAll,
            isInline: isInline
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: MiniPlayerPagingController, context: Context) {
        uiViewController.onSelectIndex = onSelectIndex
        uiViewController.onOpenNowPlaying = onOpenNowPlaying
        uiViewController.sync(
            queue: queue,
            currentIndex: currentIndex,
            currentTrack: currentTrack,
            repeatAll: repeatAll,
            isInline: isInline
        )
    }
}

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    var isInline: Bool = false

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: isInline ? 9 : 10) {
                // Native UIPageViewController horizontal track pager (cover + title + artist)
                // Play/Pause and Next remain fixed on the right.
                MiniPlayerTrackPager(
                    queue: player.queue,
                    currentIndex: player.currentIndex,
                    currentTrack: track,
                    repeatAll: player.repeatMode == .all,
                    isInline: isInline,
                    onSelectIndex: { idx in
                        player.jumpToQueueIndex(idx)
                    },
                    onOpenNowPlaying: {
                        withAnimation(.spring(.snappy(duration: 0.40))) {
                            player.isNowPlayingPresented = true
                        }
                    }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 36)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isBuffering {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.body)
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.82))

                if !isInline {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.nextTrack(userInitiated: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .frame(width: 28, height: 30)
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.82))
                }
            }
            .padding(.horizontal, isInline ? 10 : 12)
            .padding(.vertical, isInline ? 4 : 6)
        }
    }
}

/// Apple Music-style seamless horizontal marquee for overflowing titles/artists.
/// Only animates when the measured text exceeds the container width.
extension View {
    /// Vibrancy de subtítulos con más color (como Apple Music).
    /// Solo `plusLighter` suma el mismo blanco a R, G y B y deja el texto grisáceo.
    /// Aquí va primero una capa `overlay`, que intensifica el color del fondo,
    /// y encima un `plusLighter` más suave que mantiene la legibilidad.
    @ViewBuilder
    func vibrantSecondary(_ mode: BlendMode = .plusLighter) -> some View {
        if mode == .plusLighter {
            self.opacity(0.66)
                .blendMode(.plusLighter)
                .background { self.blendMode(.overlay).accessibilityHidden(true) }
        } else {
            self.blendMode(mode)
        }
    }

    @ViewBuilder
    fileprivate func marqueeBlend(_ mode: BlendMode, vibrant: Bool) -> some View {
        if vibrant { vibrantSecondary(mode) } else { blendMode(mode) }
    }
}

struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    var blendMode: BlendMode = .normal
    var showExplicitBadge: Bool = false
    var vibrant: Bool = false
    var spacing: CGFloat = 44
    var speed: Double = 36.0       // pts / second
    var pauseDuration: Double = 2.4

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var startDate: Date = .now

    private var needsScroll: Bool {
        containerWidth > 0 && textWidth > containerWidth + 1.0
    }

    var body: some View {
        let cycleDistance = textWidth + spacing
        let scrollDuration = max(Double(cycleDistance) / speed, 0.5)
        let totalPeriod = pauseDuration + scrollDuration

        GeometryReader { geo in
            let availW = geo.size.width
            ZStack(alignment: .leading) {
                if needsScroll {
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                        let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                        let local = elapsed.truncatingRemainder(dividingBy: totalPeriod)
                        let moving = local > pauseDuration
                        let progress = moving ? (local - pauseDuration) / scrollDuration : 0.0
                        let xOffset = -CGFloat(progress) * cycleDistance

                        // Desvanecido izquierdo: 0 en reposo, entra al moverse y sale al volver
                        let travelled = -xOffset
                        let edgeFade = Double(min(1, max(0, min(travelled, cycleDistance - travelled) / 12)))

                        HStack(spacing: spacing) {
                            HStack(spacing: 5) {
                                Text(text)
                                    .font(font)
                                    .foregroundStyle(color)
                                    .fixedSize(horizontal: true, vertical: false)
                                if showExplicitBadge {
                                    ExplicitBadge(useVibrancy: blendMode == .plusLighter)
                                    .environment(\.queueRowFade, nil)
                                }
                            }
                            HStack(spacing: 5) {
                                Text(text)
                                    .font(font)
                                    .foregroundStyle(color)
                                    .fixedSize(horizontal: true, vertical: false)
                                if showExplicitBadge {
                                    ExplicitBadge(useVibrancy: blendMode == .plusLighter)
                                    .environment(\.queueRowFade, nil)
                                }
                            }
                        }
                        .offset(x: xOffset)
                        .frame(width: availW, alignment: .leading)
                        .mask {
                            HStack(spacing: 0) {
                                LinearGradient(
                                    colors: [.white.opacity(1 - edgeFade), .white],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 10)
                                Rectangle().fill(Color.white)
                                LinearGradient(
                                    colors: [.white, .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 18)
                            }
                        }
                    }
                    .queueFade()
                    // Apply blendMode OUTSIDE .mask so vibrancy blends against the real background instead of isolated transparent black
                    .marqueeBlend(blendMode, vibrant: vibrant)
                } else {
                    HStack(spacing: 5) {
                        Text(text)
                            .font(font)
                            .foregroundStyle(color)
                            .lineLimit(1)
                        if showExplicitBadge {
                            ExplicitBadge(useVibrancy: blendMode == .plusLighter)
                            .environment(\.queueRowFade, nil)
                        }
                    }
                    .queueFade()
                    .marqueeBlend(blendMode, vibrant: vibrant)
                }
            }
            .frame(width: availW, height: geo.size.height, alignment: .leading)
            .clipped()
            .onAppear {
                containerWidth = availW
            }
            .onChange(of: availW) { _, newW in
                containerWidth = newW
            }
        }
        .background {
            // Invisible single-line measurement copy
            HStack(spacing: 5) {
                Text(text)
                    .font(font)
                    .fixedSize(horizontal: true, vertical: false)
                if showExplicitBadge {
                    ExplicitBadge(useVibrancy: false)
                }
            }
                .hidden()
                .background(
                    GeometryReader { mGeo in
                        Color.clear
                            .onAppear { textWidth = mGeo.size.width }
                            .onChange(of: mGeo.size.width) { _, w in textWidth = w }
                    }
                )
        }
        .onChange(of: text) { _, _ in
            startDate = .now
        }
    }
}

enum CrossfadeMenuIcon {
    static let image: UIImage = {
        let size = CGSize(width: 22, height: 22)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }

            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setLineWidth(2.15 * sx)

            // Descending curve (matches CrossfadeIconView)
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
            cg.beginPath()
            cg.move(to: pt(3.5, 7.5))
            cg.addCurve(to: pt(12.0, 12.0), control1: pt(7.0, 7.5), control2: pt(9.3, 9.4))
            cg.addCurve(to: pt(20.5, 16.5), control1: pt(14.7, 14.6), control2: pt(17.0, 16.5))
            cg.strokePath()

            // Ascending curve
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.beginPath()
            cg.move(to: pt(3.5, 16.5))
            cg.addCurve(to: pt(12.0, 12.0), control1: pt(7.0, 16.5), control2: pt(9.3, 14.6))
            cg.addCurve(to: pt(20.5, 7.5), control1: pt(14.7, 9.4), control2: pt(17.0, 7.5))
            cg.strokePath()
        }
        return img.withRenderingMode(.alwaysTemplate)
    }()
}


// MARK: - Apple Music–style circular download progress indicator (stop square + ring)
struct AppleMusicDownloadProgressIcon: View {
    let isDownloading: Bool
    let isDownloaded: Bool
    let progress: Double
    var size: CGFloat = 22
    var lineWidth: CGFloat = 2.2
    var tint: Color = .primary

    var body: some View {
        ZStack {
            if isDownloading {
                Circle()
                    .stroke(tint.opacity(0.24), lineWidth: lineWidth)
                    .frame(width: size, height: size)

                Circle()
                    .trim(from: 0, to: max(0.06, min(1.0, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.15), value: progress)

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(tint)
                    .frame(width: size * 0.34, height: size * 0.34)
            } else if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: size * 0.85, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Menú de artista/álbum (no tapa el nombre)

/// El menú de iOS 26 se despliega desde su botón y lo cubre. Por eso el botón (invisible)
/// queda justo encima (o debajo) del nombre, y el toque sobre el nombre se le reenvía.
struct ArtistAnchorMenu: UIViewRepresentable {
    let albumTitle: String
    let albumName: String
    let artistTitle: String
    let artistName: String
    /// Alto de la línea del artista, medido desde abajo.
    let nameHeight: CGFloat
    /// `true`: el menú abre sobre el nombre. `false`: debajo (encabezado de la cola).
    let opensAbove: Bool
    let onAlbum: () -> Void
    let onArtist: () -> Void

    func makeUIView(context: Context) -> Container { Container() }

    func updateUIView(_ view: Container, context: Context) {
        view.nameHeight = nameHeight
        view.opensAbove = opensAbove
        let album = UIAction(title: albumTitle,
                             subtitle: albumName.isEmpty ? nil : albumName,
                             image: UIImage(systemName: "square.stack")) { _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onAlbum()
        }
        let artist = UIAction(title: artistTitle,
                              subtitle: artistName,
                              image: UIImage(systemName: "music.mic")) { _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onArtist()
        }
        // El primer elemento queda pegado al botón: el álbum siempre se ve arriba.
        view.button.menu = UIMenu(children: opensAbove ? [artist, album] : [album, artist])
        view.button.accessibilityLabel = artistName
        view.setNeedsLayout()
    }

    final class Container: UIView {
        let button = AnchorButton(type: .custom)
        var nameHeight: CGFloat = 0
        var opensAbove = true

        override init(frame: CGRect) {
            super.init(frame: frame)
            button.showsMenuAsPrimaryAction = true
            addSubview(button)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

        override func layoutSubviews() {
            super.layoutSubviews()
            let height: CGFloat = 20
            let y = opensAbove ? bounds.height - nameHeight - height - 4 : bounds.height + 4
            button.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard isUserInteractionEnabled, !isHidden, bounds.contains(point) else { return nil }
            return button
        }
    }

    final class AnchorButton: UIButton {
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if super.point(inside: point, with: event) { return true }
            guard let container = superview else { return false }
            return container.bounds.contains(convert(point, to: container))
        }
    }
}

// MARK: - Estrella de favorito con saltito

struct FavoriteStarButton: View {
    @ObservedObject var userStore: UserStore
    let trackID: String
    let opacity: Double
    let blend: BlendMode
    var haloOpacity: Double = 0.35

    @State private var popCount = 0
    @State private var unpopCount = 0

    var body: some View {
        let isFavorite = userStore.isFavorite(trackID)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            userStore.toggleFavorite(trackID)
            if userStore.isFavorite(trackID) { popCount += 1 } else { unpopCount += 1 }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 17.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(opacity))
                // Halo suave solo cuando es favorita
                .shadow(color: .white.opacity(isFavorite ? haloOpacity : 0), radius: 6)
                // Al marcar: crece, rebota hacia adentro y se asienta (~0.65 s)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: popCount) { view, scale in
                    view.scaleEffect(scale)
                } keyframes: { _ in
                    CubicKeyframe(1.26, duration: 0.23)
                    CubicKeyframe(0.88, duration: 0.21)
                    CubicKeyframe(1.0, duration: 0.22)
                }
                // Al quitar: apenas un toque
                .keyframeAnimator(initialValue: CGFloat(1), trigger: unpopCount) { view, scale in
                    view.scaleEffect(scale)
                } keyframes: { _ in
                    CubicKeyframe(0.84, duration: 0.14)
                    CubicKeyframe(1.0, duration: 0.22)
                }
                .queueFade()
                .blendMode(blend)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
