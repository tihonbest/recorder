import SwiftUI
import RecorderCore
import PencilKit
import Vision
import UniformTypeIdentifiers

struct DrawingEditor: View {
    let item: RecorderCore.LibraryItem
    @ObservedObject var store: WorkspaceStore
    @State private var selected: UUID?
    @State private var document: OutputDocument?
    @State private var exporting = false
    @State private var deleting = false
    @State private var recognizing = false
    @State private var showingOCR = false
    @AppStorage("stabilization") private var smoothing = 0.0
    @AppStorage("fingerWriting") private var fingerWriting = true
    private var pages: [UUID] { [item.id] + (item.pageIDs ?? []) }
    private var page: UUID { selected ?? item.id }
    private var current: Int { pages.firstIndex(of: page) ?? 0 }
    private var paper: String { item.paper ?? "Чистая" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Назад", systemImage: "chevron.left") { selected = pages[current - 1] }
                    .disabled(current == 0).labelStyle(.iconOnly)
                Menu("\(current + 1) / \(pages.count)") {
                    ForEach(pages.indices, id: \.self) { i in
                        Button("Страница \(i + 1)") { selected = pages[i] }
                    }
                }
                Button("Вперёд", systemImage: "chevron.right") { selected = pages[current + 1] }
                    .disabled(current + 1 >= pages.count).labelStyle(.iconOnly)
                Spacer()
                Button("Добавить", systemImage: "plus.rectangle.on.rectangle") { addPage() }.labelStyle(.iconOnly)
                Menu {
                    Picker("Бумага", selection: Binding(get: { paper }, set: { value in
                        do { try store.update(item.id) { $0.paper = value } } catch { store.report(error) }
                    })) {
                        ForEach(["Чистая", "Клетка", "Линейка", "Точки"], id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Стабилизация штриха", selection: $smoothing) {
                        Text("Выкл.").tag(0.0)
                        Text("Лёгкая").tag(0.25)
                        Text("Средняя").tag(0.55)
                        Text("Сильная").tag(0.85)
                    }
                    Toggle("Письмо пальцем", isOn: $fingerWriting)
                    Button("Распознать страницу", systemImage: "text.viewfinder") { recognize() }.disabled(recognizing)
                    if item.ocr?[page] != nil { Button("Текст страницы") { showingOCR = true } }
                    Button("Экспорт PDF", systemImage: "square.and.arrow.up") { export() }
                    Button("Удалить страницу", systemImage: "trash", role: .destructive) { deleting = true }
                        .disabled(page == item.id)
                } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Параметры блокнота")
                if recognizing { ProgressView() }
            }.padding(12)
            Divider()
            DrawingPage(owner: item.id, id: page, store: store, paper: paper, smoothing: smoothing, finger: fingerWriting)
                .id(page)
        }
        .confirmationDialog("Удалить текущую страницу?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { removePage() }
        }
        .sheet(isPresented: $showingOCR) {
            NavigationStack {
                ScrollView { Text(store.item(item.id)?.ocr?[page] ?? "Текст не найден").textSelection(.enabled).padding() }
                    .navigationTitle("Текст страницы")
                    .toolbar { Button("Готово") { showingOCR = false } }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .pdf, defaultFilename: item.title + ".pdf") {
            if case .failure(let error) = $0 { store.report(error) }
        }
    }

    private func addPage() {
        let id = UUID()
        do {
            try store.update(item.id) { $0.pageIDs = ($0.pageIDs ?? []) + [id] }
            selected = id
        } catch { store.report(error) }
    }

    private func removePage() {
        let id = page
        guard id != item.id else { return }
        do {
            let next = pages[max(0, current - 1)]
            try store.update(item.id) {
                $0.pageIDs?.removeAll { $0 == id }
                $0.ocr?[id] = nil
            }
            selected = next
            try store.repository.removeAsset(for: RecorderCore.LibraryItem(id: id, kind: .canvas, title: ""))
        } catch { store.report(error) }
    }

