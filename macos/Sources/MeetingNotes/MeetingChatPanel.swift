import AppKit
import SwiftUI

enum ChatTexts {
    static let placeholder = "Ask anything"
    static let input = "Ask a question about this meeting"
    static let messages = "Questions and answers about this meeting"
    static let newChat = "New chat"
    static let collapse = "Collapse chat"
    static let thinking = "Thinking…"
    static let openSettings = "Open settings"
    static let tryAgain = "Try again"
}

/// "Ask anything" below the editor and the preview. Collapsed it is only the input field.
struct MeetingChatPanel: View {
    @ObservedObject var store: MeetingStore
    let meeting: Meeting
    @Binding var expanded: Bool
    /// Height left for the editor (without the image strip); the answers take at most about half of it.
    var editorHeight: CGFloat
    var openSettings: () -> Void
    @ViewState private var draft = ""
    @ViewState private var inputHeight: CGFloat = 20

    static func messagesMaxHeight(editorHeight: CGFloat) -> CGFloat { max(120, editorHeight * 0.55 - 110) }

    private var history: [ChatMessage] { meeting.chat ?? [] }
    private var pending: String? { store.chatPending[meeting.id] }
    private var failure: ChatFailure? { store.chatFailures[meeting.id] }
    private var hasContent: Bool { !history.isEmpty || pending != nil || failure != nil }
    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pending == nil && store.chatAvailable(meeting)
    }

    var body: some View {
        VStack(spacing: 0) {
            if expanded && hasContent {
                HStack(spacing: 14) {
                    Spacer()
                    Button { store.clearChat(meeting.id); expanded = false } label: { Image(systemName: "square.and.pencil") }
                        .help(ChatTexts.newChat).accessibilityLabel(ChatTexts.newChat)
                    Button { expanded = false } label: { Image(systemName: "chevron.down") }
                        .help(ChatTexts.collapse).accessibilityLabel(ChatTexts.collapse)
                }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Palette.muted).padding(.horizontal, 20).padding(.top, 12)
                messages
            }
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(ChatTexts.placeholder).font(.system(size: 14)).foregroundStyle(Palette.muted).allowsHitTesting(false)
                }
                ChatInputView(text: $draft, height: $inputHeight, onSend: send,
                              onEscape: { expanded = false }, onFocus: { if hasContent { expanded = true } })
                    .frame(height: min(120, max(20, inputHeight)))
                    .accessibilityLabel(ChatTexts.input)
            }.padding(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
        }
        .background(Palette.paper)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Palette.line).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 2)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, message in
                        if message.role == ChatMessage.Role.user.rawValue { question(message.text) }
                        else { MarkdownText(text: message.text).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    if let pending {
                        question(pending)
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).frame(width: 13, height: 13)
                            Text(ChatTexts.thinking).font(.system(size: 13)).foregroundStyle(Palette.muted)
                        }
                    } else if let failure {
                        question(failure.question)
                        VStack(alignment: .leading, spacing: 4) {
                            Label(failure.message, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.accent)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(failure.configuration ? ChatTexts.openSettings : ChatTexts.tryAgain) {
                                if failure.configuration { openSettings() } else { store.retryChat(meeting.id) }
                            }.buttonStyle(.link).font(.system(size: 12))
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(EdgeInsets(top: 2, leading: 23, bottom: 16, trailing: 23))
            }
            .frame(maxHeight: Self.messagesMaxHeight(editorHeight: editorHeight))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(ChatTexts.messages)
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: history.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: pending) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func question(_ text: String) -> some View {
        ChatBubbleRow(trailing: true) {
            Text(text).font(.system(size: 13)).lineSpacing(5).textSelection(.enabled)
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(Palette.transcriptOthers, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                                                                 bottomTrailingRadius: 4, topTrailingRadius: 14))
        }
    }

    private func send() {
        guard canSend else { return }
        let question = draft
        draft = ""
        expanded = true
        store.askAboutMeeting(meeting.id, question: question)
    }
}

/// Multi-line question field: Return sends, Shift+Return starts a new line, Esc collapses the panel.
struct ChatInputView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var onSend: () -> Void
    var onEscape: () -> Void
    var onFocus: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = ChatTextView(frame: .zero)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = .zero
        view.font = .systemFont(ofSize: 14)
        view.delegate = context.coordinator
        view.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus() }
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text, !view.hasMarkedText() { view.string = text; context.coordinator.measure(view) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInputView
        init(_ parent: ChatInputView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            measure(view)
        }
        func measure(_ view: NSTextView) {
            guard let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(for: container)
            let height = ceil(manager.usedRect(for: container).height)
            if abs(parent.height - height) > 0.5 { DispatchQueue.main.async { self.parent.height = height } }
        }
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { textView.insertNewlineIgnoringFieldEditor(nil); return true }
                parent.onSend()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) { parent.onEscape(); return true }
            return false
        }
    }
}

final class ChatTextView: NSTextView {
    var onFocus: () -> Void = { }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus() }
        return accepted
    }
}
