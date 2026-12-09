import SwiftUI
import UniformTypeIdentifiers

private extension Color {
    static let canvas = Color(red: 0.063, green: 0.078, blue: 0.086)
    static let panel = Color(red: 0.098, green: 0.122, blue: 0.133)
    static let separator = Color(red: 0.169, green: 0.208, blue: 0.220)
    static let secondaryText = Color(red: 0.55, green: 0.60, blue: 0.61)
    static let signal = Color(red: 0.949, green: 0.651, blue: 0.353)
}

private extension View {
    func hoverCaption(_ text: String) -> some View {
        help(text)
            .background(ToolbarTooltip(text: text))
    }
}

private struct ToolbarTooltip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> TooltipAnchor {
        TooltipAnchor(text: text)
    }

    func updateNSView(_ view: TooltipAnchor, context: Context) {
        view.text = text
        view.install()
    }
}

private final class TooltipAnchor: NSView {
    var text: String

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
        DispatchQueue.main.async { [weak self] in self?.install() }
    }

    override func layout() {
        super.layout()
        install()
    }

    func install() {
        toolTip = text
        var current: NSView? = superview
        var depth = 0
        while let view = current, depth < 6 {
            if view.bounds.width > 0, view.bounds.width < 180 {
                view.toolTip = text
            }
            current = view.superview
            depth += 1
        }
    }
}

struct ContentView: View {
    @ObservedObject var document: MapDocument

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                mapArea
                Divider().overlay(Color.separator)
                statusBar
            }
            Divider().overlay(Color.separator)
            InspectorView(document: document)
                .frame(width: 278)
                .background(Color.panel)
        }
        .background(Color.canvas)
        .foregroundStyle(.white)
        .navigationTitle(document.map?.name ?? "Smap Viewer")
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(document.map?.name ?? "Smap Viewer")
                        .font(.headline)
                    if let sourceURL = document.sourceURL {
                        Text(sourceURL.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItemGroup {
                Toggle(isOn: Binding(
                    get: { document.interactionMode == .transformLayer },
                    set: { document.interactionMode = $0 ? .transformLayer : .navigate }
                )) {
                    Label("Сдвиг слоя", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
                .toggleStyle(.button)
                .disabled(document.selectedLayer == nil)
                .hoverCaption("Сдвиг слоя")

                Toggle(isOn: Binding(
                    get: { document.interactionMode == .erase },
                    set: { document.interactionMode = $0 ? .erase : .navigate }
                )) {
                    Label("Ластик", systemImage: "eraser")
                }
                .toggleStyle(.button)
                .disabled(document.selectedLayer == nil)
                .hoverCaption("Ластик")

                Button {
                    document.exportPNG()
                } label: {
                    Label("Экспорт PNG", systemImage: "square.and.arrow.up")
                }
                .disabled(document.map == nil)
                .hoverCaption("Экспорт PNG")

                Button {
                    document.chooseFile(adding: true)
                } label: {
                    Label("Добавить", systemImage: "plus.square.on.square")
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .hoverCaption("Добавить карту")

                Button {
                    document.chooseFile()
                } label: {
                    Label("Открыть", systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)
                .hoverCaption("Открыть карту")
            }
        }
        .alert("Не удалось выполнить операцию", isPresented: Binding(
            get: { document.errorMessage != nil },
            set: { if !$0 { document.errorMessage = nil } }
        )) {
            Button("Закрыть") { document.errorMessage = nil }
        } message: {
            Text(document.errorMessage ?? "")
        }
        .onAppear {
            let urls = CommandLine.arguments.dropFirst()
                .map { URL(fileURLWithPath: $0) }
                .filter { $0.pathExtension.lowercased() == "smap" }
            for (index, url) in urls.enumerated() {
                document.load(url: url, mode: index == 0 ? .replace : .add)
            }
        }
    }

    private var interactionHint: String {
        switch document.interactionMode {
        case .erase:
            return "Ластик – левая кнопка стирает квадратом  •  Правая – камера  •  [ ] меняют размер"
        case .transformLayer:
            return "Правая кнопка – сдвиг слоя  •  Зажатое колесико – поворот  •  Левая кнопка – камера"
        case .navigate:
            return "Перетаскивание – сдвиг камеры  •  Колесо – масштаб  •  Двойной щелчок – вписать"
        }
    }

    private var mapArea: some View {
        ZStack {
            Color.canvas
            if !document.layers.isEmpty {
                MapCanvas(document: document)
            } else {
                EmptyMapView { document.chooseFile() }
            }

            if document.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Читаем облако точек…")
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }

            if document.isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.signal, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(14)
                    .background(Color.signal.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $document.isDropTargeted) { providers in
            guard !providers.isEmpty else { return false }
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.pathExtension.lowercased() == "smap" else { return }
                    Task { @MainActor in document.add(url: url) }
                }
            }
            return true
        }
    }

    private var statusBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 12) {
                CoordinateLabel(axis: "X", value: document.cursorPosition?.x)
                CoordinateLabel(axis: "Y", value: document.cursorPosition?.y)
            }
            .frame(minWidth: 210, alignment: .leading)

            Text(interactionHint)
                .font(.caption)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(1)

            Spacer()
            if !document.layers.isEmpty {
                Button { document.zoom(by: 0.8) } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless)
                    .help("Уменьшить")
                Text(document.zoomLevel, format: .percent.precision(.fractionLength(0)))
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 48)
                Button { document.zoom(by: 1.25) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Увеличить")
                Button { document.fit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless)
                    .help("Вписать карту (⌘0)")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.panel)
    }
}

