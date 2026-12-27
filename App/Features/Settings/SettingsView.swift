import SwiftUI
import SwingCore
import SwingSensors
import SwingSession

/// The golfer's height, which turns pixels into inches in camera mode.
struct HeightPicker: View {
    @Binding var selection: Double?

    var body: some View {
        Picker("Height", selection: $selection) {
            Text("Not set").tag(Double?.none)
            ForEach(54...84, id: \.self) { inches in Text(Self.text(inches)).tag(Double?.some(Double(inches))) }
        }
    }

    private static func text(_ inches: Int) -> String {
        let feet = "\(inches / 12) ft \(inches % 12) in"
        guard Locale.current.measurementSystem == .metric else { return feet }
        return "\(Int((Double(inches) * 2.54).rounded())) cm (\(feet))"
    }
}

struct SettingsView: View {
    private enum Route: Hashable { case targets, audio, sensors, diagnostics, export, backup, privacy }
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router
    @State private var confirmsErase = false
    @State private var path = LaunchOptions.has("-export") ? NavigationPath([Route.export]) : LaunchOptions.has("-openBackup") ? NavigationPath([Route.backup])
        : LaunchOptions.has("-openDiagnostics") ? NavigationPath([Route.diagnostics]) : LaunchOptions.has("-openAudio") ? NavigationPath([Route.audio]) : NavigationPath()

    var body: some View {
        @Bindable var controller = controller
        NavigationStack(path: $path) {
            SettingsForm {
                Section(heading: "You") {
                    Picker("Play", selection: Binding(get: { controller.settings.handedness }, set: {
                        controller.settings.handedness = $0; controller.settings.watchWrist = $0.leadWrist
                    })) { Text("Right-handed").tag(Handedness.right); Text("Left-handed").tag(Handedness.left) }
                    HeightPicker(selection: $controller.settings.heightInches)
                    Picker("Watch wrist", selection: $controller.settings.watchWrist) { Text("Left").tag(WristSide.left); Text("Right").tag(WristSide.right) }
                    Picker("Digital Crown side", selection: $controller.settings.watchCrown) { Text("Left").tag(CrownSide.left); Text("Right").tag(CrownSide.right) }
                    Picker("iPhone position", selection: $controller.settings.phonePlacement) { ForEach(PhonePlacement.allCases, id: \.self) { Text($0.shortName) } }
                }
                Section(heading: "Practice") {
                    NavigationLink("Targets for each club", value: Route.targets)
                    NavigationLink("Sounds and speech", value: Route.audio)
                }
                Section {
                    VStack(alignment: .leading) {
                        Text("Swing sensitivity")
                        Slider(value: $controller.settings.detectionSensitivity, in: 0...1) { Text("Swing sensitivity") }
                            minimumValueLabel: { Text("Strict").font(.caption) } maximumValueLabel: { Text("Sensitive").font(.caption) }
                    }
                } footer: { ListFooter("Raise this if swings are missed. Lower it if waggles or practice moves are counted. It applies from your next session.") }
                Section {
                    NavigationLink("Sensors and calibration", value: Route.sensors)
                    NavigationLink("Diagnostics", value: Route.diagnostics)
                    Toggle("Simulated sensors", isOn: Binding(get: { controller.settings.useSimulatedSensors }, set: controller.setSimulated))
                        .disabled(controller.isActive)
                } header: { ListHeading("Sensors") } footer: {
                    ListFooter(controller.isActive ? "End your session to change this." : "Practice with generated swings and no hardware. They’re labelled and kept apart from your real sessions.")
                }
                Section {
                    Toggle("Keep raw recordings", isOn: $controller.settings.keepRawRecordings)
                    Toggle("Save sessions as workouts", isOn: $controller.settings.saveWorkouts)
                    NavigationLink("Back up and restore", value: Route.backup)
                    NavigationLink("Export", value: Route.export)
                } header: { ListHeading("Your data") } footer: { ListFooter("Raw recordings draw the motion charts and use more storage. Workouts are saved to Health by your Apple Watch.") }
                Section {
                    NavigationLink("Privacy", value: Route.privacy)
                    Button("Show setup again") { controller.settings.hasCompletedOnboarding = false }.disabled(controller.isActive)
                    Button("Delete all data", role: .destructive) { confirmsErase = true }.foregroundStyle(Palette.bad).disabled(controller.isActive)
                } footer: {
                    ListFooter("Swingwright \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""). Free, with no ads or purchases.")
                }
            }
            .navigationTitle("Profile")
            .appDestinations()
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .targets: ClubTargetsView()
                case .audio: AudioSettingsView()
                case .sensors: DevicesView()
                case .diagnostics: DiagnosticsView()
                case .export: ExportView()
                case .backup: BackupView()
                case .privacy: PrivacyView()
                }
            }
            .confirmationDialog("Delete everything?", isPresented: $confirmsErase, titleVisibility: .visible) {
                Button("Delete all data", role: .destructive) {
                    BluetoothIMUManager.shared.forget(arm: .externalLeadArm)
                    BluetoothIMUManager.shared.forget(arm: .externalTrailArm)
                    Task {
                        await controller.deleteAllData()
                        MetronomeSettings.forgetPaces()
                        ProGraphic.forgetAll()
                        controller.settings.metronome.follow(router.club.stroke)
                    }
                }
            } message: { Text("This deletes every session, recording, calibration, sensor pairing and setting on this iPhone. You can’t undo it.") }
        }
    }
}

struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Form { Group { content }.listRowBackground(Palette.card) }
            .scrollContentBackground(.hidden)
            .background(CourseBackground())
    }
}

private struct ClubTargetsView: View {
    @Environment(PracticeController.self) private var controller
    var body: some View {
        SettingsForm {
            Section {
                ForEach(Club.allCases) { club in
                    NavigationLink { ClubTargetEditor(club: club) } label: {
                        LabeledContent(club.displayName, value: Format.ratio(controller.settings.targets(for: club).tempoRatio))
                    }
                }
            } footer: { ListFooter("These start at common values. They’re yours to set, and there is no single correct tempo.") }
        }
        .navigationTitle("Club targets")
    }
}

private struct ClubTargetEditor: View {
    let club: Club
    @Environment(PracticeController.self) private var controller

    var body: some View {
        SettingsForm {
            Section(heading: "Tempo") {
                TargetControls(club: club, target: .tempo)
                TargetControls(club: club, target: .backswing)
            }
            Section {
                TargetControls(club: club, target: .hipTurn)
                TargetControls(club: club, target: .headRotation)
            } header: { ListHeading("Body") } footer: { ListFooter("Turn a target off if you don’t want feedback on it.") }
            Section {
                Button("Restore defaults") { controller.settings.targets[club] = nil }.disabled(controller.settings.targets[club] == nil)
            }
        }
        .navigationTitle(club.displayName)
    }
}

private struct AudioSettingsView: View {
    @Environment(PracticeController.self) private var controller
    var body: some View {
        @Bindable var controller = controller
        let audio = controller.settings.audio
        SettingsForm {
            Section {
                Toggle("Chime after each swing", isOn: $controller.settings.audio.chimeEnabled)
                Toggle("Speak results", isOn: $controller.settings.audio.speechEnabled)
                Toggle("Warn when off target", isOn: $controller.settings.audio.warningsEnabled)
                Toggle("Haptic after each swing", isOn: $controller.settings.audio.hapticsEnabled)
                ValueSlider(title: "Volume", value: $controller.settings.audio.volume, range: 0...1, step: 0.05, text: Format.percent(audio.volume * 100))
            }
            Section {
                Toggle("Listen for club names", isOn: $controller.settings.audio.spokenLabelsEnabled)
            } header: { ListHeading("Spoken club names") } footer: {
                ListFooter("Say “seven iron” before a shot to change club and label the swing. The microphone stays on during practice, and speech is recognized on this iPhone and never saved. Some headphones play lower-quality audio while the microphone is on. It applies from your next session.")
            }
            if audio.speechEnabled {
                Section {
                    ForEach(audio.spokenMetrics) { Text($0.displayName) }
                        .onMove { controller.settings.audio.spokenMetrics.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { controller.settings.audio.spokenMetrics.remove(atOffsets: $0) }
                    Menu("Add a measurement") {
                        ForEach(MetricKind.allCases.filter { !audio.spokenMetrics.contains($0) }) { kind in
                            Button(kind.displayName) { controller.settings.audio.spokenMetrics.append(kind) }
                        }
                    }
                } header: { ListHeading("Read aloud, in this order") } footer: { ListFooter("Short lists work best between swings. A measurement is skipped when its sensor is missing.") }
            }
        }
        .toolbar { if audio.speechEnabled { EditButton() } }
        .navigationTitle("Sounds and speech")
    }
}

struct ExportView: View {
    private enum Scope: Hashable { case all, one(UUID) }
    private enum Stage { case idle, working, ready(URL), failed(String) }
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var format = ExportFormat.csv
    @State private var scope = Scope.all
    @State private var stage = Stage.idle

