import AppKit
import Foundation

/// Executes configured DeckButton actions on macOS with Kitty -> Terminal.app fallback and verified launch status.
@MainActor
final class ActionExecutor {
    private let spotifyService: SpotifyService

    init(spotifyService: SpotifyService) {
        self.spotifyService = spotifyService
    }

    func execute(button: DeckButton) async -> ActionAckPayload {
        switch button.action.type {
        case .launchApp:
            return await launchApp(button: button)
        case .runScript:
            return runTerminalScript(button: button)
        case .mediaCommand:
            guard let command = button.action.mediaCommand else {
                return ActionAckPayload(buttonId: button.id, success: false, message: "Sin comando multimedia asignado")
            }
            let (ok, msg) = await spotifyService.executeCommand(command)
            return ActionAckPayload(buttonId: button.id, success: ok, message: msg)
        }
    }

    private func launchApp(button: DeckButton) async -> ActionAckPayload {
        guard let rawPath = button.action.appPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else {
            return ActionAckPayload(buttonId: button.id, success: false, message: "Ruta de .app vacía")
        }

        let expandedPath = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)

        guard FileManager.default.fileExists(atPath: expandedPath) else {
            return ActionAckPayload(buttonId: button.id, success: false, message: "No se encontró: \(url.lastPathComponent)")
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return ActionAckPayload(buttonId: button.id, success: true, message: "Abierto \(url.deletingPathExtension().lastPathComponent)")
        } catch {
            return ActionAckPayload(buttonId: button.id, success: false, message: error.localizedDescription)
        }
    }

    private func runTerminalScript(button: DeckButton) -> ActionAckPayload {
        let rawDir = (button.action.workingDirectory ?? "~").trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedDir = ((rawDir.isEmpty ? "~" : rawDir) as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedDir, isDirectory: &isDir), isDir.boolValue else {
            return ActionAckPayload(buttonId: button.id, success: false, message: "Directorio no existe: \(rawDir)")
        }

        let command = (button.action.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shellCommand = command.isEmpty ? "exec $SHELL -l" : "\(command); exec $SHELL -l"

        // 1. Prefer Kitty if installed
        let kittyCandidates = [
            "/Applications/kitty.app/Contents/MacOS/kitty",
            "/opt/homebrew/bin/kitty",
            "/usr/local/bin/kitty",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications/kitty.app/Contents/MacOS/kitty")
        ]

        if let kittyBin = kittyCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: kittyBin)
            process.arguments = [
                "--single-instance=no",
                "--directory", expandedDir,
                "/bin/zsh", "-lc", shellCommand
            ]
            do {
                try process.run()
                return ActionAckPayload(buttonId: button.id, success: true, message: "Ejecutado en Kitty")
            } catch {
                return ActionAckPayload(buttonId: button.id, success: false, message: "Error iniciando Kitty: \(error.localizedDescription)")
            }
        }

        // 2. Graceful fallback to built-in macOS Terminal.app
        let escapedDir = Self.shellSingleQuoteEscape(expandedDir)
        let fullTerminalLine = command.isEmpty
            ? "cd \(escapedDir) && clear"
            : "cd \(escapedDir) && \(command)"
        let appleScriptEscaped = fullTerminalLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let scriptSource = """
        tell application "Terminal"
            activate
            do script "\(appleScriptEscaped)"
        end tell
        """
        var err: NSDictionary?
        _ = NSAppleScript(source: scriptSource)?.executeAndReturnError(&err)
        if err == nil {
            return ActionAckPayload(buttonId: button.id, success: true, message: "Ejecutado en Terminal")
        } else {
            return ActionAckPayload(
                buttonId: button.id,
                success: false,
                message: "No se encontró Kitty ni se pudo controlar Terminal.app"
            )
        }
    }

    private static func shellSingleQuoteEscape(_ input: String) -> String {
        "'" + input.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
