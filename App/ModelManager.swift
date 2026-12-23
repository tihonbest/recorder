import Foundation
import SwiftUI
import UniformTypeIdentifiers
import os

enum ModelFile: String, CaseIterable, Identifiable {
    case qwen, whisper
    var id: Self { self }
    var title: String { self == .qwen ? "Qwen 2.5 Instruct" : "Whisper" }
    var ext: String { self == .qwen ? "gguf" : "bin" }
    var url: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(rawValue).appendingPathExtension(ext)
    }
    var bytes: Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    func install(_ source: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        let tmp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try fm.copyItem(at: source, to: tmp)
        let handle = try FileHandle(forReadingFrom: tmp)
        defer { try? handle.close() }
        let expected = self == .qwen ? Data("GGUF".utf8) : Data("lmgg".utf8)
        guard try handle.read(upToCount: 4) == expected, try handle.seekToEnd() > 1_000_000
        else { throw CocoaError(.fileReadCorruptFile) }
        if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) }
        else { try fm.moveItem(at: tmp, to: url) }
    }
}

struct ModelSettings: View {
    @State private var selecting = false
    @State private var target = ModelFile.qwen
    @State private var removing: ModelFile?
    @State private var working = false
    @State private var errorText: String?
    @State private var revision = 0
    @AppStorage("speechBackend") private var backend = "auto"
    @AppStorage("gpu") private var gpu = false
    @AppStorage("temperature") private var temperature = 0.5
    @AppStorage("maxTokens") private var limit = 384
    var body: some View {
        Section("Модели на устройстве") {
            ForEach(ModelFile.allCases) { model in
                HStack {
                    VStack(alignment: .leading) {
                        Text(model.title)
                        Text(model.bytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(model.bytes), countStyle: .file)
                            : "Выбери файл ." + model.ext).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("Выбрать файл") { target = model; selecting = true }
                        if model.bytes > 0 {
                            Button("Удалить модель", role: .destructive) { removing = model }
                        }
                    } label: { Label("Файл", systemImage: "folder") }
                }
            }.id(revision).disabled(working)
            if working { ProgressView("Импорт модели") }
            if let errorText { Text(errorText).foregroundStyle(.orange) }
            Picker("Распознавание", selection: $backend) {
                Text("Авто").tag("auto")
                Text("Apple").tag("apple")
                Text("Whisper").tag("whisper")
            }
            Text("Авто выбирает локальный Apple Speech и при его недоступности использует установленный Whisper. Для русского нужен многоязычный Whisper.").font(.footnote)
            Toggle("GPU для Qwen", isOn: $gpu)
            LabeledContent("Температура", value: temperature.formatted(.number.precision(.fractionLength(1))))
            Slider(value: $temperature, in: 0.1...1, step: 0.1)
            Stepper("До \(limit) токенов", value: $limit, in: 128...768, step: 128)
            Text("Используй модели из доверенного источника. Для первого запуска подойдёт Qwen 2.5 Instruct 0.5B Q4. Большая модель может не поместиться в памяти.").font(.footnote)
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
            let model = target
            working = true
            errorText = nil
            Task {
                defer { working = false; revision += 1 }
                do {
                    let source = try result.get()
                    try await Task.detached { try model.install(source) }.value
                } catch { errorText = error.localizedDescription }
            }
        }
        .confirmationDialog("Удалить модель с этого устройства?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            if let removing {
                Button("Удалить " + removing.title, role: .destructive) {
                    do { try FileManager.default.removeItem(at: removing.url); revision += 1 }
                    catch { errorText = error.localizedDescription }
                }
            }
        }
    }
}
