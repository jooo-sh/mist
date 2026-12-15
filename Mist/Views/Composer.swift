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
    @FocusState private var focused: Bool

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

                TextField("Message", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 16))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .padding(.vertical, 9)

                sendButton
            }
            .padding(.leading, 6).padding(.trailing, 5).padding(.vertical, 3)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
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
        let t = text, a = attachments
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