private struct EmptyMapView: View {
    let open: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.separator, lineWidth: 1)
                    .frame(width: 90, height: 90)
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Color.signal)
            }
            VStack(spacing: 7) {
                Text("Откройте облако точек")
                    .font(.title2.weight(.medium))
                Text("Перетащите сюда файл .smap\nили выберите его на диске")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.secondaryText)
            }
            Button("Выбрать SMAP-файл", action: open)
                .buttonStyle(.borderedProminent)
                .tint(Color.signal)
                .foregroundStyle(.black)
                .controlSize(.large)
        }
    }
}

private struct CoordinateLabel: View {
    let axis: String
    let value: CGFloat?

    var body: some View {
        HStack(spacing: 5) {
            Text(axis)
                .foregroundStyle(Color.signal)
            Text(value.map { String(format: "%.3f", $0) } ?? "—")
                .foregroundStyle(.white)
        }
        .font(.system(.caption, design: .monospaced))
    }
}

private struct InspectorView: View {
    @ObservedObject var document: MapDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                section(document.layers.isEmpty ? "Слои" : "Слои (\(document.layers.count))") {
                    ForEach(document.layers) { layer in
                        LayerRow(document: document, layer: layer)
                    }
                    Button {
                        document.chooseFile(adding: true)
                    } label: {
                        Label("Добавить карту…", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.signal)
                }

                if let layer = document.selectedLayer {
                    section("Выбранный слой") {
                        HStack {
                            Text("Цвет точек")
                            Spacer()
                            LayerColorSwatch(color: layer.color, diameter: 14)
                            PointColorPicker(selected: layer.color) { color in
                                document.setColor(color, for: layer.id)
                            }
                            .frame(width: 132)
                        }

                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text("Непрозрачность")
                                Spacer()
                                Text(layer.opacity, format: .percent.precision(.fractionLength(0)))
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(Color.secondaryText)
                            }
                            Slider(value: Binding(
                                get: { layer.opacity },
                                set: { document.setOpacity($0, for: layer.id) }
                            ), in: 0.05...1)
                                .tint(Color.signal)
                        }

                        HStack {
                            Button {
                                document.moveLayer(layer.id, by: -1)
                            } label: {
                                Label("Ниже", systemImage: "arrow.down")
                            }
                            .disabled(document.layers.first?.id == layer.id)
                            Button {
                                document.moveLayer(layer.id, by: 1)
                            } label: {
                                Label("Выше", systemImage: "arrow.up")
                            }
                            .disabled(document.layers.last?.id == layer.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    section("Сопоставление") {
                        TransformControls(document: document, layer: layer)
                    }

                    section("Ластик") {
                        EraserControls(document: document)
                    }

                    section("Метаданные") {
                        let map = layer.map
                        InfoRow(title: "Формат", value: map.header.mapType ?? "—")
                        InfoRow(title: "Версия", value: map.header.version ?? "—")
                        InfoRow(title: "Разрешение", value: map.header.resolution.map { String(format: "%.3f м", $0) } ?? "—")
                        InfoRow(title: "Точек", value: map.points.count.formatted())
                        if map.skippedPoints > 0 {
                            InfoRow(title: "Пропущено", value: map.skippedPoints.formatted(), warning: true)
                        }
                    }

                    section("Границы слоя") {
                        let map = layer.map
                        InfoRow(title: "Ширина", value: String(format: "%.3f м", map.bounds.width))
                        InfoRow(title: "Высота", value: String(format: "%.3f м", map.bounds.height))
                        InfoRow(title: "X min", value: String(format: "%.3f", map.bounds.minX))
                        InfoRow(title: "Y min", value: String(format: "%.3f", map.bounds.minY))
                    }
                } else {
                    section("О формате") {
                        Text("SMAP — карта лидара в формате JSON. Откройте первую карту, затем добавляйте другие слоями для сопоставления в общих координатах.")
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(Color.secondaryText)
                    }
                }

                if !document.layers.isEmpty {
                    section("Отображение") {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text("Размер точки")
                                Spacer()
                                Text(document.pointSize, format: .number.precision(.fractionLength(1)))
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(Color.secondaryText)
                            }
                            Slider(value: $document.pointSize, in: 1...6, step: 0.5)
                                .tint(Color.signal)
                        }
                        Toggle("Координатная сетка", isOn: $document.showsGrid)
                            .toggleStyle(VisibleCheckboxToggleStyle())
                    }
                }
                Spacer(minLength: 12)
            }
            .padding(18)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            VStack(alignment: .leading, spacing: 10, content: content)
            Divider().overlay(Color.separator)
        }
    }
}