    var body: some View {
        SettingsForm {
            if library.sessions.isEmpty {
                Section { Text("There’s nothing to export yet. Record a session first.").foregroundStyle(Palette.inkSecondary) }
            } else {
                Section {
                    Picker("Sessions", selection: $scope) {
                        Text("All sessions (\(library.sessions.count))").tag(Scope.all)
                        ForEach(library.sessions) { Text($0.startDate.formatted(date: .abbreviated, time: .shortened) + ($0.isSimulated ? " (simulated)" : "")).tag(Scope.one($0.id)) }
                    }
                    Picker("Format", selection: $format) {
                        Text("Spreadsheet (CSV)").tag(ExportFormat.csv)
                        Text("Data (JSON)").tag(ExportFormat.json)
                        Text("Data with raw motion").tag(ExportFormat.jsonWithRaw)
                        Text("Raw motion (CSV)").tag(ExportFormat.rawCSV)
                    }
                } footer: { ListFooter(formatNote) }
                Section {
                    switch stage {
                    case .idle: Button("Prepare file", action: prepare)
                    case .working: HStack { ProgressView(); Text("Preparing your file") }
                    case .ready(let url): ShareLink("Share file", item: url)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.bad)
                        Button("Try again", action: prepare)
                    }
                }
            }
        }
        .navigationTitle("Export")
        #if DEBUG
        .task { if LaunchOptions.has("-export"), !library.sessions.isEmpty { prepare() } }
        #endif
        .onChange(of: format) { stage = .idle }
        .onChange(of: scope) { stage = .idle }
    }

    private var formatNote: String {
        switch format {
        case .csv: "One row for each swing. Opens in Numbers or Excel."
        case .json: "Sessions, swings and measurements for use in other software."
        case .rawCSV: "One row for each sensor reading. This file can be large."
        case .jsonWithRaw: "Everything, including sensor readings. This file can be large."
        }
    }

    private func prepare() {
        let ids: [UUID] = switch scope { case .all: library.sessions.map(\.id); case .one(let id): [id] }
        let requested = (format, scope)
        stage = .working
        Task {
            let result: Stage
            do { result = .ready(try await controller.store.export(sessionIDs: ids, format: requested.0)) }
            catch { result = .failed(error.localizedDescription) }
            // Ignore a result for options that have since changed.
            if requested == (format, scope) { stage = result }
        }
    }
}

private struct PrivacyView: View {
    var body: some View {
        Page {
            Card(spacing: 14) {
                Text("Your swings stay with you").font(.screenHeading)
                Text("Sessions, recordings and settings are stored on this iPhone. Your watch keeps motion only until it reaches your iPhone.")
                Text("Swingwright has no account, no server, no ads and no tracking. It never sends your data anywhere.")
                Text("The microphone is used only if you turn on spoken club names, and only during practice. Nothing it hears is kept.")
                Text("Data leaves your iPhone only when you share an export or a backup, save workouts to Health, or include the app in your own iPhone backup.")
                Text("“Delete all data” in Profile removes everything from the app. Workouts already in Health and files you exported are not affected.")
            }
            .foregroundStyle(Palette.ink)
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview { PreviewHost { SettingsView() } }
#endif
