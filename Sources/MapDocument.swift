import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

struct MapHeader: Decodable {
    let mapType: String?
    let mapName: String?
    let minPos: RawPoint?
    let maxPos: RawPoint?
    let resolution: Double?
    let version: String?
}

struct RawPoint: Decodable {
    let x: Double?
    let y: Double?
}

private struct SmapPayload: Decodable {
    let header: MapHeader?
    let normalPosList: [RawPoint]?
}

private struct SmapPoint: Encodable {
    var x: Double
    var y: Double
}

private struct SmapHeaderFile: Encodable {
    var mapType: String?
    var mapName: String?
    var minPos: SmapPoint
    var maxPos: SmapPoint
    var resolution: Double?
    var version: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(mapType, forKey: .mapType)
        try container.encodeIfPresent(mapName, forKey: .mapName)
        try container.encode(minPos, forKey: .minPos)
        try container.encode(maxPos, forKey: .maxPos)
        try container.encodeIfPresent(resolution, forKey: .resolution)
        try container.encodeIfPresent(version, forKey: .version)
    }

    private enum CodingKeys: String, CodingKey {
        case mapType, mapName, minPos, maxPos, resolution, version
    }
}

private struct SmapFile: Encodable {
    var header: SmapHeaderFile
    var normalPosList: [SmapPoint]
}

struct MapBounds {
    let minX: Double
    let minY: Double
    let maxX: Double
    let maxY: Double

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
    var center: CGPoint { CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2) }

    init?(points: [CGPoint]) {
        guard let first = points.first else { return nil }
        var minX = first.x, minY = first.y
        var maxX = first.x, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x)
            minY = min(minY, point.y)
            maxX = max(maxX, point.x)
            maxY = max(maxY, point.y)
        }
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }
}

struct LoadedMap: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let header: MapHeader
    let points: [CGPoint]
    let skippedPoints: Int
    let bounds: MapBounds

    var name: String {
        header.mapName?.nilIfEmpty ?? sourceURL.deletingPathExtension().lastPathComponent
    }
}

enum PointColor: String, CaseIterable, Identifiable {
    case paper = "Белый"
    case amber = "Оранжевый"
    case cyan = "Голубой"
    case green = "Зелёный"
    case violet = "Фиолетовый"
    case rose = "Розовый"

    var id: String { rawValue }

    static let palette: [PointColor] = [.paper, .amber, .cyan, .green, .violet, .rose]

    var color: NSColor {
        switch self {
        case .paper: return NSColor(calibratedRed: 0.906, green: 0.925, blue: 0.910, alpha: 1)
        case .amber: return NSColor(calibratedRed: 0.949, green: 0.651, blue: 0.353, alpha: 1)
        case .cyan: return NSColor(calibratedRed: 0.365, green: 0.812, blue: 0.827, alpha: 1)
        case .green: return NSColor(calibratedRed: 0.478, green: 0.800, blue: 0.541, alpha: 1)
        case .violet: return NSColor(calibratedRed: 0.706, green: 0.600, blue: 0.910, alpha: 1)
        case .rose: return NSColor(calibratedRed: 0.925, green: 0.478, blue: 0.620, alpha: 1)
        }
    }
}

struct LayerTransform: Equatable {
    var offsetX = 0.0
    var offsetY = 0.0
    var rotationDegrees = 0.0

    var isIdentity: Bool {
        offsetX == 0 && offsetY == 0 && rotationDegrees == 0
    }

    func apply(to point: CGPoint, around center: CGPoint) -> CGPoint {
        let angle = rotationDegrees * .pi / 180
        let cosine = cos(angle), sine = sin(angle)
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        return CGPoint(
            x: Double(center.x) + dx * cosine - dy * sine + offsetX,
            y: Double(center.y) + dx * sine + dy * cosine + offsetY
        )
    }

    func transformedBounds(_ bounds: MapBounds) -> MapBounds {
        let corners = [
            CGPoint(x: bounds.minX, y: bounds.minY),
            CGPoint(x: bounds.minX, y: bounds.maxY),
            CGPoint(x: bounds.maxX, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.maxY)
        ].map { apply(to: $0, around: bounds.center) }
        return MapBounds(points: corners)!
    }
}

enum CanvasInteractionMode: Equatable {
    case navigate
    case transformLayer
    case erase
}

struct BakedCloud {
    let points: [CGPoint]
    let bounds: MapBounds
}

