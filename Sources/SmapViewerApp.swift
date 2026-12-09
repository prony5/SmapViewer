import SwiftUI

@main
struct SmapViewerApp: App {
    @StateObject private var document = MapDocument()

    var body: some Scene {
        WindowGroup("Smap Viewer") {
            ContentView(document: document)
                .frame(minWidth: 860, minHeight: 580)
                .onOpenURL { url in
                    if url.isFileURL { document.add(url: url) }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Открыть карту…") { document.chooseFile() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Добавить карту слоем…") { document.chooseFile(adding: true) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Отменить") { document.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!document.canUndo)
                Button("Вернуть") { document.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!document.canRedo)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Сохранить карту…") { document.saveSelectedMap() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(document.map == nil)
            }
            CommandMenu("Вид") {
                Button("Вписать карту") { document.fit() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(document.map == nil)
                Toggle("Показывать сетку", isOn: $document.showsGrid)
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(document.map == nil)
            }
        }
    }
}
