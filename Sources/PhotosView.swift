import PhotosUI
import SwiftUI

struct PhotosView: View {
    @EnvironmentObject private var store: DisplayStore
    @State private var picked: PhotosPickerItem?
    @State private var toDelete: Int?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]
    private let intervals = [5, 10, 30, 60, 300, 900]

    var body: some View {
        NavigationStack {
            ConnectedOnly {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let gallery = store.gallery {
                            slideshow(gallery)
                            Text("\(gallery.images.count)/\(gallery.max) ảnh. Chạm để hiện lên mạch, giữ để xóa.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(gallery.images, id: \.self) { index in
                                    photo(index, shown: index == gallery.shownIndex)
                                }
                            }
                        }
                    }
                    .padding()
                }
                .refreshable { await store.refresh() }
            }
            .background(Color.backdrop)
            .navigationTitle("Ảnh nền")
            .toolbar {
                PhotosPicker(selection: $picked, matching: .images) { Label("Thêm ảnh", systemImage: "plus") }
                    .disabled(store.connection != .connected || store.busy != nil)
            }
            .onChange(of: picked) { item in
                guard let item else { return }
                picked = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                        store.errorText = "Không đọc được ảnh này."
                        return
                    }
                    await store.addPhoto(image)
                }
            }
            .confirmationDialog("Xóa ảnh này khỏi mạch?", isPresented: Binding(
                get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }
            ), titleVisibility: .visible) {
                Button("Xóa ảnh", role: .destructive) {
                    if let index = toDelete { Task { await store.deletePhoto(index) } }
                }
            }
        }
    }

    private func slideshow(_ gallery: Gallery) -> some View {
        VStack(spacing: 12) {
            Toggle("Tự chuyển ảnh", isOn: Binding(
                get: { gallery.slideshowEnabled },
                set: { on in Task { await store.setSlideshow(enabled: on, seconds: gallery.interval / 1000) } }
            ))
            if gallery.slideshowEnabled {
                Picker("Đổi ảnh sau", selection: Binding(
                    get: { gallery.interval / 1000 },
                    set: { seconds in Task { await store.setSlideshow(enabled: true, seconds: seconds) } }
                )) {
                    ForEach(Array(Set(intervals + [gallery.interval / 1000])).sorted(), id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) giây" : "\(seconds / 60) phút").tag(seconds)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func photo(_ index: Int, shown: Bool) -> some View {
        Button { Task { await store.showPhoto(index) } } label: {
            ZStack {
                Color.panel
                if let image = store.thumbnails[index] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(shown ? Color.accentCyan : .clear, lineWidth: 3))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) { toDelete = index } label: { Label("Xóa", systemImage: "trash") }
        }
        .accessibilityLabel("Ảnh \(index + 1)" + (shown ? ", đang hiện trên mạch" : ""))
    }
}
