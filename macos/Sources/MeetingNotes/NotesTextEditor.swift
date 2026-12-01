import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "My notes" editor: a plain-text `NSTextView` that can consume a paste before the text view does
/// (images on the clipboard become attachments). Look and behaviour match the former SwiftUI `TextEditor`:
/// 14 pt system font, 7 pt line spacing, transparent background, native undo and input methods.
struct NotesTextEditor: NSViewRepresentable {
    var text: String
    var onChange: (String) -> Void
    var isEditable: Bool
    /// Returns true when the clipboard was consumed (nothing is inserted into the text).
    var onPaste: () -> Bool = { false }
    /// Enables Paste for a clipboard without text (for example only an image).
    var canPasteWithoutText: () -> Bool = { false }
    /// Returns true when a drop was consumed as images (nothing is inserted into the text).
    var onDropImages: (NSPasteboard) -> Bool = { _ in false }
    /// Files written by a drag source that only promises them (screenshot thumbnail, Photos).
    var onDropFiles: ([URL]) -> Void = { _ in }

    static let font = NSFont.systemFont(ofSize: 14)
    static let lineSpacing: CGFloat = 7

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = NotesTextView(frame: .zero)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = .zero
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Self.lineSpacing
        view.defaultParagraphStyle = paragraph
        view.font = Self.font
        view.textColor = .textColor
        view.typingAttributes = [.font: Self.font, .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor]
        view.string = text
        view.delegate = context.coordinator
        scroll.documentView = view
        update(view, coordinator: context.coordinator)
        view.updateDragTypeRegistration()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NotesTextView else { return }
        // Never replace the text while an input method composes, or the caret jumps.
        if view.string != text, !view.hasMarkedText() {
            let selection = view.selectedRanges
            // Undo steps refer to the replaced text; replaying them would corrupt the new one.
            if let storage = view.textStorage { view.undoManager?.removeAllActions(withTarget: storage) }
            view.undoManager?.removeAllActions(withTarget: view)
            view.string = text
            let length = (text as NSString).length
            view.selectedRanges = selection.map { NSValue(range: NSRange(location: min($0.rangeValue.location, length), length: 0)) }
        }
        update(view, coordinator: context.coordinator)
    }

    private func update(_ view: NotesTextView, coordinator: Coordinator) {
        if view.isEditable != isEditable { view.isEditable = isEditable }
        view.isSelectable = true
        view.pasteHandler = { [weak coordinator] in coordinator?.parent.onPaste() ?? false }
        view.canPasteWithoutText = { [weak coordinator] in coordinator?.parent.canPasteWithoutText() ?? false }
        view.dropHandler = { [weak coordinator] in coordinator?.parent.onDropImages($0) ?? false }
        view.promisedFilesHandler = { [weak coordinator] in coordinator?.parent.onDropFiles($0) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesTextEditor
        init(_ parent: NotesTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.onChange(view.string)
        }
    }
}

/// Every paste route (Cmd+V, Edit → Paste, context menu) calls `paste(_:)`; the handler goes first.
/// Dropped images (files, image data, promised files) are attachments, never their path as text.
final class NotesTextView: NSTextView {
    var pasteHandler: () -> Bool = { false }
    var canPasteWithoutText: () -> Bool = { false }
    var dropHandler: (NSPasteboard) -> Bool = { _ in false }
    var promisedFilesHandler: ([URL]) -> Void = { _ in }

    static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff] + Self.promiseTypes
    }

    /// Image files, image data or promised files: dropped as attachments.
    func carriesImages(_ pasteboard: NSPasteboard) -> Bool {
        if ClipboardImageReader.droppedImages(pasteboard) != nil { return true }
        return !Self.promises(pasteboard).isEmpty
    }
    static func promises(_ pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
        return receivers.filter { receiver in
            receiver.fileTypes.contains { UTType($0)?.conforms(to: .image) == true }
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isEditable && carriesImages(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isEditable && carriesImages(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        if handleDrop(sender.draggingPasteboard) { return true }
        return super.performDragOperation(sender)
    }

    /// The drop decision, also used by tests: images on the pasteboard first, then promised image files.
    func handleDrop(_ pasteboard: NSPasteboard) -> Bool {
        if dropHandler(pasteboard) { return true }
        let receivers = Self.promises(pasteboard)
        guard !receivers.isEmpty else { return false }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wallfly-drop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let group = DispatchGroup()
        let collected = LockedValue<[URL]>([])
        for receiver in receivers {
            group.enter()
            receiver.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: .init()) { url, error in
                if error == nil { collected.set(collected.get() + [url]) }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.promisedFilesHandler(collected.get().sorted { $0.lastPathComponent < $1.lastPathComponent })
            try? FileManager.default.removeItem(at: directory)
        }
        return true
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if pasteHandler() { return }
        super.paste(sender)
    }
    override func pasteAsPlainText(_ sender: Any?) {
        guard isEditable else { return }
        if pasteHandler() { return }
        super.pasteAsPlainText(sender)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)), isEditable, canPasteWithoutText() {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }
}
