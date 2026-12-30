//
//  AnimatedMeshTheme.swift
//  Integrated from NSLand/AnimatedMesh (MIT License) for BabydollMusic-iOS
//  Adapted for Apple Music-accurate per-album color normalization (zero hue warping).
//

import SwiftUI
import UIKit

@available(iOS 18.0, *)
public struct MeshGradientColorTheme: Sendable {
    public let width: Int
    public let height: Int
    public let backgroundColor: Color
    let meshColors: [Color]

    public init(width: Int = 3, height: Int = 3, meshColors: [Color], backgroundColor: Color = .black) {
        assert(meshColors.count == width * height, "The number of colors must match width * height.")
        self.width = width
        self.height = height
        self.meshColors = meshColors
        self.backgroundColor = backgroundColor
    }

    /// Gently moves interior control points so the cover's REAL colors swirl smoothly
    /// without distorting the album's hue.
    public func meshPoints(phase: Double = 0, drift: Double = 1.0) -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        let wobble = Float(min(0.22, max(0.0, 0.14 * drift)))
        for row in 0..<height {
            for col in 0..<width {
                var x = Float(col) / Float(max(1, width - 1))
                var y = Float(row) / Float(max(1, height - 1))
                let isInterior = (row > 0 && row < height - 1) && (col > 0 && col < width - 1)
                if isInterior && wobble > 0.001 {
                    x += Float(sin(phase * 0.72)) * wobble
                    y += Float(cos(phase * 0.58)) * wobble
                } else if wobble > 0.001 && (col == 0 || col == width - 1) && (row > 0 && row < height - 1) {
                    y += Float(sin(phase * 0.45 + Double(col))) * (wobble * 0.6)
                } else if wobble > 0.001 && (row == 0 || row == height - 1) && (col > 0 && col < width - 1) {
                    x += Float(cos(phase * 0.42 + Double(row))) * (wobble * 0.6)
                }
                points.append(.init(max(0.0, min(1.0, x)), max(0.0, min(1.0, y))))
            }
        }
        return points
    }

    /// Keeps exact album colors by default; only subtle breathing brightness shift (no ugly hue rotation).
    public func animatedColors(phase: Double, breatheAmount: Double = 0.04) -> [Color] {
        guard breatheAmount > 0.001 else { return meshColors }
        return meshColors.enumerated().map { index, color in
            let delta = sin(phase * 0.65 + Double(index) * 0.75) * breatheAmount
            return adjustBrightness(of: color, factor: 1.0 + delta)
        }
    }

    private func adjustBrightness(of color: Color, factor: Double) -> Color {
        let platformColor = UIColor(color)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard platformColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
            return color
        }
        return Color(
            hue: h,
            saturation: s,
            brightness: min(0.88, max(0.05, b * CGFloat(factor))),
            opacity: a
        )
    }
}

@available(iOS 18.0, *)
extension MeshGradientColorTheme {
    /// Builds a balanced, readable 3x3 MeshGradient from ANY album cover automatically:
    /// - Bright/pastel covers (Positions, fake smile) are softly lowered so white controls stay crisp.
    /// - Very dark/monochrome covers (Petal) stay clean neutral charcoal without random color casts.
    /// - Colorful covers preserve their authentic hue with subtle Apple Music depth.
    static func fromPalette(_ p: CornerPalette) -> MeshGradientColorTheme {
        let corners = [p.rawTL, p.rawTR, p.rawBL, p.rawBR]
        let isMono = corners.allSatisfy {
            (max($0.r, max($0.g, $0.b)) - min($0.r, min($0.g, $0.b))) < 18.0
        }

        func normalize(_ raw: CornerPalette.RawRGB, depthFactor: Double = 1.0) -> Color {
            let ui = UIColor(
                red: CGFloat(raw.r / 255.0),
                green: CGFloat(raw.g / 255.0),
                blue: CGFloat(raw.b / 255.0),
                alpha: 1.0
            )
            var h: CGFloat = 0
            var s: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            guard ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
                return Color(red: raw.r / 255.0, green: raw.g / 255.0, blue: raw.b / 255.0)
            }

            if isMono {
                let gray = min(0.42, max(0.07, b * CGFloat(0.75 * depthFactor)))
                return Color(white: gray)
            }

            // Adaptive saturation: keep colors rich without neon clipping
            let normS = min(0.88, max(0.0, s * 1.10))

            // Adaptive brightness ceiling so bright covers (Positions/fake smile) stay rich & readable,
            // while dark covers get a soft lift so they never flatten into pure black.
            var normB = b * CGFloat(depthFactor)
            if normB > 0.62 {
                normB = 0.62 + (normB - 0.62) * 0.28
            } else if normB < 0.20 {
                normB = 0.14 + normB * 0.65
            }
            normB = min(0.72, max(0.10, normB))

            return Color(hue: h, saturation: normS, brightness: normB, opacity: 1.0)
        }

