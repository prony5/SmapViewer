import AppKit
import SwiftUI

struct MapCanvas: NSViewRepresentable {
    let document: MapDocument

    func makeNSView(context: Context) -> MapCanvasView {
        MapCanvasView(document: document)
    }

    func updateNSView(_ nsView: MapCanvasView, context: Context) {
        nsView.synchronize()
    }
}

private struct LayerRenderState: Equatable {
    let id: UUID
    let mapID: UUID
    let isVisible: Bool
    let opacity: Double
    let color: PointColor
    let transform: LayerTransform
}

@MainActor
final class MapCanvasView: NSView {
    private let document: MapDocument
    private var center = CGPoint.zero
    private var scale: CGFloat = 20
    private var fitScale: CGFloat = 20
    private var renderedLayers: [LayerRenderState] = []
    private var lastFitRequest = UUID()
    private var lastZoomRequest: UUID?
    private var lastPointSize: Double?
    private var lastShowsGrid: Bool?
    private var lastInteractionMode: CanvasInteractionMode?
    private var lastEraserSize: Double?
    private var lastSelectedLayerID: UUID?
    private var brushLocation: CGPoint?
    private var lastDragLocation: CGPoint?
    private var lastRightDragLocation: CGPoint?
    private var lastMiddleAngle: CGFloat?
    private var middleUsesAngle = false
    private var closedHandDepth = 0

