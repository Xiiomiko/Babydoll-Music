import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Persists Ariana Grande's custom hero background video directly inside the app's permanent
/// Documents folder (one tap from Photos Gallery or Files — zero setup, zero text fields, works offline).
@MainActor
final class ArtistHeroVideoStore: ObservableObject {
    static let shared = ArtistHeroVideoStore()

    /// Optional global public HTTPS hero video URLs visible to ALL users who install the app.
    /// Paste Ariana Grande's permanent Cloudinary/R2 `.mp4` URL here when ready.
    private static let defaultGlobalHeroURLs: [String: String] = [:]
    /// Global default header logo scales visible to ALL users who install the app.
    private static let defaultGlobalLogoScales: [String: Double] = [
        "ariana grande": 1.45
    ]

    private let customURLsKey = "bm.artistHero.customURLs.v1"
    private let customLocalFilesKey = "bm.artistHero.customLocalFiles.v1"
    private let customLocalHeroImagesKey = "bm.artistHero.customLocalHeroImages.v1"
    private let customLocalLogosKey = "bm.artistHero.customLocalLogos.v1"
    private let customLogoScalesKey = "bm.artistHero.customLogoScales.v1"

    @Published private(set) var customURLs: [String: String] = [:]
    @Published private(set) var customLocalFiles: [String: String] = [:]
    @Published private(set) var customLocalHeroImages: [String: String] = [:]
    @Published private(set) var customLocalLogos: [String: String] = [:]
    @Published private(set) var customLogoScales: [String: Double] = [:]

    private init() {
        customURLs = (UserDefaults.standard.dictionary(forKey: customURLsKey) as? [String: String]) ?? [:]
        customLocalFiles = (UserDefaults.standard.dictionary(forKey: customLocalFilesKey) as? [String: String]) ?? [:]
        customLocalHeroImages = (UserDefaults.standard.dictionary(forKey: customLocalHeroImagesKey) as? [String: String]) ?? [:]
        customLocalLogos = (UserDefaults.standard.dictionary(forKey: customLocalLogosKey) as? [String: String]) ?? [:]
        customLogoScales = (UserDefaults.standard.dictionary(forKey: customLogoScalesKey) as? [String: Double]) ?? [:]
    }

    static func normalizedKey(_ artistName: String) -> String {
        artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isArianaGrande(_ artistName: String) -> Bool {
        normalizedKey(artistName).contains("ariana grande")
    }

    private func heroesDirectory() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("artist_heroes", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func customHeroURL(for artistName: String) -> URL? {
        let key = Self.normalizedKey(artistName)
        if let filename = customLocalFiles[key],
           let dir = try? heroesDirectory() {
            let localURL = dir.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: localURL.path) {
                return localURL
            }
        }
        if let raw = customURLs[key],
           !raw.isEmpty,
           let url = URL(string: raw) {
            return url
        }
        if let globalRaw = Self.defaultGlobalHeroURLs[key],
           !globalRaw.isEmpty,
           let url = URL(string: globalRaw) {
            return url
        }
        return nil
    }

    func saveLocalHeroVideo(data: Data, fileExtension: String, for artistName: String) throws -> URL {
        let key = Self.normalizedKey(artistName)
        let dir = try heroesDirectory()
        let safeExt = fileExtension.isEmpty ? "mp4" : fileExtension.lowercased()
        let safeName = key.replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
        let filename = "\(safeName.isEmpty ? "artist" : safeName)_hero_\(Int(Date().timeIntervalSince1970)).\(safeExt)"
        let dest = dir.appendingPathComponent(filename)

        if let oldName = customLocalFiles[key] {
            let oldURL = dir.appendingPathComponent(oldName)
            if oldURL != dest {
                try? FileManager.default.removeItem(at: oldURL)
            }
        }

        try data.write(to: dest, options: .atomic)
        customLocalFiles[key] = filename
        UserDefaults.standard.set(customLocalFiles, forKey: customLocalFilesKey)
        return dest
    }

    func saveLocalHeroVideo(from sourceURL: URL, for artistName: String) throws -> URL {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: sourceURL)
        let ext = sourceURL.pathExtension.isEmpty ? "mp4" : sourceURL.pathExtension.lowercased()
        return try saveLocalHeroVideo(data: data, fileExtension: ext, for: artistName)
    }

