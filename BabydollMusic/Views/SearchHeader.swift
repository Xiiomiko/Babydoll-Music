import SwiftUI
import UIKit
import Speech
import AVFoundation

/// Pone el micrófono dentro del campo de búsqueda nativo.
/// El título "Buscar" va con `barHeader`, igual que Inicio y Biblioteca: no mover la barra a mano.
struct SearchBarExtras: UIViewControllerRepresentable {
    var hasText: Bool
    var listening: Bool
    var onMic: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.config = self
        DispatchQueue.main.async { controller.apply() }
    }

    final class Controller: UIViewController {
        var config: SearchBarExtras?

        private var screen: UIViewController? {
            var current: UIViewController = self
            while let parent = current.parent {
                if parent is UINavigationController { return current }
                current = parent
            }
            return nil
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
            // El campo puede crearse un instante después.
            for delay in [0.05, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.apply()
                }
            }
        }

        func apply() {
            guard let config,
                  let field = screen?.navigationItem.searchController?.searchBar.searchTextField else { return }
            let mic = (field.rightView as? UIButton) ?? {
                let button = UIButton(type: .system)
                button.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
                button.addAction(UIAction { [weak self] _ in self?.config?.onMic() }, for: .touchUpInside)
                field.rightView = button
                return button
            }()
            mic.setImage(UIImage(systemName: config.listening ? "mic.fill" : "mic"), for: .normal)
            mic.tintColor = config.listening ? .systemRed : .label
            field.rightViewMode = config.hasText && !config.listening ? .never : .always
        }
    }
}

/// Dictado para el micrófono de la barra.
final class VoiceSearch: ObservableObject {
    @Published var isListening = false
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle(locale: String, onText: @escaping (String) -> Void) {
        if isListening { stop(); return }
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else { return }
            AVAudioApplication.requestRecordPermission { granted in
                guard granted else { return }
                DispatchQueue.main.async { self.start(locale: locale, onText: onText) }
            }
        }
    }

    private func start(locale: String, onText: @escaping (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.isAvailable else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { stop(); return }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            self.request = request
            isListening = true
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    if let result { onText(result.bestTranscription.formattedString) }
                    if error != nil || result?.isFinal == true { self?.stop() }
                }
            }
        } catch {
            stop()
        }
    }

    func stop() {
        guard isListening || request != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}
