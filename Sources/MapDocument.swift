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

enum CanvasInteractionMode {
    case navigate
    case transformLayer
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
    @Published var fitRequest = UUID()
    @Published var zoomRequest: (id: UUID, factor: Double)?
    @Published var zoomLevel: Double = 1
    @Published var cursorPosition: CGPoint?
    @Published var isDropTargeted = false

    private var loadingCount = 0
    var exportHandler: (() -> Data?)?
    var renderInvalidationHandler: (() -> Void)?

    var selectedLayer: MapLayer? {
        layers.first { $0.id == selectedLayerID } ?? layers.first
    }

    var map: LoadedMap? { selectedLayer?.map }
    var sourceURL: URL? { map?.sourceURL }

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
                case .add:
                    layers.append(layer)
                }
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
        if selectedLayerID == id { selectedLayerID = layers.first?.id }
        if layers.isEmpty { interactionMode = .navigate }
    }

    func setOffset(x: Double? = nil, y: Double? = nil, for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        if let x, x.isFinite { layers[index].transform.offsetX = x }
        if let y, y.isFinite { layers[index].transform.offsetY = y }
    }

    func moveSelectedLayer(byX x: Double, y: Double) {
        guard let id = selectedLayer?.id, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[index].transform.offsetX += x
        layers[index].transform.offsetY += y
    }

    func setRotation(_ degrees: Double, for id: MapLayer.ID) {
        guard degrees.isFinite, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        var normalized = degrees.truncatingRemainder(dividingBy: 360)
        if normalized > 180 { normalized -= 360 }
        if normalized < -180 { normalized += 360 }
        layers[index].transform.rotationDegrees = normalized
    }

    func rotateLayer(_ id: MapLayer.ID, by degrees: Double) {
        guard let layer = layers.first(where: { $0.id == id }) else { return }
        setRotation(layer.transform.rotationDegrees + degrees, for: id)
    }

    func resetTransform(for id: MapLayer.ID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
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
        } catch {
            errorMessage = "Не удалось сохранить карту: \(error.localizedDescription)"
        }
    }

    nonisolated static func bake(_ map: LoadedMap, transform: LayerTransform) -> BakedCloud {
        let center = map.bounds.center
        let points = map.points.map { transform.apply(to: $0, around: center) }
        return BakedCloud(points: points, bounds: MapBounds(points: points)!)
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