    func clearCustomHeroURL(for artistName: String) {
        let key = Self.normalizedKey(artistName)
        if let filename = customLocalFiles[key],
           let dir = try? heroesDirectory() {
            let localURL = dir.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: localURL)
        }
        customLocalFiles.removeValue(forKey: key)
        customURLs.removeValue(forKey: key)
        UserDefaults.standard.set(customLocalFiles, forKey: customLocalFilesKey)
        UserDefaults.standard.set(customURLs, forKey: customURLsKey)
    }

    // MARK: - Per-Device Custom Artist Header Logo / Wordmark (PNG / image)

    private func logosDirectory() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("artist_logos", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func customLogoImage(for artistName: String) -> UIImage? {
        let key = Self.normalizedKey(artistName)
        guard let filename = customLocalLogos[key],
              let dir = try? logosDirectory() else {
            return nil
        }
        let url = dir.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func saveLocalLogo(data: Data, fileExtension: String, for artistName: String) throws -> UIImage {
        guard let image = UIImage(data: data) else {
            throw NSError(
                domain: "ArtistLogo",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "El archivo seleccionado no es una imagen válida."]
            )
        }
        let key = Self.normalizedKey(artistName)
        let dir = try logosDirectory()
        let safeExt = fileExtension.isEmpty ? "png" : fileExtension.lowercased()
        let safeName = key.replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
        let filename = "\(safeName.isEmpty ? "artist" : safeName)_logo_\(Int(Date().timeIntervalSince1970)).\(safeExt)"
        let dest = dir.appendingPathComponent(filename)

        if let oldName = customLocalLogos[key] {
            let oldURL = dir.appendingPathComponent(oldName)
            if oldURL != dest {
                try? FileManager.default.removeItem(at: oldURL)
            }
        }

        try data.write(to: dest, options: .atomic)
        customLocalLogos[key] = filename
        UserDefaults.standard.set(customLocalLogos, forKey: customLocalLogosKey)
        return image
    }

    func saveLocalLogo(from sourceURL: URL, for artistName: String) throws -> UIImage {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: sourceURL)
        let ext = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension.lowercased()
        return try saveLocalLogo(data: data, fileExtension: ext, for: artistName)
    }

    func clearCustomLogo(for artistName: String) {
        let key = Self.normalizedKey(artistName)
        if let filename = customLocalLogos[key],
           let dir = try? logosDirectory() {
            let localURL = dir.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: localURL)
        }
        customLocalLogos.removeValue(forKey: key)
        UserDefaults.standard.set(customLocalLogos, forKey: customLocalLogosKey)
    }

    func logoScale(for artistName: String) -> Double {
        let key = Self.normalizedKey(artistName)
        if let local = customLogoScales[key] {
            return min(2.2, max(0.6, local))
        }
        if let global = Self.defaultGlobalLogoScales[key] {
            return min(2.2, max(0.6, global))
        }
        return 1.0
    }

    func setLogoScale(_ scale: Double, for artistName: String) {
        let key = Self.normalizedKey(artistName)
        let clamped = min(2.2, max(0.6, scale))
        customLogoScales[key] = clamped
        UserDefaults.standard.set(customLogoScales, forKey: customLogoScalesKey)
    }

    func resetLogoScale(for artistName: String) {
        let key = Self.normalizedKey(artistName)
        customLogoScales.removeValue(forKey: key)
        UserDefaults.standard.set(customLogoScales, forKey: customLogoScalesKey)
    }

    // MARK: - Custom Hero Background Photo (for artists with static photo or manual override)

    private func heroImagesDirectory() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ArtistHeroImages", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func customHeroImageURL(for artistName: String) -> URL? {
        let key = Self.normalizedKey(artistName)
        guard let filename = customLocalHeroImages[key],
              let dir = try? heroImagesDirectory() else { return nil }
        let localURL = dir.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: localURL.path) ? localURL : nil
    }

    func saveLocalHeroImage(data: Data, fileExtension: String, for artistName: String) throws -> URL {
        let dir = try heroImagesDirectory()
        let key = Self.normalizedKey(artistName)
        let safeKey = key.replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanExt = ext.isEmpty ? "jpg" : ext
        let filename = "\(safeKey)_\(Int(Date().timeIntervalSince1970)).\(cleanExt)"
        let targetURL = dir.appendingPathComponent(filename)

        if let old = customLocalHeroImages[key] {
            let oldURL = dir.appendingPathComponent(old)
            try? FileManager.default.removeItem(at: oldURL)
        }
        // Clear manual video so the chosen static photo takes precedence immediately
        clearCustomHeroURL(for: artistName)

        try data.write(to: targetURL, options: .atomic)
        customLocalHeroImages[key] = filename
        UserDefaults.standard.set(customLocalHeroImages, forKey: customLocalHeroImagesKey)
        return targetURL
    }

    func clearCustomHeroImage(for artistName: String) {
        let key = Self.normalizedKey(artistName)
        if let filename = customLocalHeroImages[key],
           let dir = try? heroImagesDirectory() {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(filename))
        }
        customLocalHeroImages.removeValue(forKey: key)
        UserDefaults.standard.set(customLocalHeroImages, forKey: customLocalHeroImagesKey)
    }
}

