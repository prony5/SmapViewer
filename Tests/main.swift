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

    print("OK: 4 проверки парсера и трансформации пройдены")
} catch {
    FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
    exit(1)
}