private struct LayerRow: View {
    @ObservedObject var document: MapDocument
    let layer: MapLayer

    private var isSelected: Bool { document.selectedLayerID == layer.id }
    private var layerTint: Color { Color(layer.color.color) }

    var body: some View {
        HStack(spacing: 9) {
            Button {
                document.selectedLayerID = layer.id
            } label: {
                HStack(spacing: 9) {
                    LayerColorSwatch(color: layer.color, diameter: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(layer.map.name)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(isSelected
                             ? "Выбран · \(layer.map.points.count.formatted()) точек"
                             : "\(layer.map.points.count.formatted()) точек")
                            .font(.caption)
                            .foregroundStyle(isSelected ? layerTint : Color.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                document.setVisibility(!layer.isVisible, for: layer.id)
            } label: {
                Image(systemName: layer.isVisible ? "eye" : "eye.slash")
                    .foregroundStyle(layer.isVisible ? Color.secondaryText : Color.signal)
            }
            .buttonStyle(.borderless)
            .help(layer.isVisible ? "Скрыть слой" : "Показать слой")

            Button {
                document.removeLayer(layer.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(Color.secondaryText)
            }
            .buttonStyle(.borderless)
            .help("Удалить слой")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? layerTint.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isSelected ? layerTint : Color.clear, lineWidth: 1.5)
        )
    }
}

private struct PointColorPicker: NSViewRepresentable {
    let selected: PointColor
    let onSelect: (PointColor) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.changed(_:))
        popup.bezelStyle = .rounded
        popup.font = .systemFont(ofSize: NSFont.systemFontSize)
        popup.appearance = NSAppearance(named: .darkAqua)
        popup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return popup
    }

    func updateNSView(_ popup: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        let titles = PointColor.allCases.map(\.rawValue)
        if popup.itemTitles != titles {
            popup.removeAllItems()
            for color in PointColor.allCases {
                popup.addItem(withTitle: color.rawValue)
            }
        }
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)
        ]
        for item in popup.itemArray {
            item.attributedTitle = NSAttributedString(string: item.title, attributes: titleAttributes)
        }
        if popup.titleOfSelectedItem != selected.rawValue {
            popup.selectItem(withTitle: selected.rawValue)
        }
        popup.attributedTitle = NSAttributedString(string: selected.rawValue, attributes: titleAttributes)
    }

    final class Coordinator: NSObject {
        var onSelect: (PointColor) -> Void

        init(onSelect: @escaping (PointColor) -> Void) {
            self.onSelect = onSelect
        }

        @objc func changed(_ sender: NSPopUpButton) {
            guard let title = sender.titleOfSelectedItem,
                  let color = PointColor(rawValue: title) else { return }
            onSelect(color)
        }
    }
}