/// Clean one-tap sheet shown ONLY on Ariana Grande's artist page.
/// No text fields, no Cloudinary preset setup, no URLs to paste — just pick a video and it stays saved permanently.
struct ArianaHeroUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ArtistHeroVideoStore.shared

    let artistName: String
    var onUpdated: (URL?) -> Void

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Image(systemName: store.customHeroURL(for: artistName) != nil ? "checkmark.circle.fill" : "video.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(store.customHeroURL(for: artistName) != nil ? .green : .white.opacity(0.9))

                    Text(store.customHeroURL(for: artistName) != nil
                         ? "Video guardado en \(artistName)"
                         : "Elige el video de fondo de \(artistName)")
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)

                    Text("Se guarda directamente en la app para que quede fijo y no tengas que llenar ningún dato ni link.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.top, 16)

                VStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .videos,
                        photoLibrary: .shared()
                    ) {
                        HStack(spacing: 8) {
                            if isSaving {
                                ProgressView()
                                    .tint(.black)
                                Text("Guardando video...")
                            } else {
                                Image(systemName: "photo.on.rectangle.angled")
                                Text("Elegir video de la galería")
                            }
                        }
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.white, in: Capsule(style: .continuous))
                    }
                    .disabled(isSaving)

                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                            Text("O elegir archivo (.mp4 / .mov)")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    .disabled(isSaving)

                    if store.customHeroURL(for: artistName) != nil {
                        Button(role: .destructive) {
                            store.clearCustomHeroURL(for: artistName)
                            onUpdated(nil)
                            statusMessage = "Video eliminado. Se mostrará la foto normal."
                            isError = false
                        } label: {
                            Label {
                                Text("Quitar video personalizado")
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                            .padding(.top, 6)
                        }
                        .tint(.red)
                        .disabled(isSaving)
                    }
                }
                .padding(.horizontal, 20)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(isError ? .red : .green)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                Spacer()
            }
            .navigationTitle("Video de \(artistName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    isSaving = true
                    statusMessage = nil
                    isError = false
                    defer {
                        isSaving = false
                        selectedPhotoItem = nil
                    }
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self) else {
                            throw NSError(
                                domain: "ArtistHeroVideo",
                                code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "No se pudo leer el video de la galería."]
                            )
                        }
                        let ext = newItem.supportedContentTypes.first?.preferredFilenameExtension ?? "mp4"
                        let savedURL = try store.saveLocalHeroVideo(data: data, fileExtension: ext, for: artistName)
                        onUpdated(savedURL)
                        statusMessage = "¡Video guardado! Ya está activo en \(artistName)."
                        isError = false
                    } catch {
                        statusMessage = error.localizedDescription
                        isError = true
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let fileURL = urls.first else { return }
                    Task {
                        isSaving = true
                        statusMessage = nil
                        isError = false
                        defer { isSaving = false }
                        do {
                            let savedURL = try store.saveLocalHeroVideo(from: fileURL, for: artistName)
                            onUpdated(savedURL)
                            statusMessage = "¡Video guardado! Ya está activo en \(artistName)."
                            isError = false
                        } catch {
                            statusMessage = error.localizedDescription
                            isError = true
                        }
                    }
                case .failure(let error):
                    statusMessage = error.localizedDescription
                    isError = true
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}


