import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    let chat: GatewayChat
    /// Opens the command browser; the composer handles the picked command.
    var browseCommands: (@escaping (SlashCommand) -> Void) -> Void = { _ in }
    @Environment(\.characterColor) private var color
    @State private var text = ""
    @State private var attachments: [PendingAttachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var showAttach = false
    @State private var focused = false

    private var canSend: Bool {
        chat.connection.state == .connected &&
            (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    var body: some View {
        VStack(spacing: 8) {
            CommandSuggestions(commands: chat.commands, text: $text) { cmd in
                Task { await chat.send(cmd, attachments: []) }
            }
            .animation(.snappy, value: text.hasPrefix("/"))

            if let reply = chat.replyTarget {
                ReplyChip(quote: reply.text) { withAnimation(.snappy) { chat.replyTarget = nil } }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !attachments.isEmpty { attachmentStrip }

            HStack(alignment: .bottom, spacing: 6) {
                Button { showAttach = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ZStack(alignment: .leading) {
                    if text.isEmpty {
                        Text("Message")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .allowsHitTesting(false)
                    }
                    ComposerTextView(text: $text, isFocused: $focused, onPasteImages: addPastedImages) {
                        if canSend { send() }
                    }
                }
                .padding(.vertical, 9)

                sendButton
            }
            .padding(.leading, 6).padding(.trailing, 5).padding(.vertical, 3)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .animation(.snappy, value: chat.replyTarget)
        .onChange(of: chat.replyTarget) { _, target in
            if target != nil { focused = true }
        }
        // Drafts survive switching chats, select mode (which swaps the composer out) and relaunches.
        .onAppear { if text.isEmpty { text = ChatLocalStore.shared.draft(chat.draftKey) } }
        .onChange(of: chat.draftKey) { _, key in text = ChatLocalStore.shared.draft(key) }
        .onChange(of: text) { _, t in ChatLocalStore.shared.setDraft(t, for: chat.draftKey) }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: photoItems) { _, items in Task { await loadPhotos(items) } }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { loadFiles(urls) }
        }
        .optionsSheet(isPresented: $showAttach) {
            KitAction("Photo Library", systemImage: "photo.on.rectangle") { showPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                KitAction("Camera", systemImage: "camera") { showCamera = true }
            }
            KitAction("Files", systemImage: "folder") { showFiles = true }
            KitAction("Commands", systemImage: "command") {
                browseCommands { c in
                    if c.acceptsArgs || !c.args.isEmpty {
                        text = c.trigger + " "
                        focused = true
                    } else {
                        Task { await chat.send(c.trigger, attachments: []) }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                Task {
                    let a = await Task.detached(priority: .userInitiated) {
                        image.jpegData(compressionQuality: 0.85).map { PendingAttachment(fileName: "Photo.jpg", mimeType: "image/jpeg", data: $0) }
                    }.value
                    if let a { attachments.append(a) }
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var sendButton: some View {
        if chat.isRunning && text.isEmpty {
            Button {
                Task { await chat.stop() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 34, height: 34)
                    .background(color, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 2)
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(canSend ? Theme.background : .white.opacity(0.4))
                    .frame(width: 34, height: 34)
                    .background(canSend ? color : Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .padding(.bottom, 2)
            .animation(.snappy, value: canSend)
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let img = a.thumbnail {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                VStack(spacing: 4) {
                                    Image(systemName: "doc").font(.title3)
                                    Text(a.fileName).font(.system(size: 9)).lineLimit(2)
                                }
                                .padding(6)
                            }
                        }
                        .frame(width: 64, height: 64)
                        .background(Theme.card)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                        Button {
                            attachments.removeAll { $0.id == a.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                    }
                }
            }
            .padding(.top, 6).padding(.horizontal, 4)
        }
    }

    private func send() {
        var t = text
        let a = attachments
        if let reply = chat.replyTarget, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !t.hasPrefix("/") {
            t = ReplyQuote.compose(quote: reply.text, text: t.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        chat.replyTarget = nil
        text = ""; attachments = []; photoItems = []
        Task { await chat.send(t, attachments: a) }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            // Re-encode as JPEG so HEIC photos stay small and widely supported. Off the main
            // thread: decoding and encoding a full-size photo froze the composer for a moment.
            let a = await Task.detached(priority: .userInitiated) {
                let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85) ?? data
                return PendingAttachment(fileName: "Photo.jpg", mimeType: "image/jpeg", data: jpeg)
            }.value
            attachments.append(a)
        }
        photoItems = []
    }

    /// Images pasted into the message field (Cmd+V on Mac, Paste from the edit menu on iPhone).
    private func addPastedImages(_ images: [UIImage]) {
        Task {
            let encoded = await Task.detached(priority: .userInitiated) {
                images.compactMap { img in
                    img.jpegData(compressionQuality: 0.85).map { PendingAttachment(fileName: "Image.jpg", mimeType: "image/jpeg", data: $0) }
                }
            }.value
            attachments.append(contentsOf: encoded)
        }
    }

    private func loadFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            attachments.append(PendingAttachment(fileName: url.lastPathComponent, mimeType: mime, data: data))
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Multiline composer field that also accepts pasted images. On Mac Catalyst, Return sends
/// immediately and Shift+Return inserts a newline; on iPhone, Return inserts a newline.
private struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var maxLines: Int = 6
    var onPasteImages: ([UIImage]) -> Void
    var onSend: () -> Void

    #if targetEnvironment(macCatalyst)
    static let returnSends = true
    #else
    static let returnSends = false
    #endif

    final class ComposerUITextView: UITextView {
        var onSend: (() -> Void)?
        var onPasteImages: (([UIImage]) -> Void)?

        override var keyCommands: [UIKeyCommand]? {
            guard ComposerTextView.returnSends else { return super.keyCommands }
            let sendReturn = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleReturn))
            sendReturn.wantsPriorityOverSystemBehavior = true
            let newlineReturn = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturn))
            newlineReturn.wantsPriorityOverSystemBehavior = true
            let sendNumpad = UIKeyCommand(input: "\u{3}", modifierFlags: [], action: #selector(handleReturn))
            sendNumpad.wantsPriorityOverSystemBehavior = true
            let newlineNumpad = UIKeyCommand(input: "\u{3}", modifierFlags: .shift, action: #selector(handleShiftReturn))
            newlineNumpad.wantsPriorityOverSystemBehavior = true
            return [sendReturn, newlineReturn, sendNumpad, newlineNumpad] + (super.keyCommands ?? [])
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(handleReturn) || action == #selector(handleShiftReturn) {
                return isFirstResponder && markedTextRange == nil
            }
            // `hasImages` doesn't read the pasteboard contents, so it doesn't trigger the paste prompt.
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            // Images win over text: a copied web image also carries its URL as a string.
            let board = UIPasteboard.general
            if board.hasImages, let images = board.images, !images.isEmpty {
                onPasteImages?(images)
                return
            }
            super.paste(sender)
        }

        @objc private func handleReturn() {
            onSend?()
        }

        @objc private func handleShiftReturn() {
            insertText("\n")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let overflows = contentSize.height > bounds.height + 1
            if showsVerticalScrollIndicator != overflows {
                showsVerticalScrollIndicator = overflows
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ComposerUITextView {
        let tv = ComposerUITextView()
        tv.delegate = context.coordinator
        tv.onSend = onSend
        tv.onPasteImages = onPasteImages
        tv.font = .systemFont(ofSize: 16)
        tv.textColor = .label
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.allowsEditingTextAttributes = false
        tv.isScrollEnabled = true
        tv.bounces = false
        tv.showsHorizontalScrollIndicator = false
        tv.showsVerticalScrollIndicator = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return tv
    }

    func updateUIView(_ uiView: ComposerUITextView, context: Context) {
        context.coordinator.parent = self
        uiView.onSend = onSend
        uiView.onPasteImages = onPasteImages

        if uiView.text != text {
            uiView.text = text
            let end = uiView.endOfDocument
            uiView.selectedTextRange = uiView.textRange(from: end, to: end)
            if text.isEmpty {
                uiView.contentOffset = .zero
            }
            uiView.invalidateIntrinsicContentSize()
        }

        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.becomeFirstResponder() }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerUITextView, context: Context) -> CGSize? {
        let lineHeight = uiView.font?.lineHeight ?? 20
        let minHeight = ceil(lineHeight)
        let maxHeight = ceil(lineHeight * CGFloat(maxLines))
        let targetWidth = (proposal.width ?? uiView.bounds.width) > 0 ? (proposal.width ?? uiView.bounds.width) : 200
        let fitting = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        let height = min(max(ceil(fitting.height), minHeight), maxHeight)
        return CGSize(width: proposal.width ?? fitting.width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextView
        init(_ parent: ComposerTextView) { self.parent = parent }

        private static func isShiftOrOptionHeld() -> Bool {
            #if targetEnvironment(macCatalyst)
            guard let cls: AnyClass = NSClassFromString("NSEvent") else { return false }
            let sel = NSSelectorFromString("modifierFlags")
            guard let method = class_getClassMethod(cls, sel) else { return false }
            typealias Fn = @convention(c) (AnyClass, Selector) -> UInt
            let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            let flags = fn(cls, sel)
            // NSEventModifierFlagShift (1 << 17) | NSEventModifierFlagOption (1 << 19)
            return (flags & ((1 << 17) | (1 << 19))) != 0
            #else
            return false
            #endif
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if ComposerTextView.returnSends, text == "\n", textView.markedTextRange == nil, !Self.isShiftOrOptionHeld() {
                parent.onSend()
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            if parent.text != textView.text {
                parent.text = textView.text
            }
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }
    }
}
