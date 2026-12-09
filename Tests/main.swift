import Foundation
import CoreGraphics

enum CheckError: Error, CustomStringConvertible {
    case failed(String)
    var description: String {
        switch self { case .failed(let message): return message }
    }
}

func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw CheckError.failed(message) }
}

func writeMap(_ contents: String, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("smap")
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
}

let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

do {
    let url = try writeMap("""
    {
      "header": {"mapType":"2D-Map","mapName":"Тест","resolution":0.02,"version":"1.0.6"},
      "normalPosList": [{"x":1.0,"y":2.0},{"x":-5.148},{"x":3.0,"y":-4.0}]
    }
    """, in: temporaryDirectory)
    let map = try MapDocument.readMap(at: url)
    try expect(map.name == "Тест", "Неверное имя карты")
    try expect(map.points.count == 2, "Должны быть прочитаны две полные точки")
    try expect(map.skippedPoints == 1, "Должна быть пропущена одна неполная точка")
    try expect(map.bounds.minX == 1 && map.bounds.maxX == 3, "Неверные границы X")
    try expect(map.bounds.minY == -4 && map.bounds.maxY == 2, "Неверные границы Y")

    let missingList = try writeMap(#"{"header":{"mapName":"Пусто"}}"#, in: temporaryDirectory)
    do {
        _ = try MapDocument.readMap(at: missingList)
        throw CheckError.failed("Отсутствие normalPosList не обнаружено")
    } catch MapLoadError.missingPoints {}

    let noValidPoints = try writeMap(#"{"normalPosList":[{"x":1.0}]}"#, in: temporaryDirectory)
    do {
        _ = try MapDocument.readMap(at: noValidPoints)
        throw CheckError.failed("Пустое облако не обнаружено")
    } catch MapLoadError.emptyMap {}

    let transform = LayerTransform(offsetX: 3, offsetY: -2, rotationDegrees: 90)
    let transformed = transform.apply(to: CGPoint(x: 2, y: 1), around: CGPoint(x: 1, y: 1))
    try expect(abs(Double(transformed.x) - 4) < 0.000001, "Неверный поворот и сдвиг X")
    try expect(abs(Double(transformed.y)) < 0.000001, "Неверный поворот и сдвиг Y")
    let square = MapBounds(points: [CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 2)])!
    let transformedBounds = transform.transformedBounds(square)
    try expect(abs(transformedBounds.minX - 3) < 0.000001 && abs(transformedBounds.maxX - 5) < 0.000001, "Неверные преобразованные границы X")
    try expect(abs(transformedBounds.minY + 2) < 0.000001 && abs(transformedBounds.maxY) < 0.000001, "Неверные преобразованные границы Y")

    let saveHeader = MapHeader(
        mapType: "2D-Map", mapName: "Сохранение", minPos: nil, maxPos: nil,
        resolution: 0.02, version: "1.0.6"
    )
    let originalPoints = [CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 0)]
    let originalBounds = MapBounds(points: originalPoints)!
    let cloud = LoadedMap(
        sourceURL: url,
        header: saveHeader,
        points: originalPoints,
        skippedPoints: 0,
        bounds: originalBounds
    )
    let shift = LayerTransform(offsetX: 1, offsetY: 0, rotationDegrees: 90)
    let baked = MapDocument.bake(cloud, transform: shift)
    try expect(abs(baked.bounds.minX - 2) < 0.000001 && abs(baked.bounds.maxX - 2) < 0.000001, "Сдвиг не пересчитан по X")
    try expect(abs(baked.bounds.minY + 1) < 0.000001 && abs(baked.bounds.maxY - 1) < 0.000001, "Сдвиг не пересчитан по Y")
    let savedURL = temporaryDirectory.appendingPathComponent("saved.smap")
    try MapDocument.smapData(header: saveHeader, points: baked.points, bounds: baked.bounds).write(to: savedURL)
    let saved = try MapDocument.readMap(at: savedURL)
    try expect(saved.name == "Сохранение", "Имя карты не сохранилось")
    try expect(saved.header.resolution == 0.02, "Разрешение не сохранилось")
    try expect(saved.points.count == 2, "Число точек после сохранения изменилось")
    try expect(abs(saved.bounds.minY + 1) < 0.000001 && abs(saved.bounds.maxY - 1) < 0.000001, "Границы сохранённой карты не совпали")
    let unchanged = MapDocument.bake(cloud, transform: LayerTransform())
    try expect(unchanged.points[0] == originalPoints[0] && unchanged.points[1] == originalPoints[1], "Без сдвига координаты должны остаться прежними")

    print("OK: проверки парсера, трансформации и сохранения пройдены")
} catch {
    FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
    exit(1)
}
