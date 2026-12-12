import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.servicesProvider = self      // menu Serviços: "Dai Luca, parla!"
        NSUpdateDynamicServices()
    }

    /// Serviço do macOS (Info.plist > NSServices > NSMessage = readSelection).
    @objc func readSelection(_ pboard: NSPasteboard, userData: String,
                             error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = "Nenhum texto selecionado." as NSString
            return
        }
        // Cada item do menu Serviços carrega o id da voz em NSUserData.
        if userData.hasPrefix("edge:") { UserDefaults.standard.set(userData, forKey: SettingsKey.voiceID) }
        DispatchQueue.main.async { AppModel.shared?.readExternal(text) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct eLukaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var speech: SpeechManager
    @StateObject private var model: AppModel
    @StateObject private var catalog = VoiceCatalog()

    init() {
        let manager = SpeechManager()
        _speech = StateObject(wrappedValue: manager)
        _model = StateObject(wrappedValue: AppModel(speech: manager))
    }

    var body: some Scene {
        Window("eLuka", id: "main") {
            ContentView()
                .environmentObject(speech)
                .environmentObject(model)
                .environmentObject(catalog)
        }
        .defaultSize(width: 860, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Importar texto…") { model.importText() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Exportar texto…") { model.exportText() }
                    .keyboardShortcut("e", modifiers: .command)
            }
            CommandMenu("Leitura") {
                Button("Reproduzir / Pausar") { model.togglePlayPause() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(speech.state == .idle && !model.canPlay)
                Button("Parar") { model.stop() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(speech.state == .idle)
                Button("Voltar um parágrafo") { speech.previousParagraph() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(speech.state == .idle)
                Divider()
                Button("Colar do clipboard") { model.pasteFromClipboard() }
                    .keyboardShortcut("v", modifiers: [.control, .command])
                Button("Limpar texto") { model.clear() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(model.text.isEmpty)
            }
        }
    }
}
