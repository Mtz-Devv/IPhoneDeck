import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DeckEditorView: View {
    @ObservedObject var coordinator: AgentCoordinator

    @State private var draftConfig: DeckConfigPayload
    @State private var selectedPageId: String
    @State private var selectedSlotIndex: Int = 0
    @State private var symbolSearchText: String = ""
    @State private var importErrorMessage: String?

    init(coordinator: AgentCoordinator) {
        self.coordinator = coordinator
        let initial = coordinator.deckConfig
        _draftConfig = State(initialValue: initial)
        _selectedPageId = State(initialValue: initial.pages.first?.id ?? "")
    }

    private var selectedPageIndex: Int? {
        draftConfig.pages.firstIndex { $0.id == selectedPageId }
    }

    private var currentPage: DeckPage? {
        guard let idx = selectedPageIndex else { return nil }
        return draftConfig.pages[idx]
    }

    private var selectedButton: DeckButton? {
        currentPage?.button(at: selectedSlotIndex)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar
            Divider()
            HSplitView {
                pagesSidebar
                    .frame(minWidth: 200, idealWidth: 220, maxWidth: 260)
                gridCanvas
                    .frame(minWidth: 520, idealWidth: 580)
                inspectorPanel
                    .frame(minWidth: 300, idealWidth: 330, maxWidth: 380)
            }
        }
        .frame(minWidth: 1080, minHeight: 650)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            coordinator.commitPendingEditorChanges = {
                coordinator.saveAndSyncDeckConfig(draftConfig)
                draftConfig = coordinator.deckConfig
            }
        }
        .onChange(of: coordinator.editorSyncRevision) { _, _ in
            draftConfig = coordinator.deckConfig
            if !draftConfig.pages.contains(where: { $0.id == selectedPageId }) {
                selectedPageId = draftConfig.pages.first?.id ?? ""
            }
        }
        .alert("Error importando configuración", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) { importErrorMessage = nil }
        } message: {
            Text(importErrorMessage ?? "")
        }
    }

    private func markDirty() {
        coordinator.hasUnsavedEditorChanges = true
        coordinator.commitPendingEditorChanges = {
            coordinator.saveAndSyncDeckConfig(draftConfig)
            draftConfig = coordinator.deckConfig
        }
    }

    private var toolbarBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.grid.3x2.fill")
                .font(.title3)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text("Editor de iPhoneDeck")
                    .font(.headline)
                Text("Arrastra botones para organizar la cuadrícula 5×3. Sincronización cifrada en tiempo real.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                importDeckProfile()
            } label: {
                Label("Importar", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .help("Importar perfil JSON")

            Button {
                exportDeckProfile()
            } label: {
                Label("Exportar", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .help("Exportar perfil JSON")

            if coordinator.hasUnsavedEditorChanges {
                Label("Sin guardar", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)

                Button("Descartar") {
                    draftConfig = coordinator.deckConfig
                    selectedPageId = draftConfig.pages.first?.id ?? ""
                    coordinator.discardEditorChanges()
                }
                .buttonStyle(.bordered)
            } else {
                Label("Sincronizado", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            Button {
                coordinator.saveAndSyncDeckConfig(draftConfig)
                draftConfig = coordinator.deckConfig
            } label: {
                Label("Guardar y Sincronizar", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: [.command])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var pagesSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("PÁGINAS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    addNewPage()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Nueva página")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            List(selection: $selectedPageId) {
                ForEach($draftConfig.pages) { $page in
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.3x3")
                            .foregroundStyle(selectedPageId == page.id ? .blue : .secondary)
                        TextField("Nombre", text: $page.name)
                            .textFieldStyle(.plain)
                            .onChange(of: page.name) { _, _ in
                                markDirty()
                            }
                        Spacer()
                        Text("\(page.buttons.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                    .padding(.vertical, 3)
                    .tag(page.id)
                    .contextMenu {
                        Button("Duplicar página") {
                            duplicatePage(page)
                        }
                        if draftConfig.pages.count > 1 {
                            Button("Eliminar página", role: .destructive) {
                                deletePage(page.id)
                            }
                        }
                    }
                }
                .onMove { indices, newOffset in
                    draftConfig.pages.move(fromOffsets: indices, toOffset: newOffset)
                    markDirty()
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                Button {
                    addNewPage()
                } label: {
                    Label("Añadir página", systemImage: "plus.rectangle.on.rectangle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)

                Spacer()

                if draftConfig.pages.count > 1 {
                    Button(role: .destructive) {
                        deletePage(selectedPageId)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Eliminar página seleccionada")
                }
            }
            .padding(10)
        }
    }

    private var gridCanvas: some View {
        VStack(spacing: 16) {
            if let page = currentPage {
                HStack {
                    Text(page.name)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text("Cuadrícula 5 × 3 · Slot #\(selectedSlotIndex + 1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)

                VStack(spacing: 12) {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 5)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(0..<15, id: \.self) { slotIndex in
                            let button = page.button(at: slotIndex)
                            DeckSlotTileView(
                                slotIndex: slotIndex,
                                button: button,
                                isSelected: selectedSlotIndex == slotIndex
                            )
                            .onTapGesture {
                                selectedSlotIndex = slotIndex
                            }
                            .draggable("\(slotIndex)") {
                                DeckSlotTileView(slotIndex: slotIndex, button: button, isSelected: true)
                                    .frame(width: 96, height: 96)
                                    .opacity(0.85)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard let first = items.first, let sourceSlot = Int(first) else { return false }
                                moveOrSwapSlot(from: sourceSlot, to: slotIndex)
                                return true
                            }
                        }
                    }
                }
                .padding(20)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black)
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )
                )
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                .padding(.horizontal, 24)

                HStack(spacing: 12) {
                    if let btn = selectedButton {
                        Button {
                            coordinator.testExecuteButton(btn)
                        } label: {
                            Label("Probar acción en Mac", systemImage: "play.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    Text("Arrastra cualquier botón sobre otra casilla para moverlo o intercambiarlo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)

                Spacer()
            } else {
                ContentUnavailableView("Sin página seleccionada", systemImage: "square.grid.3x3")
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var inspectorPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("INSPECTOR · SLOT #\(selectedSlotIndex + 1)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if selectedButton != nil {
                        Button(role: .destructive) {
                            removeButton(at: selectedSlotIndex)
                        } label: {
                            Label("Vaciar", systemImage: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                if let binding = bindingForSelectedButton() {
                    inspectorForm(button: binding)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "plus.square.dashed")
                            .font(.system(size: 38))
                            .foregroundStyle(.secondary)
                        Text("Casilla vacía")
                            .font(.headline)
                        Text("Crea un botón en esta posición para abrir apps, lanzar comandos en Kitty/Terminal o controlar audio.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            createDefaultButton(at: selectedSlotIndex)
                        } label: {
                            Label("Crear botón aquí", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func inspectorForm(button: Binding<DeckButton>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Etiqueta")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Nombre del botón", text: button.label)
                .textFieldStyle(.roundedBorder)
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Color de acento")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(button.wrappedValue.accentColor)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(DeckPresets.accentColors, id: \.hex) { preset in
                    let isChosen = button.wrappedValue.accentColor.caseInsensitiveCompare(preset.hex) == .orderedSame
                    Circle()
                        .fill(Color(hex: preset.hex))
                        .frame(width: 24, height: 24)
                        .overlay(
                            Circle()
                                .stroke(Color.white, lineWidth: isChosen ? 2.5 : 0)
                        )
                        .shadow(color: isChosen ? Color(hex: preset.hex).opacity(0.6) : .clear, radius: 4)
                        .onTapGesture {
                            button.wrappedValue.accentColor = preset.hex
                            markDirty()
                        }
                        .help(preset.name)
                }
            }

            ColorPicker(
                "Color personalizado",
                selection: Binding(
                    get: { Color(hex: button.wrappedValue.accentColor) },
                    set: { newColor in
                        button.wrappedValue.accentColor = newColor.toHex()
                        markDirty()
                    }
                ),
                supportsOpacity: false
            )
            .font(.caption)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            Text("Ícono")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Tipo de ícono", selection: button.iconType) {
                ForEach(DeckIconType.allCases, id: \.self) { type in
                    Text(type.displayName).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if button.wrappedValue.iconType == .sfSymbol {
                TextField("Nombre SF Symbol (ej. terminal.fill)", text: Binding(
                    get: { button.wrappedValue.iconName ?? "" },
                    set: { newValue in
                        button.wrappedValue.iconName = newValue
                        button.wrappedValue.iconBase64 = nil
                        button.wrappedValue.iconSourcePath = "sf:\(newValue)"
                        markDirty()
                    }
                ))
                .textFieldStyle(.roundedBorder)

                TextField("Filtrar símbolos...", text: $symbolSearchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                let filteredSymbols = DeckPresets.curatedSymbols.filter {
                    symbolSearchText.isEmpty || $0.localizedCaseInsensitiveContains(symbolSearchText)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                    ForEach(filteredSymbols, id: \.self) { symbol in
                        let selected = button.wrappedValue.iconName == symbol
                        Button {
                            button.wrappedValue.iconName = symbol
                            button.wrappedValue.iconBase64 = nil
                            button.wrappedValue.iconSourcePath = "sf:\(symbol)"
                            markDirty()
                        } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14))
                                .frame(width: 32, height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(selected ? Color(hex: button.wrappedValue.accentColor).opacity(0.28) : Color.secondary.opacity(0.12))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(selected ? Color(hex: button.wrappedValue.accentColor) : .clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(symbol)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if let img = NSImage.fromBase64(button.wrappedValue.iconBase64) {
                        Image(nsImage: img)
                            .resizable()
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: 40, height: 40)
                            .overlay(Image(systemName: "app.dashed").foregroundStyle(.secondary))
                    }

                    Button("Elegir ícono de .app...") {
                        if let path = pickApplicationBundle() {
                            button.wrappedValue.iconBase64 = IconRenderer.appIconBase64(forAppPath: path)
                            button.wrappedValue.iconSourcePath = path
                            markDirty()
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }

        Divider()

        VStack(alignment: .leading, spacing: 10) {
            Text("Acción")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Tipo de acción", selection: button.action.type) {
                ForEach(DeckActionType.allCases, id: \.self) { actionType in
                    Text(actionType.displayName).tag(actionType)
                }
            }
            .labelsHidden()
            .onChange(of: button.wrappedValue.action.type) { _, newType in
                if newType == .mediaCommand && button.wrappedValue.action.mediaCommand == nil {
                    button.wrappedValue.action.mediaCommand = .playPause
                }
                if newType == .runScript && (button.wrappedValue.action.workingDirectory ?? "").isEmpty {
                    button.wrappedValue.action.workingDirectory = "~"
                }
                markDirty()
            }

            switch button.wrappedValue.action.type {
            case .launchApp:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ruta de la aplicación (.app)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("/Applications/Safari.app", text: Binding(
                            get: { button.wrappedValue.action.appPath ?? "" },
                            set: { newPath in
                                button.wrappedValue.action.appPath = newPath
                                if button.wrappedValue.iconType == .appIcon,
                                   let refreshed = IconRenderer.appIconBase64(forAppPath: newPath) {
                                    button.wrappedValue.iconBase64 = refreshed
                                    button.wrappedValue.iconSourcePath = newPath
                                }
                                markDirty()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)

                        Button("Elegir...") {
                            if let path = pickApplicationBundle() {
                                button.wrappedValue.action.appPath = path
                                let appName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                                if button.wrappedValue.label.isEmpty || button.wrappedValue.label == "Nuevo botón" {
                                    button.wrappedValue.label = appName
                                }
                                if let iconB64 = IconRenderer.appIconBase64(forAppPath: path) {
                                    button.wrappedValue.iconType = .appIcon
                                    button.wrappedValue.iconBase64 = iconB64
                                    button.wrappedValue.iconSourcePath = path
                                }
                                markDirty()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

            case .runScript:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Directorio de trabajo (Kitty / Terminal)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("~/Documents/proyecto", text: Binding(
                            get: { button.wrappedValue.action.workingDirectory ?? "~" },
                            set: {
                                button.wrappedValue.action.workingDirectory = $0
                                markDirty()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)

                        Button("Carpeta...") {
                            if let dir = pickDirectory() {
                                button.wrappedValue.action.workingDirectory = dir
                                markDirty()
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("Comando shell")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { button.wrappedValue.action.command ?? "" },
                        set: {
                            button.wrappedValue.action.command = $0
                            markDirty()
                        }
                    ))
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 84)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                }

            case .mediaCommand:
                Picker("Comando", selection: Binding(
                    get: { button.wrappedValue.action.mediaCommand ?? .playPause },
                    set: { newCmd in
                        button.wrappedValue.action.mediaCommand = newCmd
                        markDirty()
                    }
                )) {
                    ForEach(MediaCommandType.allCases) { cmd in
                        Label(cmd.displayName, systemImage: cmd.defaultSymbol).tag(cmd)
                    }
                }
            }
        }
    }

    private func importDeckProfile() {
        let panel = NSOpenPanel()
        panel.title = "Importar perfil de iPhoneDeck (.json)"
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(DeckConfigPayload.self, from: data)
            guard !decoded.pages.isEmpty else {
                importErrorMessage = "El archivo JSON no contiene ninguna página válida."
                return
            }
            draftConfig = decoded
            selectedPageId = decoded.pages.first?.id ?? ""
            selectedSlotIndex = 0
            markDirty()
        } catch {
            importErrorMessage = "No se pudo leer el archivo JSON: \(error.localizedDescription)"
        }
    }

    private func exportDeckProfile() {
        let panel = NSSavePanel()
        panel.title = "Exportar perfil de iPhoneDeck"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "iphonedeck_profile.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(draftConfig)
            try data.write(to: url, options: .atomic)
        } catch {
            importErrorMessage = "No se pudo exportar el archivo: \(error.localizedDescription)"
        }
    }

    private func bindingForSelectedButton() -> Binding<DeckButton>? {
        guard let pageIdx = selectedPageIndex,
              let btnIdx = draftConfig.pages[pageIdx].buttons.firstIndex(where: { $0.slotIndex == selectedSlotIndex }) else {
            return nil
        }

        return Binding(
            get: { draftConfig.pages[pageIdx].buttons[btnIdx] },
            set: { newValue in
                draftConfig.pages[pageIdx].buttons[btnIdx] = newValue
                markDirty()
            }
        )
    }

    private func createDefaultButton(at slotIndex: Int) {
        guard let pageIdx = selectedPageIndex else { return }
        let newBtn = DeckButton(
            slotIndex: slotIndex,
            label: "Nuevo botón",
            accentColor: "#0A84FF",
            iconType: .sfSymbol,
            iconName: "bolt.fill",
            iconBase64: nil,
            iconSourcePath: "sf:bolt.fill",
            action: .runScript(directory: "~", command: "echo 'Hola desde iPhoneDeck'")
        )
        draftConfig.pages[pageIdx].buttons.append(newBtn)
        markDirty()
    }

    private func removeButton(at slotIndex: Int) {
        guard let pageIdx = selectedPageIndex else { return }
        draftConfig.pages[pageIdx].buttons.removeAll { $0.slotIndex == slotIndex }
        markDirty()
    }

    private func moveOrSwapSlot(from sourceSlot: Int, to targetSlot: Int) {
        guard sourceSlot != targetSlot, let pageIdx = selectedPageIndex else { return }
        let sourceIdx = draftConfig.pages[pageIdx].buttons.firstIndex { $0.slotIndex == sourceSlot }
        let targetIdx = draftConfig.pages[pageIdx].buttons.firstIndex { $0.slotIndex == targetSlot }

        if let sIdx = sourceIdx, let tIdx = targetIdx {
            draftConfig.pages[pageIdx].buttons[sIdx].slotIndex = targetSlot
            draftConfig.pages[pageIdx].buttons[tIdx].slotIndex = sourceSlot
            selectedSlotIndex = targetSlot
            markDirty()
        } else if let sIdx = sourceIdx {
            draftConfig.pages[pageIdx].buttons[sIdx].slotIndex = targetSlot
            selectedSlotIndex = targetSlot
            markDirty()
        }
    }

    private func addNewPage() {
        let newPage = DeckPage(name: "Página \(draftConfig.pages.count + 1)")
        draftConfig.pages.append(newPage)
        selectedPageId = newPage.id
        selectedSlotIndex = 0
        markDirty()
    }

    private func duplicatePage(_ page: DeckPage) {
        let copiedButtons = page.buttons.map { btn in
            DeckButton(
                id: UUID().uuidString,
                slotIndex: btn.slotIndex,
                label: btn.label,
                accentColor: btn.accentColor,
                iconType: btn.iconType,
                iconName: btn.iconName,
                iconBase64: btn.iconBase64,
                iconSourcePath: btn.iconSourcePath,
                action: btn.action
            )
        }
        let copy = DeckPage(name: "\(page.name) (Copia)", buttons: copiedButtons)
        draftConfig.pages.append(copy)
        selectedPageId = copy.id
        markDirty()
    }

    private func deletePage(_ id: String) {
        guard draftConfig.pages.count > 1 else { return }
        draftConfig.pages.removeAll { $0.id == id }
        if selectedPageId == id {
            selectedPageId = draftConfig.pages.first?.id ?? ""
        }
        markDirty()
    }

    private func pickApplicationBundle() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar aplicación (.app)"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func pickDirectory() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar directorio de trabajo"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

private struct DeckSlotTileView: View {
    let slotIndex: Int
    let button: DeckButton?
    let isSelected: Bool

    var body: some View {
        ZStack {
            if let button {
                let accent = Color(hex: button.accentColor)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(
                                isSelected ? Color.white : accent.opacity(0.85),
                                lineWidth: isSelected ? 2.5 : 1.5
                            )
                    )
                    .shadow(color: accent.opacity(0.35), radius: 8)

                VStack(spacing: 8) {
                    buttonIcon(for: button, accent: accent)
                    Text(button.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                }
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(
                                isSelected ? Color.blue : Color.white.opacity(0.12),
                                style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: [5, 4])
                            )
                    )

                VStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text("\(slotIndex + 1)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.2))
                }
            }
        }
        .aspectRatio(1.0, contentMode: .fit)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func buttonIcon(for button: DeckButton, accent: Color) -> some View {
        switch button.iconType {
        case .appIcon:
            if let nsImage = NSImage.fromBase64(button.iconBase64) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(accent)
            }
        case .sfSymbol:
            Image(systemName: button.iconName ?? "star.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(accent)
        }
    }
}