    private let background = NSColor(calibratedRed: 0.063, green: 0.078, blue: 0.086, alpha: 1)
    private let gridColor = NSColor(calibratedRed: 0.169, green: 0.208, blue: 0.220, alpha: 0.70)
    private let axisColor = NSColor(calibratedRed: 0.949, green: 0.651, blue: 0.353, alpha: 0.38)
    private let labelColor = NSColor(calibratedRed: 0.48, green: 0.53, blue: 0.54, alpha: 1)

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(document: MapDocument) {
        self.document = document
        super.init(frame: .zero)
        document.exportHandler = { [weak self] in self?.pngData() }
        document.renderInvalidationHandler = { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            self.displayIfNeeded()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func synchronize() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let states = document.layers.map {
            LayerRenderState(
                id: $0.id, mapID: $0.map.id, isVisible: $0.isVisible,
                opacity: $0.opacity, color: $0.color, transform: $0.transform
            )
        }
        if lastFitRequest != document.fitRequest {
            lastFitRequest = document.fitRequest
            fitMap()
        } else if renderedLayers.isEmpty && !states.isEmpty {
            fitMap()
        }
        if renderedLayers != states {
            renderedLayers = states
            needsDisplay = true
        }
        if let request = document.zoomRequest, request.id != lastZoomRequest {
            lastZoomRequest = request.id
            zoom(by: CGFloat(request.factor), anchor: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        if lastPointSize != document.pointSize || lastShowsGrid != document.showsGrid
            || lastInteractionMode != document.interactionMode || lastEraserSize != document.eraserSize
            || lastSelectedLayerID != document.selectedLayer?.id {
            lastPointSize = document.pointSize
            lastShowsGrid = document.showsGrid
            lastInteractionMode = document.interactionMode
            lastEraserSize = document.eraserSize
            lastSelectedLayerID = document.selectedLayer?.id
            needsDisplay = true
            updateHoverCursor()
        }
    }

    override func layout() {
        super.layout()
        synchronize()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        ))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        render(in: context, showsEraser: true)
    }

    private func render(in context: CGContext, showsEraser: Bool) {
        let viewport = CGRect(origin: .zero, size: bounds.size)
        background.setFill()
        context.fill(viewport)
        guard !document.layers.isEmpty, scale.isFinite, scale > 0 else { return }

        if document.showsGrid { drawGrid(in: context, viewport: viewport) }

        let size = max(1, CGFloat(document.pointSize))
        let half = size / 2
        let minX = center.x - bounds.midX / scale
        let maxX = center.x + bounds.midX / scale
        let minY = center.y - bounds.midY / scale
        let maxY = center.y + bounds.midY / scale
        let margin = 2 / scale

        context.saveGState()
        context.clip(to: viewport)
        for layer in document.layers where layer.isVisible && layer.opacity > 0 {
            layer.color.color.withAlphaComponent(CGFloat(layer.opacity)).setFill()
            let transform = layer.transform
            let pivot = layer.map.bounds.center
            let angle = CGFloat(transform.rotationDegrees) * .pi / 180
            let cosine = cos(angle), sine = sin(angle)
            let offsetX = CGFloat(transform.offsetX), offsetY = CGFloat(transform.offsetY)
            context.beginPath()
            for point in layer.map.points {
                let transformedPoint: CGPoint
                if transform.isIdentity {
                    transformedPoint = point
                } else {
                    let dx = point.x - pivot.x, dy = point.y - pivot.y
                    transformedPoint = CGPoint(
                        x: pivot.x + dx * cosine - dy * sine + offsetX,
                        y: pivot.y + dx * sine + dy * cosine + offsetY
                    )
                }
                guard transformedPoint.x >= minX - margin, transformedPoint.x <= maxX + margin,
                      transformedPoint.y >= minY - margin, transformedPoint.y <= maxY + margin else { continue }
                let x = (transformedPoint.x - center.x) * scale + bounds.midX - half
                let y = (transformedPoint.y - center.y) * scale + bounds.midY - half
                context.addRect(CGRect(x: x, y: y, width: size, height: size))
            }
            context.fillPath()
        }
        context.restoreGState()
        if showsEraser, document.interactionMode == .erase, let brushLocation {
            drawEraser(in: context, at: brushLocation)
        }
    }

    private func drawEraser(in context: CGContext, at location: CGPoint) {
        let side = max(CGFloat(document.eraserSize) * scale, 1)
        let rect = CGRect(x: location.x - side / 2, y: location.y - side / 2, width: side, height: side)
        let color = document.selectedLayer?.color.color
            ?? NSColor(calibratedRed: 0.949, green: 0.651, blue: 0.353, alpha: 1)
        context.saveGState()
        context.setLineWidth(1.5)
        color.withAlphaComponent(0.18).setFill()
        context.fill(rect)
        color.withAlphaComponent(0.95).setStroke()
        context.stroke(rect)
        context.restoreGState()
    }

    private func drawGrid(in context: CGContext, viewport: CGRect) {
        let minX = center.x - bounds.midX / scale
        let maxX = center.x + bounds.midX / scale
        let minY = center.y - bounds.midY / scale
        let maxY = center.y + bounds.midY / scale
        let step = niceGridStep(targetPixels: 90)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]

        context.saveGState()
        context.setLineWidth(1 / (window?.backingScaleFactor ?? 2))
        var x = floor(minX / step) * step
        while x <= maxX + step {
            let screenX = (x - center.x) * scale + bounds.midX
            (abs(x) < step * 0.001 ? axisColor : gridColor).setStroke()
            context.beginPath()
            context.move(to: CGPoint(x: screenX, y: 0))
            context.addLine(to: CGPoint(x: screenX, y: bounds.height))
            context.strokePath()
            if screenX > 6 && screenX < bounds.width - 55 {
                NSString(string: compactNumber(x)).draw(at: CGPoint(x: screenX + 5, y: 8), withAttributes: attributes)
            }
            x += step
        }

        var y = floor(minY / step) * step
        while y <= maxY + step {
            let screenY = (y - center.y) * scale + bounds.midY
            (abs(y) < step * 0.001 ? axisColor : gridColor).setStroke()
            context.beginPath()
            context.move(to: CGPoint(x: 0, y: screenY))
            context.addLine(to: CGPoint(x: bounds.width, y: screenY))
            context.strokePath()
            if screenY > 28 && screenY < bounds.height - 8 {
                NSString(string: compactNumber(y)).draw(at: CGPoint(x: 8, y: screenY + 5), withAttributes: attributes)
            }
            y += step
        }
        context.restoreGState()
    }

