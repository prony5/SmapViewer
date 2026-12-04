import AppKit

@MainActor
func renderMaps(inputs: [URL], output: URL) throws {
    let document = MapDocument()
    for (index, input) in inputs.enumerated() {
        document.load(url: input, mode: index == 0 ? .replace : .add)
    }
    let deadline = Date().addingTimeInterval(20)
    while (document.layers.count < inputs.count || document.isLoading) && document.errorMessage == nil && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    if let error = document.errorMessage { throw NSError(domain: "RenderCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: error]) }
    guard document.layers.count == inputs.count else { throw NSError(domain: "RenderCheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Тайм-аут загрузки слоёв"]) }

    if ProcessInfo.processInfo.environment["SMAP_CHECK_TRANSFORM"] == "1", document.layers.count > 1 {
        let id = document.layers[1].id
        document.setOffset(x: -100, y: 45, for: id)
        document.setRotation(8, for: id)
        document.fit()
    }

    let canvas = MapCanvasView(document: document)
    canvas.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
    canvas.synchronize()
    guard let data = canvas.pngData() else { throw NSError(domain: "RenderCheck", code: 3, userInfo: [NSLocalizedDescriptionKey: "PNG не создан"]) }
    try data.write(to: output)
    let summary = document.layers.map { "\($0.map.name): \($0.map.points.count), \($0.color.rawValue)" }.joined(separator: "; ")
    print("OK: \(document.layers.count) слоя [\(summary)], PNG \(output.path)")
}

let arguments = CommandLine.arguments
precondition(arguments.count >= 3, "Нужны один или несколько SMAP и выходной PNG")
let inputs = arguments[1..<(arguments.count - 1)].map { URL(fileURLWithPath: $0) }
let output = URL(fileURLWithPath: arguments[arguments.count - 1])
MainActor.assumeIsolated {
    do {
        try renderMaps(inputs: inputs, output: output)
    } catch {
        FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
        exit(1)
    }
}