struct MapLayer: Identifiable {
    let id = UUID()
    var map: LoadedMap
    var color: PointColor
    var isVisible = true
    var opacity = 1.0
    var transform = LayerTransform()

    var transformedBounds: MapBounds { transform.transformedBounds(map.bounds) }
}

enum MapOpenMode {
    case replace
    case add
}

enum MapLoadError: LocalizedError, Equatable {
    case emptyMap
    case missingPoints

    var errorDescription: String? {
        switch self {
        case .emptyMap: return "В файле нет корректных координат x и y."
        case .missingPoints: return "В JSON отсутствует массив normalPosList."
        }
    }
}

struct EditHistory {
    struct Entry {
        var layerID: UUID
        var transform: LayerTransform
        var points: [CGPoint]?
        var bounds: MapBounds?
    }

    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []
    private var openEntry: Entry?
    private let limit = 30

    var canUndo: Bool { !undoStack.isEmpty || openEntry != nil }
    var canRedo: Bool { !redoStack.isEmpty }
    var openLayerID: UUID? { openEntry?.layerID }
    var nextUndoLayerID: UUID? { undoStack.last?.layerID }
    var nextRedoLayerID: UUID? { redoStack.last?.layerID }

    mutating func begin(layerID: UUID, transform: LayerTransform, points: [CGPoint]?, bounds: MapBounds?) {
        guard openEntry == nil else { return }
        openEntry = Entry(layerID: layerID, transform: transform, points: points, bounds: bounds)
    }

    mutating func end(transform: LayerTransform, points: [CGPoint]) {
        guard let open = openEntry else { return }
        openEntry = nil
        let pointsChanged = open.points.map { $0 != points } ?? false
        guard open.transform != transform || pointsChanged else { return }
        pushUndo(open)
        redoStack.removeAll()
    }

    mutating func cancelOpen() {
        openEntry = nil
    }

    mutating func noteDiscrete(layerID: UUID, transform: LayerTransform, points: [CGPoint]?, bounds: MapBounds?) {
        guard openEntry == nil else { return }
        pushUndo(Entry(layerID: layerID, transform: transform, points: points, bounds: bounds))
        redoStack.removeAll()
    }

    mutating func undo(transform: LayerTransform, points: [CGPoint], bounds: MapBounds) -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(Entry(
            layerID: entry.layerID,
            transform: transform,
            points: entry.points == nil ? nil : points,
            bounds: entry.points == nil ? nil : bounds
        ))
        return entry
    }

    mutating func redo(transform: LayerTransform, points: [CGPoint], bounds: MapBounds) -> Entry? {
        guard let entry = redoStack.popLast() else { return nil }
        pushUndo(Entry(
            layerID: entry.layerID,
            transform: transform,
            points: entry.points == nil ? nil : points,
            bounds: entry.points == nil ? nil : bounds
        ))
        return entry
    }

    mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
        openEntry = nil
    }

    mutating func removeLayer(_ id: UUID) {
        undoStack.removeAll { $0.layerID == id }
        redoStack.removeAll { $0.layerID == id }
        if openEntry?.layerID == id { openEntry = nil }
    }

    private mutating func pushUndo(_ entry: Entry) {
        undoStack.append(entry)
        if undoStack.count > limit {
            undoStack.removeFirst(undoStack.count - limit)
        }
    }
}

@MainActor
final class MapDocument: ObservableObject {
    @Published private(set) var layers: [MapLayer] = [] {
        didSet { renderInvalidationHandler?() }
    }
    @Published var selectedLayerID: MapLayer.ID?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var pointSize: Double = 2.0 {
        didSet { renderInvalidationHandler?() }
    }
    @Published var showsGrid = true {
        didSet { renderInvalidationHandler?() }
    }
    @Published var interactionMode: CanvasInteractionMode = .navigate
    @Published var eraserSize = 0.5 {
        didSet { renderInvalidationHandler?() }
    }
    @Published var fitRequest = UUID()
    @Published var zoomRequest: (id: UUID, factor: Double)?
    @Published var zoomLevel: Double = 1
    @Published var cursorPosition: CGPoint?
    @Published var isDropTargeted = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private var loadingCount = 0
    private var history = EditHistory()
    var exportHandler: (() -> Data?)?
    var renderInvalidationHandler: (() -> Void)?