    private func niceGridStep(targetPixels: CGFloat) -> Double {
        let raw = max(Double(targetPixels / scale), 0.000001)
        let power = pow(10, floor(log10(raw)))
        let fraction = raw / power
        let nice: Double = fraction <= 1 ? 1 : fraction <= 2 ? 2 : fraction <= 5 ? 5 : 10
        return nice * power
    }

    private func compactNumber(_ value: Double) -> String {
        String(format: abs(value) >= 100 ? "%.0f" : "%g", value)
    }

    private func fitMap() {
        guard let first = document.layers.first?.transformedBounds, bounds.width > 0, bounds.height > 0 else { return }
        var minX = first.minX, minY = first.minY
        var maxX = first.maxX, maxY = first.maxY
        for layer in document.layers.dropFirst() {
            let bounds = layer.transformedBounds
            minX = min(minX, bounds.minX)
            minY = min(minY, bounds.minY)
            maxX = max(maxX, bounds.maxX)
            maxY = max(maxY, bounds.maxY)
        }
        center = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let mapWidth = max(CGFloat(maxX - minX), 0.001)
        let mapHeight = max(CGFloat(maxY - minY), 0.001)
        fitScale = min((bounds.width - 100) / mapWidth, (bounds.height - 100) / mapHeight)
        fitScale = max(fitScale, 0.0001)
        scale = fitScale
        publishZoom()
        needsDisplay = true
    }

    private func zoom(by factor: CGFloat, anchor: CGPoint? = nil) {
        let oldScale = scale
        let next = min(max(scale * factor, fitScale * 0.02), fitScale * 10_000)
        guard next != oldScale else { return }
        if let anchor {
            let worldX = center.x + (anchor.x - bounds.midX) / oldScale
            let worldY = center.y + (anchor.y - bounds.midY) / oldScale
            center.x = worldX - (anchor.x - bounds.midX) / next
            center.y = worldY - (anchor.y - bounds.midY) / next
        }
        scale = next
        publishZoom()
        updateCursor(at: anchor)
        needsDisplay = true
    }

    private func publishZoom() {
        document.zoomLevel = Double(scale / fitScale)
    }

    private func updateCursor(at location: CGPoint?) {
        guard let location, bounds.contains(location) else {
            document.cursorPosition = nil
            return
        }
        document.cursorPosition = CGPoint(
            x: center.x + (location.x - bounds.midX) / scale,
            y: center.y + (location.y - bounds.midY) / scale
        )
    }

    override func scrollWheel(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.075
        zoom(by: exp(-event.scrollingDeltaY * sensitivity), anchor: location)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, anchor: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        if document.interactionMode == .erase {
            brushLocation = location
            lastDragLocation = location
            document.beginContinuousEdit(includingPoints: true)
            let world = worldPoint(location)
            document.eraseSelectedLayer(from: world, to: world)
            updateCursor(at: location)
            needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            fitMap()
            return
        }
        lastDragLocation = location
        pushClosedHand()
    }

    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if document.interactionMode == .erase {
            brushLocation = location
            if let lastDragLocation {
                document.eraseSelectedLayer(from: worldPoint(lastDragLocation), to: worldPoint(location))
            }
            lastDragLocation = location
            updateCursor(at: location)
            needsDisplay = true
            return
        }
        if let lastDragLocation {
            center.x -= (location.x - lastDragLocation.x) / scale
            center.y -= (location.y - lastDragLocation.y) / scale
        }
        lastDragLocation = location
        updateCursor(at: location)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        lastDragLocation = nil
        popClosedHand()
        document.endContinuousEdit()
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastRightDragLocation = convert(event.locationInWindow, from: nil)
        if document.interactionMode == .transformLayer {
            document.beginContinuousEdit()
            pushClosedHand()
        } else if document.interactionMode == .erase {
            pushClosedHand()
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if let lastRightDragLocation {
            let deltaX = (location.x - lastRightDragLocation.x) / scale
            let deltaY = (location.y - lastRightDragLocation.y) / scale
            if document.interactionMode == .transformLayer {
                document.moveSelectedLayer(byX: Double(deltaX), y: Double(deltaY))
                needsDisplay = true
            } else if document.interactionMode == .erase {
                center.x -= deltaX
                center.y -= deltaY
                brushLocation = location
                needsDisplay = true
            }
        }
        lastRightDragLocation = location
        updateCursor(at: location)
    }