    private func recognize() {
        let id = page
        recognizing = true
        Task {
            defer { recognizing = false }
            do {
                let drawing = try store.drawing(id)
                let original = drawing.dataRepresentation()
                guard !drawing.bounds.isEmpty,
                      let image = drawing.image(from: CGRect(x: 0, y: 0, width: 900, height: 1200), scale: 2).cgImage
                else { throw CocoaError(.fileReadCorruptFile) }
                let text = try await Task.detached(priority: .userInitiated) {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["ru-RU","en-US"]
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                }.value
                guard let latest = store.item(item.id), id == item.id || latest.pageIDs?.contains(id) == true,
                      try store.drawing(id).dataRepresentation() == original else { return }
                guard !text.isEmpty else { store.alert = "Не удалось распознать текст на странице."; return }
                try store.update(item.id) {
                    var pages = $0.ocr ?? [:]
                    pages[id] = text
                    $0.ocr = pages
                }
                if id == page { showingOCR = true }
            } catch { store.report(error) }
        }
    }

    private func export() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 1200)
        var failure: Error?
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for id in pages {
                do {
                    let drawing = try store.drawing(id)
                    context.beginPage()
                    Paper.draw(paper, in: bounds, context: context.cgContext)
                    UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                        drawing.image(from: bounds, scale: 2).draw(in: bounds)
                    }
                } catch { failure = error; break }
            }
        }
        if let failure { store.report(failure); return }
        document = OutputDocument(data)
        exporting = true
    }
}

private struct DrawingPage: View {
    let owner: UUID
    let id: UUID
    let store: WorkspaceStore
    let paper: String
    let smoothing: Double
    let finger: Bool
    @State private var initial: PKDrawing?
    @State private var failure: String?
    var body: some View {
        Group {
            if let initial {
                PencilCanvas(initial: initial, paper: paper, smoothing: smoothing, finger: finger) { data in
                    guard let book = store.item(owner), owner == id || book.pageIDs?.contains(id) == true else { return true }
                    do {
                        try store.repository.writeDrawing(data, for: RecorderCore.LibraryItem(id: id, kind: .canvas, title: ""))
                        if book.ocr?[id] != nil { try store.update(owner) { $0.ocr?[id] = nil } }
                        return true
                    } catch { store.report(error); return false }
                }
            } else if let failure {
                ContentUnavailableView("Лист недоступен", systemImage: "pencil.slash", description: Text(failure))
            } else { ProgressView() }
        }.task { do { initial = try store.drawing(id) } catch { failure = error.localizedDescription } }
    }
}

private final class Paper: UIView {
    var style = "Чистая" { didSet { if oldValue != style { setNeedsDisplay() } } }
    override func draw(_ rect: CGRect) {
        if let context = UIGraphicsGetCurrentContext() { Self.draw(style, in: bounds, context: context) }
    }
    static func draw(_ style: String, in bounds: CGRect, context: CGContext) {
        guard style != "Чистая" else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let color = UIColor.systemGray.withAlphaComponent(0.33).cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(0.6)
        for y in stride(from: CGFloat(24), through: bounds.height, by: 24) {
            if style == "Точки" {
                for x in stride(from: CGFloat(24), through: bounds.width, by: 24) {
                    context.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                }
            } else {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
        }
        if style == "Клетка" {
            for x in stride(from: CGFloat(24), through: bounds.width, by: 24) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: bounds.height))
            }
        }
        context.strokePath()
    }
}

