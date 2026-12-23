import SwiftUI

@main
struct RecorderApp: App {
    @StateObject private var store: WorkspaceStore
    @StateObject private var audio: AudioController
    @StateObject private var transcription: TranscriptionController

    @MainActor
    init() {
        let store = WorkspaceStore()
        _store = StateObject(wrappedValue: store)
        _audio = StateObject(wrappedValue: AudioController(store: store))
        _transcription = StateObject(wrappedValue: TranscriptionController(store: store))
    }

    var body: some Scene {
        // WindowGroup could create competing stores for the same catalogue.
        // A single shared set of services belongs to the app.
        WindowGroup {
            WorkspaceView(store: store, audio: audio, transcription: transcription)
        }
    }
}