    override func rightMouseUp(with event: NSEvent) {
        lastRightDragLocation = nil
        popClosedHand()
        document.endContinuousEdit()
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard document.interactionMode == .transformLayer, let layer = document.selectedLayer else { return }
        document.beginContinuousEdit()
        let location = convert(event.locationInWindow, from: nil)
        let pivot = layerPivotScreen(layer)
        let dx = location.x - pivot.x
        let dy = location.y - pivot.y
        middleUsesAngle = dx * dx + dy * dy >= 24 * 24
        lastMiddleAngle = middleUsesAngle ? atan2(dy, dx) : location.x
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard document.interactionMode == .transformLayer,
              let layer = document.selectedLayer,
              let lastMiddleAngle else { return }
        let location = convert(event.locationInWindow, from: nil)
        let degrees: Double
        if middleUsesAngle {
            let pivot = layerPivotScreen(layer)
            let angle = atan2(location.y - pivot.y, location.x - pivot.x)
            var delta = angle - lastMiddleAngle
            if delta > .pi { delta -= 2 * .pi }
            if delta < -.pi { delta += 2 * .pi }
            degrees = Double(delta) * 180 / .pi
            self.lastMiddleAngle = angle
        } else {
            degrees = Double(location.x - lastMiddleAngle) * 0.4
            self.lastMiddleAngle = location.x
        }
        document.rotateLayer(layer.id, by: degrees)
        needsDisplay = true
    }

    override func otherMouseUp(with event: NSEvent) {
        lastMiddleAngle = nil
        document.endContinuousEdit()
    }

    private func layerPivotScreen(_ layer: MapLayer) -> CGPoint {
        let pivot = CGPoint(
            x: layer.map.bounds.center.x + CGFloat(layer.transform.offsetX),
            y: layer.map.bounds.center.y + CGFloat(layer.transform.offsetY)
        )
        return CGPoint(
            x: (pivot.x - center.x) * scale + bounds.midX,
            y: (pivot.y - center.y) * scale + bounds.midY
        )
    }

    private func pushClosedHand() {
        NSCursor.closedHand.push()
        closedHandDepth += 1
    }

    private func popClosedHand() {
        guard closedHandDepth > 0 else { return }
        NSCursor.pop()
        closedHandDepth -= 1
    }

    override func mouseMoved(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if document.interactionMode == .erase {
            brushLocation = location
            needsDisplay = true
        }
        updateHoverCursor()
        updateCursor(at: location)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverCursor()
    }

    override func cursorUpdate(with event: NSEvent) {
        updateHoverCursor()
    }

    override func mouseExited(with event: NSEvent) {
        document.cursorPosition = nil
        if brushLocation != nil {
            brushLocation = nil
            needsDisplay = true
        }
    }