    var selectedLayer: MapLayer? {
        layers.first { $0.id == selectedLayerID } ?? layers.first
    }

    var map: LoadedMap? { selectedLayer?.map }
    var sourceURL: URL? { map?.sourceURL }

    func beginContinuousEdit(includingPoints: Bool = false) {
        guard let layer = selectedLayer else { return }
        history.begin(
            layerID: layer.id,
            transform: layer.transform,
            points: includingPoints ? layer.map.points : nil,
            bounds: includingPoints ? layer.map.bounds : nil
        )
        syncHistoryFlags()
    }

    func endContinuousEdit() {
        guard let id = history.openLayerID else { return }
        guard let layer = layers.first(where: { $0.id == id }) else {
            history.cancelOpen()
            syncHistoryFlags()
            return
        }
        history.end(transform: layer.transform, points: layer.map.points)
        syncHistoryFlags()
    }

    func undo() {
        endContinuousEdit()
        guard let layerID = history.nextUndoLayerID,
              let layer = layers.first(where: { $0.id == layerID }),
              let restored = history.undo(
                transform: layer.transform,
                points: layer.map.points,
                bounds: layer.map.bounds
              ) else {
            syncHistoryFlags()
            return
        }
        apply(restored)
        syncHistoryFlags()
    }

    func redo() {
        endContinuousEdit()
        guard let layerID = history.nextRedoLayerID,
              let layer = layers.first(where: { $0.id == layerID }),
              let restored = history.redo(
                transform: layer.transform,
                points: layer.map.points,
                bounds: layer.map.bounds
              ) else {
            syncHistoryFlags()
            return
        }
        apply(restored)
        syncHistoryFlags()
    }

    private func syncHistoryFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    private func noteDiscreteEdit(at index: Int, includingPoints: Bool) {
        let layer = layers[index]
        history.noteDiscrete(
            layerID: layer.id,
            transform: layer.transform,
            points: includingPoints ? layer.map.points : nil,
            bounds: includingPoints ? layer.map.bounds : nil
        )
        syncHistoryFlags()
    }

    private func apply(_ entry: EditHistory.Entry) {
        guard let index = layers.firstIndex(where: { $0.id == entry.layerID }) else { return }
        selectedLayerID = entry.layerID
        if let points = entry.points, let bounds = entry.bounds {
            let map = layers[index].map
            layers[index].map = LoadedMap(
                sourceURL: map.sourceURL,
                header: map.header,
                points: points,
                skippedPoints: map.skippedPoints,
                bounds: bounds
            )
        }
        layers[index].transform = entry.transform
    }

