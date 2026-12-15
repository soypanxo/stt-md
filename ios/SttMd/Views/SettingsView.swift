import SwiftUI
import UniformTypeIdentifiers

/// The window's "Configuración", plus what only the phone needs: where the
/// notes go.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var geminiKey = ""
    @State private var githubToken = ""
    @State private var connection: String?
    @State private var keychainError: String?
    @State private var checking = false
    @State private var micGranted = Recorder.hasPermission
    @State private var recordingsSize = 0
    @State private var pickingFolder = false
    @State private var folderError: String?
    @State private var promptCopied = false

    var body: some View {
        @Bindable var settings = model.settings
        VStack(spacing: 0) {
            Cabecera(titulo: "Ajustes")
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Grupo(titulo: "Botón de acción") {
                        Fila(
                            titulo: "Grabar sin abrir la app",
                            detalle: "En Ajustes del iPhone → Botón de acción → Controles, elige «Grabar reunión» de stt-md. Un toque empieza y otro detiene."
                        )
                    }

                    Grupo(titulo: "Permisos") {
                        Fila(titulo: "Micrófono", detalle: micGranted ? "Concedido" : "Sin permiso: no se puede grabar") {
                            if !micGranted {
                                Button(Recorder.permissionUndetermined ? "Permitir" : "Abrir Ajustes") { askForMicrophone() }
                                    .buttonStyle(BotonChico())
                            }
                        }
                    }

                    Grupo(titulo: "Transcripción") {
                        Fila(titulo: "Modelo de Whisper", detalle: modelStatus) {
                            if !Transcriber.isDownloaded(settings.whisperModel) {
                                Button("Descargar") { model.processor.prepareModel() }
                                    .buttonStyle(BotonChico())
                                    .disabled(model.processor.isRunning)
                            }
                        }
                        Campo(
                            titulo: "Variante",
                            ayuda: "large-v3-v20240930_626MB es el turbo que recomienda WhisperKit para iPhone. tiny o base sirven para probar.",
                            texto: $settings.whisperModel
                        )
                        Campo(titulo: "Idioma", ayuda: "Código de dos letras, o auto.", texto: $settings.language)
                        Campo(
                            titulo: "Vocabulario",
                            ayuda: "Nombres propios y términos que Whisper debe escribir bien. Opcional.",
                            placeholder: "Reunión de trabajo. Nombres: …",
                            texto: $settings.whisperPrompt,
                            lineas: 2
                        )
                    }

                    Grupo(titulo: "Resumen") {
                        Fila(titulo: "API key de Gemini", detalle: settings.hasGeminiKey ? "Guardada en el Llavero" : "Opcional. Sin ella la nota se guarda solo con la transcripción") {
                            if settings.hasGeminiKey {
                                Button("Quitar") { settings.setGeminiKey(nil) }.buttonStyle(BotonChico())
                            } else if !geminiKey.isEmpty {
                                Button("Guardar") { saveGeminiKey() }.buttonStyle(BotonChico())
                            }
                        }
                        if !settings.hasGeminiKey {
                            Campo(titulo: "Pegar la key", placeholder: "AIza…", texto: $geminiKey, secreto: true)
                                .onSubmit { saveGeminiKey() }
                        }
                        Campo(titulo: "Modelo", texto: $settings.geminiModel)
                    }

                    Grupo(titulo: "Dónde se guardan las notas") {
                        ForEach(Destination.allCases, id: \.self) { destination in
                            Button {
                                settings.destination = destination
                                connection = nil
                                model.processor.kick()
                                Task { await model.syncVault(force: true) }
                            } label: {
                                Fila(titulo: destination.label, detalle: destination.detail) {
                                    Image(systemName: settings.destination == destination ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(settings.destination == destination ? Color.texto : Color.texto3)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(settings.destination == destination ? .isSelected : [])
                        }
                    }

                    switch settings.destination {
                    case .phone:
                        Grupo(titulo: "En el iPhone") {
                            carpetaDeReuniones
                        }
                    case .folder:
                        Grupo(titulo: "Carpeta") {
                            Fila(titulo: "Carpeta elegida", detalle: folderError ?? settings.folderName ?? "Ninguna todavía") {
                                Button(settings.folderName == nil ? "Elegir" : "Cambiar") { pickingFolder = true }
                                    .buttonStyle(BotonChico())
                            }
                            carpetaDeReuniones
                            carpetaDeAreas
                        }
                    case .github:
                        repositorio
                    }

                    Grupo(titulo: "Grabaciones") {
                        Fila(
                            titulo: "Audio en el teléfono",
                            detalle: ByteCountFormatter.string(fromByteCount: Int64(recordingsSize), countStyle: .file)
                        ) {
                            Button("Borrar lo ya guardado") {
                                model.store.deleteUploadedAudio()
                                recordingsSize = model.store.recordingsSize
                            }
                            .buttonStyle(BotonChico())
                        }
                    }

                    Text("stt-md \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") · iPhone")
                        .font(.mono(11, relativeTo: .caption1))
                        .foregroundStyle(Color.texto3)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.fondo)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            guard case let .success(url) = result else { return }
            if model.settings.setFolder(url) {
                folderError = nil
                model.processor.kick()
                Task { await model.syncVault(force: true) }
            } else {
                folderError = "iOS no dejó guardar el acceso a esa carpeta: prueba con otra."
            }
        }
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, _ in refresh() }
    }

    private var carpetaDeReuniones: some View {
        @Bindable var settings = model.settings
        return Campo(
            titulo: "Carpeta de reuniones",
            ayuda: "Dentro de la carpeta de notas, igual que meetings_dir en el Mac. Acepta {year}, {month}, {week} y {date}. Vacía, las notas quedan en la raíz.",
            texto: $settings.meetingsDir
        )
    }

    private var carpetaDeAreas: some View {
        @Bindable var settings = model.settings
        return Campo(
            titulo: "Carpeta de áreas",
            ayuda: "Igual que areas_dir en el Mac. Solo cuenta si el Mac mantiene este vault; vacía, la nota no lleva área.",
            placeholder: "areas",
            texto: $settings.areasDir
        )
    }

    private var repositorio: some View {
        @Bindable var settings = model.settings
        return Grupo(titulo: "Repositorio git") {
            Fila(
                titulo: "¿No sabes cómo configurarlo?",
                detalle: promptCopied
                    ? "Copiado. Pégalo en tu agente (Claude, ChatGPT…) y te guía paso a paso."
                    : "Copia un prompt para que tu agente te ayude a crear el repositorio y el token."
            ) {
                Button(promptCopied ? "Copiado" : "Copiar prompt") {
                    UIPasteboard.general.string = AgentPrompt.github
                    promptCopied = true
                }
                .buttonStyle(BotonChico())
            }
            Campo(
                titulo: "Repositorio del vault",
                ayuda: "La nota se agrega con un commit y el Mac la recibe en su próximo pull.",
                placeholder: "usuario/repositorio",
                texto: $settings.repository
            )
            Fila(titulo: "Token", detalle: settings.hasGithubToken ? "Guardado en el Llavero" : keychainError ?? "Con permiso de lectura y escritura sobre el contenido de ese repositorio") {
                if settings.hasGithubToken {
                    Button("Quitar") { settings.setGithubToken(nil) }.buttonStyle(BotonChico())
                } else if !githubToken.isEmpty {
                    Button("Guardar") { saveGithubToken() }.buttonStyle(BotonChico())
                }
            }
            if !settings.hasGithubToken {
                Campo(titulo: "Pegar el token", placeholder: "github_pat_… o ghp_…", texto: $githubToken, secreto: true)
                    .onSubmit { saveGithubToken() }
            }
            carpetaDeReuniones
            carpetaDeAreas
            Campo(titulo: "Rama", ayuda: "Vacía usa la rama principal del repositorio.", placeholder: "main", texto: $settings.branch)
            Fila(titulo: "Conexión", detalle: connection ?? "Comprueba que el token llega al repositorio") {
                Button(checking ? "Probando…" : "Probar") { checkConnection() }
                    .buttonStyle(BotonChico())
                    .disabled(checking)
            }
        }
    }

    private var modelStatus: String {
        if let activity = model.processor.activity, activity.job == nil {
            let percent = activity.stage.fraction.map { " \(Int($0 * 100)) %" } ?? ""
            return activity.stage.label + percent
        }
        if let error = model.processor.modelError { return error }
        return Transcriber.isDownloaded(model.settings.whisperModel)
            ? "En el teléfono"
            : "Sin descargar: se baja sola con la primera reunión"
    }

    private func refresh() {
        micGranted = Recorder.hasPermission
        recordingsSize = model.store.recordingsSize
    }

    private func askForMicrophone() {
        if Recorder.permissionUndetermined {
            Task {
                _ = await Recorder.requestPermission()
                micGranted = Recorder.hasPermission
            }
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private func saveGeminiKey() {
        guard !geminiKey.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard model.settings.setGeminiKey(geminiKey), model.settings.hasGeminiKey else {
            keychainError = "El Llavero del teléfono no quiso guardar la key."
            return
        }
        geminiKey = ""
        model.processor.kick()
    }

    private func saveGithubToken() {
        guard !githubToken.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard model.settings.setGithubToken(githubToken), model.settings.hasGithubToken else {
            keychainError = "El Llavero del teléfono no quiso guardar el token."
            return
        }
        keychainError = nil
        githubToken = ""
        connection = nil
        model.processor.kick()
    }

    private func checkConnection() {
        // A token still sitting in the field counts as the one to try.
        if !model.settings.hasGithubToken, !githubToken.isEmpty { saveGithubToken() }
        let config = model.settings.config
        guard let github = config.github else {
            connection = !config.hasRepository
                ? "El repositorio va como usuario/repositorio, y ahora dice «\(model.settings.repository)»."
                : "Falta el token: pégalo arriba y toca Guardar."
            return
        }
        checking = true
        connection = "Probando \(config.repository)…"
        Task {
            do {
                let branch = config.branch.isEmpty ? try await github.defaultBranch() : config.branch
                let vocabulary = try await Vocabulary.fetch(from: github, branch: branch, areasDir: config.areasDir)
                vocabulary.cache()
                connection = "Conectado a \(branch): \(vocabulary.wikilinks.count) notas, \(vocabulary.areas.count) áreas, \(vocabulary.tags.count) etiquetas"
                model.processor.kick()
            } catch {
                connection = error.localizedDescription
            }
            checking = false
        }
    }
}
