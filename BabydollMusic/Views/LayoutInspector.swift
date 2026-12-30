import SwiftUI

// El selector flotante se eliminó. Aquí solo queda la LECTURA de los ajustes que ya estaban
// guardados en el teléfono con él, para que al quitarlo nada se mueva de sitio.

struct LayoutAdjustment: Codable, Equatable {
    var id: String
    var label: String
    var screen: String
    var dx: Double = 0
    var dy: Double = 0
    var scale: Double = 1.0
}

enum SavedLayout {
    private static let adjustments: [String: LayoutAdjustment] = {
        guard let data = UserDefaults.standard.data(forKey: "bm_layout_inspector_v2"),
              let decoded = try? JSONDecoder().decode([String: LayoutAdjustment].self, from: data) else {
            return [:]
        }
        return decoded
    }()

    static func adjustment(for id: String) -> LayoutAdjustment {
        adjustments[id] ?? LayoutAdjustment(id: id, label: id, screen: "App")
    }
}

extension View {
    func inspectableLayout(id: String, label: String, screen: String) -> some View {
        let adjustment = SavedLayout.adjustment(for: id)
        return scaleEffect(adjustment.scale)
            .offset(x: adjustment.dx, y: adjustment.dy)
    }

    /// Para anclas de `matchedGeometryEffect` (carátula de NowPlaying): no transforma nada.
    func inspectableLayoutAnchor(id: String, label: String, screen: String) -> some View {
        self
    }
}