    func chooseFile(adding: Bool = false) {
        let panel = NSOpenPanel()
        panel.title = adding ? "Добавить карту слоем" : "Открыть карту SMAP"
        panel.prompt = adding ? "Добавить" : "Открыть"
        panel.allowsMultipleSelection = adding
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "smap") ?? .json]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            load(url: url, mode: adding ? .add : .replace)
        }
    }

    func add(url: URL) {
        load(url: url, mode: layers.isEmpty ? .replace : .add)
    }

    func load(url: URL, mode: MapOpenMode = .replace) {
        loadingCount += 1
        isLoading = true
        errorMessage = nil
        Task {
            defer {
                loadingCount -= 1
                isLoading = loadingCount > 0
            }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try Self.readMap(at: url)
                }.value
                let color = mode == .add ? PointColor.palette[layers.count % PointColor.palette.count] : .paper
                let layer = MapLayer(map: loaded, color: color)
                let wasEmpty = layers.isEmpty
                switch mode {
                case .replace:
                    layers = [layer]
                    history.clear()
                case .add:
                    layers.append(layer)
                }
                syncHistoryFlags()
                selectedLayerID = layer.id
                if mode == .replace || wasEmpty { fitRequest = UUID() }
                cursorPosition = nil
            } catch {
                errorMessage = "\(error.localizedDescription)\n\nФайл: \(url.lastPathComponent)"
            }
        }
    }

    func setColor(_ color: PointColor, for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[index].color = color
    }

    func setOpacity(_ opacity: Double, for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[index].opacity = opacity
    }

    func setVisibility(_ isVisible: Bool, for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[index].isVisible = isVisible
    }

    func removeLayer(_ id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers.remove(at: index)
        history.removeLayer(id)
        syncHistoryFlags()
        if selectedLayerID == id { selectedLayerID = layers.first?.id }
        if layers.isEmpty { interactionMode = .navigate }
    }

    func setOffset(x: Double? = nil, y: Double? = nil, for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        let current = layers[index].transform
        let newX = x.flatMap { $0.isFinite ? $0 : nil } ?? current.offsetX
        let newY = y.flatMap { $0.isFinite ? $0 : nil } ?? current.offsetY
        guard newX != current.offsetX || newY != current.offsetY else { return }
        noteDiscreteEdit(at: index, includingPoints: false)
        layers[index].transform.offsetX = newX
        layers[index].transform.offsetY = newY
    }

    func moveSelectedLayer(byX x: Double, y: Double) {
        guard x != 0 || y != 0 else { return }
        guard let id = selectedLayer?.id, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        noteDiscreteEdit(at: index, includingPoints: false)
        layers[index].transform.offsetX += x
        layers[index].transform.offsetY += y
    }

    func setEraserSize(_ size: Double) {
        guard size.isFinite else { return }
        let clamped = min(max(size, 0.02), 50)
        if clamped != eraserSize { eraserSize = clamped }
    }

    func eraseSelectedLayer(from start: CGPoint, to end: CGPoint) {
        guard let id = selectedLayer?.id, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        let layer = layers[index]
        let kept = Self.erase(
            points: layer.map.points,
            around: layer.map.bounds.center,
            transform: layer.transform,
            from: start,
            to: end,
            size: eraserSize
        )
        guard kept.count != layer.map.points.count else { return }
        noteDiscreteEdit(at: index, includingPoints: true)
        let bounds = MapBounds(points: kept) ?? MapBounds(minX: 0, minY: 0, maxX: 0, maxY: 0)
        layers[index].map = LoadedMap(
            sourceURL: layer.map.sourceURL,
            header: layer.map.header,
            points: kept,
            skippedPoints: layer.map.skippedPoints,
            bounds: bounds
        )
    }

    func setRotation(_ degrees: Double, for id: MapLayer.ID) {
        guard degrees.isFinite, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        var normalized = degrees.truncatingRemainder(dividingBy: 360)
        if normalized > 180 { normalized -= 360 }
        if normalized < -180 { normalized += 360 }
        guard normalized != layers[index].transform.rotationDegrees else { return }
        noteDiscreteEdit(at: index, includingPoints: false)
        layers[index].transform.rotationDegrees = normalized
    }

    func rotateLayer(_ id: MapLayer.ID, by degrees: Double) {
        guard let layer = layers.first(where: { $0.id == id }) else { return }
        setRotation(layer.transform.rotationDegrees + degrees, for: id)
    }

    func resetTransform(for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        guard !layers[index].transform.isIdentity else { return }
        noteDiscreteEdit(at: index, includingPoints: false)
        layers[index].transform = LayerTransform()
    }

    func moveLayer(_ id: MapLayer.ID, by offset: Int) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        let destination = min(max(index + offset, 0), layers.count - 1)
        guard destination != index else { return }
        let layer = layers.remove(at: index)
        layers.insert(layer, at: destination)
    }

    func fit() {
        fitRequest = UUID()
    }

    func zoom(by factor: Double) {
        zoomRequest = (UUID(), factor)
    }

    func exportPNG() {
        guard let map, let data = exportHandler?() else { return }
        let panel = NSSavePanel()
        panel.title = "Экспортировать карты"
        panel.nameFieldStringValue = "\(map.name).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
        } catch {
            errorMessage = "Не удалось сохранить PNG: \(error.localizedDescription)"
        }
    }

    func saveSelectedMap() {
        guard let layer = selectedLayer else { return }
        let panel = NSSavePanel()
        panel.title = "Сохранить карту"
        panel.prompt = "Сохранить"
        panel.nameFieldStringValue = layer.map.sourceURL.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: "smap") ?? .json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let baked = Self.bake(layer.map, transform: layer.transform)
            guard !baked.points.isEmpty else {
                errorMessage = "В карте не осталось точек, сохранять нечего."
                return
            }
            let data = try Self.smapData(header: layer.map.header, points: baked.points, bounds: baked.bounds)
            try data.write(to: url, options: .atomic)
            guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
            layers[index].map = LoadedMap(
                sourceURL: url,
                header: MapHeader(
                    mapType: layer.map.header.mapType,
                    mapName: layer.map.header.mapName,
                    minPos: RawPoint(x: baked.bounds.minX, y: baked.bounds.minY),
                    maxPos: RawPoint(x: baked.bounds.maxX, y: baked.bounds.maxY),
                    resolution: layer.map.header.resolution,
                    version: layer.map.header.version
                ),
                points: baked.points,
                skippedPoints: layer.map.skippedPoints,
                bounds: baked.bounds
            )
            layers[index].transform = LayerTransform()
            history.clear()
            syncHistoryFlags()
        } catch {
            errorMessage = "Не удалось сохранить карту: \(error.localizedDescription)"
        }
    }

    nonisolated static func bake(_ map: LoadedMap, transform: LayerTransform) -> BakedCloud {
        let center = map.bounds.center
        let points = map.points.map { transform.apply(to: $0, around: center) }
        let bounds = MapBounds(points: points) ?? MapBounds(minX: 0, minY: 0, maxX: 0, maxY: 0)
        return BakedCloud(points: points, bounds: bounds)
    }

    nonisolated static func erase(
        points: [CGPoint],
        around pivot: CGPoint,
        transform: LayerTransform,
        from start: CGPoint,
        to end: CGPoint,
        size: Double
    ) -> [CGPoint] {
        guard size.isFinite, size > 0 else { return points }
        let half = size / 2
        let startX = Double(start.x), startY = Double(start.y)
        let deltaX = Double(end.x - start.x), deltaY = Double(end.y - start.y)
        var kept: [CGPoint] = []
        kept.reserveCapacity(points.count)
        for point in points {
            let placed = transform.apply(to: point, around: pivot)
            if squareStrokeHits(
                x: Double(placed.x), y: Double(placed.y),
                startX: startX, startY: startY,
                deltaX: deltaX, deltaY: deltaY,
                half: half
            ) { continue }
            kept.append(point)
        }
        return kept
    }

    private nonisolated static func squareStrokeHits(
        x: Double, y: Double,
        startX: Double, startY: Double,
        deltaX: Double, deltaY: Double,
        half: Double
    ) -> Bool {
        var low = 0.0
        var high = 1.0
        guard clipSquare(value: x, origin: startX, delta: deltaX, half: half, low: &low, high: &high) else { return false }
        guard clipSquare(value: y, origin: startY, delta: deltaY, half: half, low: &low, high: &high) else { return false }
        return low <= high
    }

    private nonisolated static func clipSquare(
        value: Double, origin: Double, delta: Double, half: Double,
        low: inout Double, high: inout Double
    ) -> Bool {
        if abs(delta) <= 0.000000000001 {
            return abs(value - origin) <= half
        }
        var lower = (value - half - origin) / delta
        var upper = (value + half - origin) / delta
        if lower > upper { swap(&lower, &upper) }
        low = max(low, lower)
        high = min(high, upper)
        return low <= high
    }

    nonisolated static func smapData(header: MapHeader, points: [CGPoint], bounds: MapBounds) throws -> Data {
        let file = SmapFile(
            header: SmapHeaderFile(
                mapType: header.mapType,
                mapName: header.mapName,
                minPos: SmapPoint(x: bounds.minX, y: bounds.minY),
                maxPos: SmapPoint(x: bounds.maxX, y: bounds.maxY),
                resolution: header.resolution,
                version: header.version
            ),
            normalPosList: points.map { SmapPoint(x: Double($0.x), y: Double($0.y)) }
        )
        return try JSONEncoder().encode(file)
    }

    nonisolated static func readMap(at url: URL) throws -> LoadedMap {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let payload = try JSONDecoder().decode(SmapPayload.self, from: data)
        guard let rawPoints = payload.normalPosList else { throw MapLoadError.missingPoints }

        var points: [CGPoint] = []
        points.reserveCapacity(rawPoints.count)
        var skipped = 0
        for raw in rawPoints {
            guard let x = raw.x, let y = raw.y, x.isFinite, y.isFinite else {
                skipped += 1
                continue
            }
            points.append(CGPoint(x: x, y: y))
        }
        guard let bounds = MapBounds(points: points) else { throw MapLoadError.emptyMap }
        return LoadedMap(
            sourceURL: url,
            header: payload.header ?? MapHeader(
                mapType: nil, mapName: nil, minPos: nil, maxPos: nil,
                resolution: nil, version: nil
            ),
            points: points,
            skippedPoints: skipped,
            bounds: bounds
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