/// Clean one-tap sheet to upload a custom artist header logo/wordmark PNG (saved locally on this device).
struct ArtistLogoUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ArtistHeroVideoStore.shared

    let artistName: String

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                let currentScale = store.logoScale(for: artistName)

                VStack(spacing: 10) {
                    if let current = store.customLogoImage(for: artistName) {
                        Image(uiImage: current)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: min(320, 220 * currentScale), maxHeight: min(140, 72 * currentScale))
                            .padding(.vertical, 8)
                    } else {
                        Image(systemName: "textformat.alt")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.9))
                    }

                    Text(store.customLogoImage(for: artistName) != nil
                         ? "Logo guardado en \(artistName)"
                         : "Logo personalizado para \(artistName)")
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)

                    Text("Sube una imagen PNG con fondo transparente (estilo Apple Music) para reemplazar el título. Solo se guarda en tu dispositivo.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.top, 16)

                VStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        HStack(spacing: 8) {
                            if isSaving {
                                ProgressView()
                                    .tint(.black)
                                Text("Guardando logo...")
                            } else {
                                Image(systemName: "photo.on.rectangle.angled")
                                Text("Elegir logo de la galería")
                            }
                        }
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.white, in: Capsule(style: .continuous))
                    }
                    .disabled(isSaving)

                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                            Text("O elegir archivo (.png / .webp / .jpg)")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    .disabled(isSaving)

                    VStack(spacing: 10) {
                        HStack {
                            Text("Tamaño del título / logo")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("\(Int((currentScale * 100).rounded()))%")
                                .font(.subheadline.monospacedDigit().weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                        }

                        HStack(spacing: 12) {
                            Button {
                                store.setLogoScale(currentScale - 0.1, for: artistName)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white.opacity(0.8))
                            }

                            Slider(
                                value: Binding(
                                    get: { store.logoScale(for: artistName) },
                                    set: { store.setLogoScale($0, for: artistName) }
                                ),
                                in: 0.6...2.2,
                                step: 0.05
                            )
                            .tint(.white)

                            Button {
                                store.setLogoScale(currentScale + 0.1, for: artistName)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                        }

                        Button {
                            store.resetLogoScale(for: artistName)
                        } label: {
                            Text("Restablecer tamaño")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.top, 4)

                    if store.customLogoImage(for: artistName) != nil {
                        Button(role: .destructive) {
                            store.clearCustomLogo(for: artistName)
                            statusMessage = "Logo eliminado. Volverá el texto normal."
                            isError = false
                        } label: {
                            Label {
                                Text("Quitar logo personalizado")
                            } icon: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                            .padding(.top, 6)
                        }
                        .tint(.red)
                        .disabled(isSaving)
                    }
                }
                .padding(.horizontal, 20)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(isError ? .red : .green)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                Spacer()
            }
            .navigationTitle("Logo de \(artistName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    isSaving = true
                    statusMessage = nil
                    isError = false
                    defer {
                        isSaving = false
                        selectedPhotoItem = nil
                    }
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self) else {
                            throw NSError(
                                domain: "ArtistLogo",
                                code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "No se pudo leer la imagen de la galería."]
                            )
                        }
                        let ext = newItem.supportedContentTypes.first?.preferredFilenameExtension ?? "png"
                        _ = try store.saveLocalLogo(data: data, fileExtension: ext, for: artistName)
                        statusMessage = "¡Logo guardado! Ya está visible en \(artistName)."
                        isError = false
                    } catch {
                        statusMessage = error.localizedDescription
                        isError = true
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.png, .image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let fileURL = urls.first else { return }
                    Task {
                        isSaving = true
                        statusMessage = nil
                        isError = false
                        defer { isSaving = false }
                        do {
                            _ = try store.saveLocalLogo(from: fileURL, for: artistName)
                            statusMessage = "¡Logo guardado! Ya está visible en \(artistName)."
                            isError = false
                        } catch {
                            statusMessage = error.localizedDescription
                            isError = true
                        }
                    }
                case .failure(let error):
                    statusMessage = error.localizedDescription
                    isError = true
                }
            }
        }
        .presentationDetents([.fraction(0.66), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}


/// Clean one-tap sheet to pick or restore a custom background photo for any artist (matching Video & Logo sheets).
struct ArtistHeroPhotoUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ArtistHeroVideoStore.shared

    let artistName: String
    var onSaved: (URL?) -> Void

    @State private var selectedItem: PhotosPickerItem?
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    Image(systemName: "photo.fill.on.rectangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.9))

                    Text("Foto de fondo para \(artistName)")
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)

                    Text("Elige una imagen de tu galería para usarla como portada del artista (reemplaza el video manual).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.top, 16)

                VStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        HStack(spacing: 8) {
                            if isSaving {
                                ProgressView()
                                    .tint(.black)
                                Text("Guardando foto...")
                            } else {
                                Image(systemName: "photo.on.rectangle.angled")
                                Text("Elegir foto de la galería")
                            }
                        }
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.white, in: Capsule(style: .continuous))
                    }
                    .disabled(isSaving)

                    if store.customHeroImageURL(for: artistName) != nil {
                        Button(role: .destructive) {
                            store.clearCustomHeroImage(for: artistName)
                            onSaved(nil)
                            dismiss()
                        } label: {
                            Label("Restaurar fondo automático", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.medium))
                                .padding(.top, 6)
                        }
                        .disabled(isSaving)
                    }
                }
                .padding(.horizontal, 20)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                Spacer()
            }
            .navigationTitle("Foto de \(artistName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
            .onChange(of: selectedItem) { _, newItem in
                guard let newItem else { return }
                isSaving = true
                errorMessage = nil
                Task {
                    defer { Task { @MainActor in isSaving = false } }
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self) else {
                            await MainActor.run { errorMessage = "No se pudo leer la imagen." }
                            return
                        }
                        let savedURL = try await MainActor.run {
                            try store.saveLocalHeroImage(data: data, fileExtension: "jpg", for: artistName)
                        }
                        await MainActor.run {
                            onSaved(savedURL)
                            dismiss()
                        }
                    } catch {
                        await MainActor.run { errorMessage = error.localizedDescription }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}