private struct LayerColorSwatch: View {
    let color: PointColor
    var diameter: CGFloat = 12

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.white.opacity(0.92), lineWidth: 1.4)
            Circle().strokeBorder(Color.black.opacity(0.8), lineWidth: 1).padding(1.4)
            Circle().fill(Color(color.color)).padding(2.6)
        }
        .frame(width: diameter, height: diameter)
    }
}

private struct TransformControls: View {
    @ObservedObject var document: MapDocument
    let layer: MapLayer

    private var offsetX: Binding<Double> {
        Binding(
            get: { layer.transform.offsetX },
            set: { document.setOffset(x: $0, for: layer.id) }
        )
    }

    private var offsetY: Binding<Double> {
        Binding(
            get: { layer.transform.offsetY },
            set: { document.setOffset(y: $0, for: layer.id) }
        )
    }

    private var rotation: Binding<Double> {
        Binding(
            get: { layer.transform.rotationDegrees },
            set: { document.setRotation($0, for: layer.id) }
        )
    }

    private func trackEdit(_ editing: Bool) {
        if editing { document.beginContinuousEdit() }
        else { document.endContinuousEdit() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Перетаскивать выбранный слой", isOn: Binding(
                get: { document.interactionMode == .transformLayer },
                set: { document.interactionMode = $0 ? .transformLayer : .navigate }
            ))
            .toggleStyle(VisibleCheckboxToggleStyle())

            HStack {
                Text("Сдвиг X")
                Spacer()
                LiveNumberField(title: "X", value: offsetX, fractionDigits: 3, onEditing: trackEdit)
                    .frame(width: 82)
                Text("м").foregroundStyle(Color.secondaryText)
            }
            HStack {
                Text("Сдвиг Y")
                Spacer()
                LiveNumberField(title: "Y", value: offsetY, fractionDigits: 3, onEditing: trackEdit)
                    .frame(width: 82)
                Text("м").foregroundStyle(Color.secondaryText)
            }
            HStack {
                Text("Поворот")
                Spacer()
                LiveNumberField(title: "Градусы", value: rotation, fractionDigits: 1, onEditing: trackEdit)
                    .frame(width: 82)
                Text("°").foregroundStyle(Color.secondaryText)
            }
            Slider(value: rotation, in: -180...180, step: 1, onEditingChanged: trackEdit)
                .tint(Color.signal)

            HStack {
                Button {
                    document.rotateLayer(layer.id, by: -90)
                } label: {
                    Label("−90°", systemImage: "rotate.left")
                }
                Button {
                    document.rotateLayer(layer.id, by: 90)
                } label: {
                    Label("+90°", systemImage: "rotate.right")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Сбросить сдвиг и поворот") {
                document.resetTransform(for: layer.id)
            }
            .buttonStyle(.borderless)
            .disabled(layer.transform.isIdentity)

            Text("Вращение вокруг центра карты. Правая кнопка сдвигает слой, зажатое колесико поворачивает его. Стрелки сдвигают на 5 см, с Shift – на 1 м. Клавиши [ ] поворачивают на 1°, с Shift – на 15°.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color.secondaryText)
        }
    }
}