    private func worldPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(
            x: center.x + (location.x - bounds.midX) / scale,
            y: center.y + (location.y - bounds.midY) / scale
        )
    }

    private func updateHoverCursor() {
        if document.interactionMode == .erase {
            NSCursor.crosshair.set()
        } else {
            NSCursor.openHand.set()
        }
    }

    override func keyDown(with event: NSEvent) {
        if document.interactionMode == .erase,
           event.charactersIgnoringModifiers == "[" || event.charactersIgnoringModifiers == "]" {
            let direction = event.charactersIgnoringModifiers == "]" ? 1.0 : -1.0
            let step = event.modifierFlags.contains(.shift) ? 0.5 : 0.05
            document.setEraserSize(document.eraserSize + direction * step)
            return
        }
        if document.interactionMode == .transformLayer, let id = document.selectedLayer?.id {
            let distance = event.modifierFlags.contains(.shift) ? 1.0 : 0.05
            switch event.specialKey {
            case .leftArrow: document.moveSelectedLayer(byX: -distance, y: 0); return
            case .rightArrow: document.moveSelectedLayer(byX: distance, y: 0); return
            case .upArrow: document.moveSelectedLayer(byX: 0, y: distance); return
            case .downArrow: document.moveSelectedLayer(byX: 0, y: -distance); return
            default: break
            }
            if event.charactersIgnoringModifiers == "[" || event.charactersIgnoringModifiers == "]" {
                let direction = event.charactersIgnoringModifiers == "[" ? -1.0 : 1.0
                let angle = event.modifierFlags.contains(.shift) ? 15.0 : 1.0
                document.rotateLayer(id, by: direction * angle)
                return
            }
        }
        switch event.charactersIgnoringModifiers {
        case "+", "=": zoom(by: 1.25)
        case "-": zoom(by: 0.8)
        case "0": fitMap()
        default: super.keyDown(with: event)
        }
    }

    private func drawLegend(in context: CGContext) {
        let entries = document.layers.filter { $0.isVisible && $0.opacity > 0 }
        guard !entries.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let rowHeight: CGFloat = 22
        let padding: CGFloat = 10
        let swatch: CGFloat = 10
        let widest = entries.map {
            NSString(string: $0.map.name).size(withAttributes: attributes).width
        }.max() ?? 40
        let boxWidth = min(max(bounds.width - 24, 80), padding * 2 + swatch + 8 + widest)
        let boxHeight = padding * 2 + rowHeight * CGFloat(entries.count) - 4
        let box = CGRect(x: 12, y: 12, width: boxWidth, height: boxHeight)

        context.saveGState()
        NSColor(calibratedWhite: 0.06, alpha: 0.9).setFill()
        context.addPath(CGPath(roundedRect: box, cornerWidth: 7, cornerHeight: 7, transform: nil))
        context.fillPath()

        for (index, layer) in entries.enumerated() {
            let top = box.maxY - padding - rowHeight * CGFloat(index)
            let dot = CGRect(x: box.minX + padding, y: top - swatch - 2, width: swatch, height: swatch)
            layer.color.color.setFill()
            context.fillEllipse(in: dot)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            context.setLineWidth(1)
            context.strokeEllipse(in: dot.insetBy(dx: 0.5, dy: 0.5))
            let textWidth = box.maxX - padding - (dot.maxX + 8)
            NSString(string: legendName(layer.map.name, width: textWidth, attributes: attributes))
                .draw(at: CGPoint(x: dot.maxX + 8, y: dot.minY - 3), withAttributes: attributes)
        }
        context.restoreGState()
    }

    private func legendName(_ name: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> String {
        if NSString(string: name).size(withAttributes: attributes).width <= width { return name }
        var trimmed = name
        while trimmed.count > 1,
              NSString(string: trimmed + "…").size(withAttributes: attributes).width > width {
            trimmed.removeLast()
        }
        return trimmed + "…"
    }

    func pngData() -> Data? {
        let multiplier = 2
        let width = Int(bounds.width) * multiplier
        let height = Int(bounds.height) * multiplier
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.scaleBy(x: CGFloat(multiplier), y: CGFloat(multiplier))
        render(in: context, showsEraser: false)
        drawLegend(in: context)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