        let tl = normalize(p.rawTL, depthFactor: 1.00)
        let tr = normalize(p.rawTR, depthFactor: 0.96)
        let bl = normalize(p.rawBL, depthFactor: 0.80)
        let br = normalize(p.rawBR, depthFactor: 0.74)

        let topMid = normalize(
            CornerPalette.RawRGB(
                r: (p.rawTL.r + p.rawTR.r) * 0.5,
                g: (p.rawTL.g + p.rawTR.g) * 0.5,
                b: (p.rawTL.b + p.rawTR.b) * 0.5
            ),
            depthFactor: 0.94
        )
        let botMid = normalize(
            CornerPalette.RawRGB(
                r: (p.rawBL.r + p.rawBR.r) * 0.5,
                g: (p.rawBL.g + p.rawBR.g) * 0.5,
                b: (p.rawBL.b + p.rawBR.b) * 0.5
            ),
            depthFactor: 0.72
        )

        let hi = normalize(p.rawHi, depthFactor: 0.90)
        let acc1 = normalize(p.rawAcc1 ?? p.rawTL, depthFactor: 0.88)
        let acc2 = normalize(p.rawAcc2 ?? p.rawBR, depthFactor: 0.78)

        return MeshGradientColorTheme(
            width: 3,
            height: 3,
            meshColors: [
                tl,   topMid, tr,
                acc1, hi,     acc2,
                bl,   botMid, br
            ],
            backgroundColor: botMid
        )
    }
}

@available(iOS 18.0, *)
public struct AnimatedMesh: View {
    public let theme: MeshGradientColorTheme
    public var isAnimating: Bool = true
    public var speed: Double = 1.0
    public var drift: Double = 1.0
    public var hueAmount: Double = 0.04

    @State private var pausedElapsed: Double = 0.0
    @State private var lastResumeDate: Date? = nil

    public init(
        theme: MeshGradientColorTheme,
        isAnimating: Bool = true,
        speed: Double = 1.0,
        drift: Double = 1.0,
        hueAmount: Double = 0.04
    ) {
        self.theme = theme
        self.isAnimating = isAnimating
        self.speed = speed
        self.drift = drift
        self.hueAmount = hueAmount
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isAnimating || speed <= 0.001)) { timeline in
            let elapsed: Double = {
                if let resume = lastResumeDate, isAnimating {
                    return pausedElapsed + max(0.0, timeline.date.timeIntervalSince(resume))
                }
                return pausedElapsed
            }()
            let phase = elapsed * max(0.0, speed) * 0.50

            MeshGradient(
                width: theme.width,
                height: theme.height,
                points: theme.meshPoints(phase: phase, drift: drift),
                colors: theme.animatedColors(phase: phase, breatheAmount: isAnimating ? hueAmount : 0.0),
                background: theme.backgroundColor,
                smoothsColors: true,
                colorSpace: .perceptual
            )
        }
        .accessibilityHidden(true)
        .onAppear {
            lastResumeDate = isAnimating ? .now : nil
        }
        .onChange(of: isAnimating) { _, active in
            if active {
                lastResumeDate = .now
            } else if let resume = lastResumeDate {
                pausedElapsed += max(0.0, Date.now.timeIntervalSince(resume))
                lastResumeDate = nil
            }
        }
    }
}
