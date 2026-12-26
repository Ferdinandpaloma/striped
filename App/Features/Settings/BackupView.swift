import SwiftUI
import SwingCore
import SwingSession
import UniformTypeIdentifiers

struct BackupView: View {
    private enum Backup { case idle, working, ready(URL), failed(String) }
    private enum Restore { case idle, working, done(Int), failed(String) }

    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var backup = Backup.idle
    @State private var restore = Restore.idle
    @State private var choosesFile = false

    var body: some View {
        SettingsForm {
            Section {
                if library.sessions.isEmpty {
                    Text("There’s nothing to back up yet.").foregroundStyle(Palette.inkSecondary)
                } else {
                    switch backup {
                    case .idle: Button("Create a backup", action: createBackup)
                    case .working: HStack { ProgressView(); Text("Creating your backup") }
                    case .ready(let url):
                        Label("Your backup is ready", systemImage: "checkmark.circle").foregroundStyle(Palette.good)
                        ShareLink("Save or share it", item: url)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.bad)
                        Button("Try again", action: createBackup)
                    }
                }
            } header: { ListHeading("Back up") } footer: {
                ListFooter("One file with your sessions, recordings, settings and calibrations. Save it to Files or iCloud Drive, or send it to a new iPhone. It isn’t encrypted, so keep it somewhere private.")
            }
            Section {
                switch restore {
                case .idle: EmptyView()
                case .working: HStack { ProgressView(); Text("Adding sessions") }
                case .done(let count):
                    Label(count == 0 ? "Everything in that backup is already here" : count == 1 ? "1 session added" : "\(count) sessions added",
                          systemImage: "checkmark.circle").foregroundStyle(Palette.good)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.bad)
                }
                Button("Choose a backup file") { choosesFile = true }.disabled(controller.isActive || isRestoring)
            } header: { ListHeading("Restore") } footer: {
                ListFooter(controller.isActive ? "End your session before restoring." : "Adds the sessions that aren’t on this iPhone. Nothing you already have is replaced.")
            }
        }
        .navigationTitle("Back up and restore")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: controller.storeRevision) { if case .ready = backup { backup = .idle } }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): add(url)
            case .failure(let error): finish(.failed(error.localizedDescription))
            }
        }
    }

    private var isRestoring: Bool { if case .working = restore { true } else { false } }

    private func createBackup() {
        backup = .working
        Task {
            do { backup = .ready(try await controller.store.backup()) }
            catch { backup = .failed(error.localizedDescription) }
        }
    }

    private func add(_ url: URL) {
        restore = .working
        Task {
            // Files outside the app need permission for as long as they are being read.
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            do { finish(.done(try await controller.restore(from: url))) }
            catch { finish(.failed(error.localizedDescription)) }
        }
    }

    private func finish(_ result: Restore) {
        restore = result
        let message: String = switch result {
        case .done(let count): count == 0 ? "Nothing new in that backup" : "\(count) sessions added"
        case .failed(let message): message
        case .idle, .working: ""
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
