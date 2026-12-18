import Foundation

enum DeckIconType: String, Codable, CaseIterable, Sendable {
    case sfSymbol = "SF_SYMBOL"
    case appIcon = "APP_ICON"

    var displayName: String {
        switch self {
        case .sfSymbol: return "SF Symbol (Nativo iOS)"
        case .appIcon: return "Ícono de App (.app)"
        }
    }
}

enum DeckActionType: String, Codable, CaseIterable, Sendable {
    case launchApp = "LAUNCH_APP"
    case runScript = "RUN_SCRIPT"
    case mediaCommand = "MEDIA_COMMAND"

    var displayName: String {
        switch self {
        case .launchApp: return "Abrir aplicación (.app)"
        case .runScript: return "Ejecutar script en Kitty/Terminal"
        case .mediaCommand: return "Comando multimedia"
        }
    }
}

struct DeckAction: Codable, Sendable, Equatable {
    var type: DeckActionType
    var appPath: String?
    var workingDirectory: String?
    var command: String?
    var mediaCommand: MediaCommandType?

    static func launchApp(_ path: String) -> DeckAction {
        DeckAction(type: .launchApp, appPath: path, workingDirectory: nil, command: nil, mediaCommand: nil)
    }

    static func runScript(directory: String, command: String) -> DeckAction {
        DeckAction(type: .runScript, appPath: nil, workingDirectory: directory, command: command, mediaCommand: nil)
    }

    static func media(_ command: MediaCommandType) -> DeckAction {
        DeckAction(type: .mediaCommand, appPath: nil, workingDirectory: nil, command: nil, mediaCommand: command)
    }
}

struct DeckButton: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var slotIndex: Int // 0..14 for 5x3 grid
    var label: String
    var accentColor: String // "#RRGGBB"
    var iconType: DeckIconType
    var iconName: String?
    var iconBase64: String?
    var iconSourcePath: String?
    var action: DeckAction

    init(
        id: String = UUID().uuidString,
        slotIndex: Int,
        label: String,
        accentColor: String = "#0A84FF",
        iconType: DeckIconType = .sfSymbol,
        iconName: String? = "star.fill",
        iconBase64: String? = nil,
        iconSourcePath: String? = nil,
        action: DeckAction
    ) {
        self.id = id
        self.slotIndex = slotIndex
        self.label = label
        self.accentColor = accentColor
        self.iconType = iconType
        self.iconName = iconName
        self.iconBase64 = iconBase64
        self.iconSourcePath = iconSourcePath
        self.action = action
    }
}

struct DeckPage: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var buttons: [DeckButton]

    init(id: String = UUID().uuidString, name: String, buttons: [DeckButton] = []) {
        self.id = id
        self.name = name
        self.buttons = buttons
    }

    func button(at slotIndex: Int) -> DeckButton? {
        buttons.first { $0.slotIndex == slotIndex }
    }
}

struct DeckConfigPayload: Codable, Sendable, Equatable {
    var pages: [DeckPage]

    func findButton(byId buttonId: String) -> DeckButton? {
        for page in pages {
            if let found = page.buttons.first(where: { $0.id == buttonId }) {
                return found
            }
        }
        return nil
    }

    static func defaultConfig() -> DeckConfigPayload {
        let mainButtons: [DeckButton] = [
            DeckButton(
                slotIndex: 0,
                label: "Terminal",
                accentColor: "#0A84FF",
                iconType: .sfSymbol,
                iconName: "terminal.fill",
                action: .runScript(directory: "~", command: "clear && fastfetch || uname -a")
            ),
            DeckButton(
                slotIndex: 1,
                label: "Safari",
                accentColor: "#5AC8FA",
                iconType: .sfSymbol,
                iconName: "safari.fill",
                action: .launchApp("/Applications/Safari.app")
            ),
            DeckButton(
                slotIndex: 2,
                label: "Spotify",
                accentColor: "#30D158",
                iconType: .sfSymbol,
                iconName: "music.note",
                action: .launchApp("/Applications/Spotify.app")
            ),
            DeckButton(
                slotIndex: 3,
                label: "Git Status",
                accentColor: "#FF9F0A",
                iconType: .sfSymbol,
                iconName: "arrow.triangle.branch",
                action: .runScript(directory: "~/Documents", command: "ls -la")
            ),
            DeckButton(
                slotIndex: 4,
                label: "Silenciar Mic",
                accentColor: "#FF453A",
                iconType: .sfSymbol,
                iconName: "mic.slash.fill",
                action: .media(.muteMic)
            ),
            DeckButton(
                slotIndex: 5,
                label: "Anterior",
                accentColor: "#BF5AF2",
                iconType: .sfSymbol,
                iconName: "backward.end.fill",
                action: .media(.previous)
            ),
            DeckButton(
                slotIndex: 6,
                label: "Play / Pausa",
                accentColor: "#30D158",
                iconType: .sfSymbol,
                iconName: "playpause.fill",
                action: .media(.playPause)
            ),
            DeckButton(
                slotIndex: 7,
                label: "Siguiente",
                accentColor: "#BF5AF2",
                iconType: .sfSymbol,
                iconName: "forward.end.fill",
                action: .media(.next)
            ),
            DeckButton(
                slotIndex: 8,
                label: "Vol -",
                accentColor: "#64D2FF",
                iconType: .sfSymbol,
                iconName: "speaker.wave.1.fill",
                action: .media(.volDown)
            ),
            DeckButton(
                slotIndex: 9,
                label: "Vol +",
                accentColor: "#64D2FF",
                iconType: .sfSymbol,
                iconName: "speaker.wave.3.fill",
                action: .media(.volUp)
            )
        ]

        let devButtons: [DeckButton] = [
            DeckButton(
                slotIndex: 0,
                label: "Monitor Top",
                accentColor: "#FF375F",
                iconType: .sfSymbol,
                iconName: "cpu.fill",
                action: .runScript(directory: "~", command: "top -o cpu")
            ),
            DeckButton(
                slotIndex: 1,
                label: "Docker PS",
                accentColor: "#0A84FF",
                iconType: .sfSymbol,
                iconName: "shippingbox.fill",
                action: .runScript(directory: "~", command: "docker ps")
            ),
            DeckButton(
                slotIndex: 2,
                label: "Finder",
                accentColor: "#5E5CE6",
                iconType: .sfSymbol,
                iconName: "folder.fill",
                action: .launchApp("/System/Library/CoreServices/Finder.app")
            )
        ]

        return DeckConfigPayload(pages: [
            DeckPage(name: "Principal", buttons: mainButtons),
            DeckPage(name: "Desarrollo", buttons: devButtons)
        ])
    }
}
