import AppKit
import PDFKit

/// Context actions share the extraction backend. Only an explicit copy starts recognition.
@MainActor
final class PDFContentMenu: NSObject {
    enum Action { case image(CGRect), table(CGPoint, CGRect?) }
    struct Notice {
        let text: String
        let cancel: (() -> Void)?
    }

    private weak var view: PDFView?
    private let presentNotice: (Notice?) -> Void
    private var task: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var generation = UUID()

    init(view: PDFView, presentNotice: @escaping (Notice?) -> Void) {
        self.view = view
        self.presentNotice = presentNotice
    }
    deinit { task?.cancel(); dismissal?.cancel() }

    func insert(in menu: NSMenu, page: PDFPage, imageBounds: CGRect?, point: CGPoint, selection: CGRect?, prioritizesText: Bool) {
        guard page.document === view?.document, let document = page.document, !document.isLocked, document.allowsCopying else { return }
        var items: [NSMenuItem] = []
        if let bounds = imageBounds {
            let image = command("Copy Image", page: page, action: .image(bounds))
            if prioritizesText {
                items.append(image)
            } else {
                if menu.numberOfItems > 0 { menu.insertItem(.separator(), at: 0) }
                menu.insertItem(image, at: 0)
            }
        }
        if #available(macOS 26.0, *) { items.append(command("Copy Table", page: page, action: .table(point, selection))) }
        guard !items.isEmpty else { return }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        items.forEach(menu.addItem)
    }
    private func command(_ title: String, page: PDFPage, action: Action) -> NSMenuItem {
        let command = PDFContentMenuAction(owner: self, page: page, action: action)
        let item = NSMenuItem(title: title, action: #selector(PDFContentMenuAction.invoke(_:)), keyEquivalent: "")
        item.target = command; item.representedObject = command
        return item
    }
    func cancel() {
        generation = UUID(); task?.cancel(); task = nil; dismissal?.cancel(); dismissal = nil
        presentNotice(nil)
    }
    fileprivate func perform(page: PDFPage, action: Action) {
        guard page.document === view?.document else { return }
        cancel()
        do {
            let snapshot = try PDFContentRegions.Snapshot(page)
            let reference = page.pageRef, token = generation, clipboardRevision = NSPasteboard.general.changeCount
            if case .table = action {
                presentNotice(Notice(text: "Copying table…", cancel: { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.cancel()
                }))
            }
            task = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let bytes: Data, type: NSPasteboard.PasteboardType
                    switch action {
                    case .image(let bounds):
                        bytes = try PDFContentRegions.png(snapshot, bounds: bounds); type = .png
                    case .table(let point, let selection):
                        let tables = try await PDFTableRegions.recognise(snapshot)
                        let table = try PDFTableRegions.target(in: tables, point: point, selection: selection)
                        bytes = Data(table.tsv.utf8); type = .string
                    }
                    try Task.checkCancellation()
                    await MainActor.run { [weak self] in
                        guard let self, self.generation == token, let view = self.view else { return }
                        self.task = nil
                        guard page.document === view.document, page.document?.allowsCopying == true,
                              page.pageRef === reference, page.rotation == snapshot.rotation, page.bounds(for: .cropBox) == snapshot.bounds else {
                            self.finish("The page changed. Copy again."); return
                        }
                        guard NSPasteboard.general.changeCount == clipboardRevision else { self.finish("Copy cancelled. Clipboard changed."); return }
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setData(bytes, forType: type)
                        if case .table = action { self.finish("Table copied.") } else { self.cancel() }
                    }
                } catch is CancellationError { }
                catch {
                    let message = error.localizedDescription
                    await MainActor.run { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.task = nil; self.finish(message)
                    }
                }
            }
        } catch { finish(error.localizedDescription) }
    }
    func report(_ message: String) {
        cancel()
        finish(message)
    }

    private func finish(_ message: String) {
        presentNotice(Notice(text: message, cancel: nil))
        let token = generation
        dismissal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
            guard let self, self.generation == token else { return }
            self.cancel()
        }
    }
}

@MainActor
private final class PDFContentMenuAction: NSObject {
    weak var owner: PDFContentMenu?
    let page: PDFPage
    let action: PDFContentMenu.Action
    let reference: CGPDFPage?
    let crop: CGRect
    let rotation: Int
    init(owner: PDFContentMenu, page: PDFPage, action: PDFContentMenu.Action) {
        self.owner = owner; self.page = page; self.action = action
        reference = page.pageRef; crop = page.bounds(for: .cropBox); rotation = page.rotation
    }
    @objc func invoke(_ sender: Any?) {
        guard page.pageRef === reference, page.rotation == rotation, page.bounds(for: .cropBox) == crop else { return }
        owner?.perform(page: page, action: action)
    }
}
