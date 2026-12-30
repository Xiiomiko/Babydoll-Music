<div align="center">

<img src="docs/banner.png" alt="Babydoll Music Banner" width="100%" />

# Babydoll Music

Reproductor de música open source para iPhone construido con **SwiftUI** (iOS 17+ y soporte **Liquid Glass**). Portadas animadas en streaming, letras sincronizadas sílaba a sílaba, crossfade real y compatibilidad con **YouTube Music**.

<p>
  <img src="https://img.shields.io/badge/iOS-17.0%2B-black?style=for-the-badge&logo=apple&logoColor=white" alt="iOS 17+" />
  <img src="https://img.shields.io/badge/SwiftUI-5.0-F05138?style=for-the-badge&logo=swift&logoColor=white" alt="SwiftUI" />
  <a href="https://github.com/Xiiomiko/Babydoll-Music/releases">
    <img src="https://img.shields.io/github/v/release/Xiiomiko/Babydoll-Music?style=for-the-badge&label=release&color=007AFF" alt="Release" />
  </a>
  <a href="https://github.com/Xiiomiko/Babydoll-Music/actions">
    <img src="https://img.shields.io/github/actions/workflow/status/Xiiomiko/Babydoll-Music/build-ipa.yml?style=for-the-badge&label=build%20IPA" alt="Build IPA" />
  </a>
</p>

<h3>Descarga</h3>

<p>
  <a href="https://github.com/Xiiomiko/Babydoll-Music/releases">
    <img src="https://img.shields.io/badge/Descargar%20en-GitHub%20Releases-181717?style=for-the-badge&logo=github&logoColor=white" alt="GitHub Releases" />
  </a>
  <a href="https://t.me/babydollmusiic">
    <img src="https://img.shields.io/badge/Canal%20de-Telegram-26A5E4?style=for-the-badge&logo=telegram&logoColor=white" alt="Telegram" />
  </a>
</p>

</div>

---

## Capturas

<div align="center">
  <img src="docs/artist.jpg" alt="Página de artista" width="23%" />
  <img src="docs/album.jpg" alt="Álbum con portada animada" width="23%" />
  <img src="docs/player.jpg" alt="Reproductor" width="23%" />
  <img src="docs/lyrics.jpg" alt="Letras sincronizadas" width="23%" />
</div>

## Características

- **Portadas animadas en streaming real** (`AVQueuePlayer` + caché local `.mp4`) en álbumes, reproductor y perfiles de artista, con 3 fuentes de respaldo (`artwork.m8tec.top`, `amp-api.music.apple.com` y `music.apple.com`).
- **Letras sincronizadas sílaba a sílaba** con **10 proveedores seleccionables** dentro del reproductor:
  `LyricsPlus` · `Unison` · `BetterLyrics` · `BiniLyrics` · `SimpMusic` · `NetEase` · `KuGou` · `QQ Music` · `LRCLIB` · `Lyrics.ovh`.
- **Páginas de artista instantáneas** con caché persistente en disco y prioridad de fotos de Apple Music.
- **Audio avanzado**: reproductor dual con **Crossfade real** (curva seno/coseno), **ecualizador**, temporizador de sueño, reproducción en segundo plano y cola editable.
- **Diseño nativo en SwiftUI** con fondos ambientales dinámicos, reflejo suave y soporte **Liquid Glass**.
- **YouTube Music + biblioteca personal** con búsqueda unificada, historial, favoritas, playlists y estadísticas de escucha.

## Instalación (iPhone · iOS 17+)

Babydoll Music **no está en la App Store**. Descarga el archivo `.ipa` desde [Releases](https://github.com/Xiiomiko/Babydoll-Music/releases) e instálalo con:

1. **[LiveContainer](https://github.com/LiveContainer/LiveContainer)** — importa el `.ipa` directamente sin ocupar un espacio de firma extra.
2. **SideStore / AltStore / a-Shell mini** — firma e instala el `.ipa` usando tu Apple ID.

## Configuración propia (Self-hosting)

La URL personal de Cloudflare R2 fue reemplazada por un placeholder en `BabydollMusic/Models/CatalogModels.swift`:

```swift
static let r2BaseURL = "https://YOUR-R2-BUCKET.r2.dev"
```

Si vas a usar tu propio catálogo o almacenamiento, reemplázala por la URL de tu bucket.

## Compilar el IPA

El repositorio incluye un workflow de GitHub Actions (`.github/workflows/build-ipa.yml`) que genera `BabydollMusic.ipa` automáticamente con `XcodeGen` + `xcodebuild`.

<details>
<summary><b>Estructura del proyecto</b></summary>

- `App/BabydollMusicApp.swift` — Punto de entrada y navegación nativa `swipe-back`.
- `Models/CatalogModels.swift` — Modelos del catálogo y configuración.
- `Services/AnimatedArtworkService.swift` — Resolución de portadas animadas y assets de artista (3 fuentes).
- `Services/LyricsService.swift` — Letras sílaba a sílaba / sincronizadas (10 proveedores).
- `Services/YouTubeMusicService.swift` — Integración con YouTube Music y caché persistente de artistas.
- `Services/AudioPlayerManager.swift` — Reproductor dual con Crossfade, cola y caché local `.mp4`.
- `Views/` — Pantallas nativas SwiftUI (`HomeView`, `LibraryView`, `DetailView`, `NowPlayingView`, `YouTubeMusicViews`, `SearchView`, `SettingsView`).

</details>

## Aviso

Proyecto experimental y educativo de código abierto. No aloja ni distribuye música protegida por derechos de autor.