private struct LiveNumberField: View {
    let title: String
    @Binding var value: Double
    let fractionDigits: Int
    var onEditing: (Bool) -> Void = { _ in }

    @State private var text = ""
    @State private var isFocused = false

    var body: some View {
        ContrastNumberField(title: title, text: $text) { focused in
            if focused {
                onEditing(true)
                isFocused = true
            } else {
                isFocused = false
                if let parsed = parse(text), parsed.isFinite { value = parsed }
                text = formatted(value)
                onEditing(false)
            }
        }
        .onAppear { text = formatted(value) }
        .onChange(of: text) { newText in
            if let parsed = parse(newText), parsed.isFinite { value = parsed }
        }
        .onChange(of: value) { newValue in
            if isFocused, let entered = parse(text), entered == newValue { return }
            text = formatted(newValue)
        }
    }

    private func parse(_ input: String) -> Double? {
        let normalized = input
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
            .filter { !$0.isWhitespace }
        return Double(normalized)
    }

    private func formatted(_ number: Double) -> String {
        var result = String(format: "%.\(fractionDigits)f", number)
        if result.contains(".") {
            while result.last == "0" { result.removeLast() }
            if result.last == "." { result.removeLast() }
        }
        return result == "-0" ? "0" : result
    }
}

private struct ContrastNumberField: NSViewRepresentable {
    let title: String
    @Binding var text: String
    var onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onFocusChange: onFocusChange)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.placeholderString = title
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.backgroundColor = .white
        field.textColor = .black
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.focusRingType = .exterior
        field.appearance = NSAppearance(named: .aqua)
        field.cell?.sendsActionOnEndEditing = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onFocusChange = onFocusChange
        if field.stringValue != text {
            field.stringValue = text
        }
        field.textColor = .black
        field.backgroundColor = .white
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onFocusChange: (Bool) -> Void

        init(text: Binding<String>, onFocusChange: @escaping (Bool) -> Void) {
            self.text = text
            self.onFocusChange = onFocusChange
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            onFocusChange(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            onFocusChange(false)
        }
    }
}

private struct EraserControls: View {
    @ObservedObject var document: MapDocument

    private var size: Binding<Double> {
        Binding(
            get: { document.eraserSize },
            set: { document.setEraserSize($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Стирать выбранный слой", isOn: Binding(
                get: { document.interactionMode == .erase },
                set: { document.interactionMode = $0 ? .erase : .navigate }
            ))
            .toggleStyle(VisibleCheckboxToggleStyle())

            HStack {
                Text("Сторона")
                Spacer()
                LiveNumberField(title: "Метры", value: size, fractionDigits: 2)
                    .frame(width: 82)
                Text("м").foregroundStyle(Color.secondaryText)
            }
            Slider(value: size, in: 0.05...10, step: 0.05)
                .tint(Color.signal)
            Text("Квадрат стирает точки выбранного слоя. Левая кнопка проводит ластик, правая двигает камеру. Клавиши [ ] меняют сторону на 5 см, с Shift – на 0,5 м.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color.secondaryText)
        }
    }
}

private struct InfoRow: View {
    let title: String
    let value: String
    var warning = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .foregroundStyle(Color.secondaryText)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(warning ? Color.signal : .white)
                .multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }
}

private struct VisibleCheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(configuration.isOn ? Color.signal : Color.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(configuration.isOn ? Color.signal : Color.white.opacity(0.9), lineWidth: 1.4)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.black)
                    }
                }
                .frame(width: 15, height: 15)
                configuration.label
                    .foregroundStyle(Color.white)
                    .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(.plain)
    }
}