private struct PencilCanvas: UIViewRepresentable {
    let initial: PKDrawing
    let paper: String
    let smoothing: Double
    let finger: Bool
    let save: (Data) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(save: save) }

    func makeUIView(context: Context) -> AttachableCanvas {
        let view = AttachableCanvas()
        view.drawing = initial
        view.drawingPolicy = finger ? .anyInput : .pencilOnly
        view.paper.style = paper
        view.paper.isUserInteractionEnabled = false
        view.paper.backgroundColor = .clear
        view.paper.isOpaque = false
        view.insertSubview(view.paper, at: 0)
        context.coordinator.smoothing = smoothing
        view.tool = PKInkingTool(.pen, color: .label, width: 3)
        view.backgroundColor = .systemBackground
        view.alwaysBounceVertical = true
        view.contentSize = CGSize(width: 900, height: 1200)
        view.minimumZoomScale = 0.35
        view.maximumZoomScale = 3
        view.delegate = context.coordinator
        context.coordinator.canvas = view
        view.onAttach = { [weak coordinator = context.coordinator] in coordinator?.activate() }
        return view
    }

    func updateUIView(_ view: AttachableCanvas, context: Context) {
        view.paper.style = paper
        view.drawingPolicy = finger ? .anyInput : .pencilOnly
        context.coordinator.smoothing = smoothing
    }

    static func dismantleUIView(_ view: AttachableCanvas, coordinator: Coordinator) {
        coordinator.flush()
        coordinator.picker.setVisible(false, forFirstResponder: view)
        coordinator.picker.removeObserver(view)
        view.onAttach = nil
        view.delegate = nil
    }

    final class AttachableCanvas: PKCanvasView {
        let paper = Paper(frame: CGRect(x: 0, y: 0, width: 900, height: 1200))
        override func layoutSubviews() {
            super.layoutSubviews()
            paper.frame = CGRect(x: 0, y: 0, width: 900 * zoomScale, height: 1200 * zoomScale)
        }
        var onAttach: (() -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttach?() }
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let picker = PKToolPicker()
        weak var canvas: PKCanvasView?
        private let save: (Data) -> Bool
        private var pending: DispatchWorkItem?
        var smoothing = 0.0
        private var before: Int?
        private var dirty = false
        private var backgroundObserver: NSObjectProtocol?

        init(save: @escaping (Data) -> Bool) {
            self.save = save
            super.init()
            backgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.flush() }
        }

        deinit {
            pending?.cancel()
            if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        }

        func activate() {
            guard let canvas else { return }
            picker.addObserver(canvas)
            picker.setVisible(true, forFirstResponder: canvas)
            canvas.becomeFirstResponder()
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            dirty = true
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.flush() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            before = canvasView.drawing.strokes.count
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            defer { before = nil; flush() }
            guard smoothing > 0, let before, canvasView.tool is PKInkingTool,
                  canvasView.drawing.strokes.count == before + 1,
                  let stroke = canvasView.drawing.strokes.last,
                  stroke.path.count >= 3, stroke.mask == nil else { return }
            let points = Array(stroke.path)
            var output = points
            let amount = CGFloat(smoothing) * 0.5
            for i in 1..<(points.count - 1) {
                let p = points[i], a = points[i-1].location, b = points[i+1].location
                let dx = a.x + b.x - 2 * p.location.x
                let dy = a.y + b.y - 2 * p.location.y
                let location = CGPoint(x: p.location.x + dx * amount, y: p.location.y + dy * amount)
                output[i] = PKStrokePoint(location: location, timeOffset: p.timeOffset, size: p.size,
                    opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
            }
            let path = PKStrokePath(controlPoints: output, creationDate: stroke.path.creationDate)
            let improved = PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: nil)
            let original = canvasView.drawing
            var strokes = original.strokes
            strokes[before] = improved
            canvasView.undoManager?.registerUndo(withTarget: canvasView) { view in view.drawing = original }
            canvasView.drawing = PKDrawing(strokes: strokes)
            dirty = true
        }

        func flush() {
            pending?.cancel()
            pending = nil
            guard dirty, let canvas else { return }
            if save(canvas.drawing.dataRepresentation()) { dirty = false }
        }
    }
}
