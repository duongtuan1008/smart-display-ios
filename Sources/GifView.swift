import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct GifView: View {
    @EnvironmentObject private var store: DisplayStore
    @State private var picked: PhotosPickerItem?
    @State private var choosingFile = false

    var body: some View {
        NavigationStack {
            ConnectedOnly {
                Form {
                    Section {
                        HStack {
                            Spacer()
                            if let data = store.gifData {
                                AnimatedGif(data: data).frame(width: 150, height: 150)
                            } else {
                                ProgressView().frame(height: 150)
                            }
                            Spacer()
                        }
                        Toggle("Hiện GIF trên ảnh nền", isOn: Binding(
                            get: { store.gifEnabled },
                            set: { on in Task { await store.setGif(enabled: on) } }
                        ))
                    } footer: {
                        Text("GIF nằm ở góc phải trên của trang ảnh nền. App tự thu nhỏ GIF cho vừa mạch.")
                    }
                    Section {
                        PhotosPicker(selection: $picked, matching: .images, preferredItemEncoding: .current) {
                            Label("Chọn GIF từ thư viện ảnh", systemImage: "photo")
                        }
                        Button { choosingFile = true } label: { Label("Chọn GIF từ Tệp", systemImage: "folder") }
                        Button(role: .destructive) { Task { await store.resetGif() } } label: {
                            Label("Dùng lại GIF có sẵn", systemImage: "arrow.counterclockwise")
                        }
                    }
                    .disabled(store.busy != nil)
                }
                .scrollContentBackground(.hidden)
                .task { await store.loadGif() }
            }
            .background(Color.backdrop)
            .navigationTitle("GIF")
            .onChange(of: picked) { item in
                guard let item else { return }
                picked = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { await send(data) }
                    else { store.errorText = "Không đọc được file này." }
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.gif]) { result in
                guard case .success(let url) = result else { return }
                let allowed = url.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: url)
                if allowed { url.stopAccessingSecurityScopedResource() }
                Task {
                    if let data { await send(data) } else { store.errorText = "Không đọc được file này." }
                }
            }
        }
    }

    private func send(_ data: Data) async {
        guard data.starts(with: Data("GIF8".utf8)) else {
            store.errorText = "Đây không phải ảnh GIF. Hãy chọn file GIF."
            return
        }
        await store.addGif(data)
    }
}

struct AnimatedGif: UIViewRepresentable {
    var data: Data

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        guard context.coordinator.shown != data else { return }
        context.coordinator.shown = data
        let gif = MediaTools.frames(of: data)
        view.image = UIImage.animatedImage(with: gif.images, duration: gif.duration)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var shown: Data? }
}
