import SwiftUI
import UIKit

// Cabeceras de las pestañas. La barra, el difuminado y el movimiento los pone iOS.
// No agregar offsets, alturas, márgenes ni fondos propios.

extension View {
    /// Inicio y Biblioteca: la palabra grande es un elemento de la barra del sistema.
    /// - `hidesOnScroll: true` (Inicio): al avanzar por la página la barra se va bajo la hora
    ///   y vuelve solo al llegar arriba del todo (iOS 27).
    /// - `hidesOnScroll: false` (Biblioteca): queda fija y el fondo aparece al hacer scroll.
    @ViewBuilder
    func barHeader(_ title: String, hidesOnScroll: Bool) -> some View {
        if #available(iOS 26.0, *) {
            self
                .navigationTitle(title) // lo usa el botón "Atrás"
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title)
                            .font(.largeTitle.bold())
                            .fixedSize()
                            .accessibilityAddTraits(.isHeader)
                    }
                    .sharedBackgroundVisibility(.hidden) // sin burbuja de vidrio alrededor del texto
                }
                .scrollEdgeEffectStyle(hidesOnScroll ? .soft : .automatic, for: .top)
                .scrollEdgeEffectHidden(false, for: .top)
                .barMinimization(hidesOnScroll: hidesOnScroll)
        } else {
            self
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
        }
    }

    /// Ajustes: modo oficial `inlineLarge` (título grande arriba, a la altura de Inicio).
    /// El fondo y el paso a título pequeño los maneja iOS.
    @ViewBuilder
    func settingsHeader(_ title: String) -> some View {
        let screen = self
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
        if #available(iOS 26.0, *) {
            // `.automatic` = el de iOS (anula el `.soft` que pone la barra de pestañas).
            screen.scrollEdgeEffectStyle(.automatic, for: .top)
        } else {
            screen
        }
    }

    @ViewBuilder
    private func barMinimization(hidesOnScroll: Bool) -> some View {
        if #available(iOS 27.0, *) {
            self
                .toolbarMinimizationBehavior(hidesOnScroll ? .onScrollDown : .never, for: .navigationBar)
                .toolbarMinimizationRestoration(.atScrollEdge, for: .navigationBar)
        } else {
            self
        }
    }
}

// Lo usa Buscar: el borde que el sistema trae por defecto (nada en reposo, aparece al hacer scroll).
extension View {
    @ViewBuilder
    func nativeTopEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectStyle(.automatic, for: .top)
                .scrollEdgeEffectHidden(false, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Páginas de artista: oculta el bloque/blur grande del borde superior en iOS 26+
    /// para que solo se difumine suavemente la foto o el video del artista al hacer scroll.
    @ViewBuilder
    func hiddenTopScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Páginas de artista (iOS 26/27): desactiva el borde superior en reposo (sin bloque gris
    /// ni blur sobre la foto/video) y activa el estilo nativo `.soft` suavemente al hacer scroll.
    @ViewBuilder
    func artistTopScrollEdge(active: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectHidden(!active, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Foto de perfil como botón NATIVO de la barra (en iOS 26+ el sistema le pone su burbuja de vidrio).
struct ProfileToolbarItem: ToolbarContent {
    let image: UIImage?
    let label: String
    let action: () -> Void

    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: action) {
                    if let image {
                        Image(uiImage: image)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(Circle())
                            .padding(3)
                            .frame(width: 42, height: 42)
                            .contentShape(Circle())
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 42, height: 42)
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(label)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: action) {
                    if let image {
                        Image(uiImage: image)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 34, height: 34)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "person.fill")
                    }
                }
                .accessibilityLabel(label)
            }
        }
    }
}
