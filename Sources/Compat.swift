import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Các phần thay cho API chỉ có từ iOS 16, để app chạy được trên iOS 15 (iPhone 6s, 7).

/// Khung điều hướng một cột.
struct Screen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        NavigationView { content }.navigationViewStyle(.stack)
    }
}

/// Dòng có nhãn bên trái và giá trị bên phải.
struct ValueRow: View {
    var title: String
    var value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Bỏ nền xám của Form và List. Trên iOS 15, nền được bỏ bằng `clearListBackground()` lúc mở app.
    @ViewBuilder
    func hidesListBackground() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

@MainActor
func clearListBackground() {
    if #unavailable(iOS 16.0) {
        UITableView.appearance().backgroundColor = .clear
    }
}

/// Chọn một ảnh từ thư viện và trả về dữ liệu gốc (nil nếu không đọc được). Không gọi lại khi người dùng hủy.
struct LibraryPicker: UIViewControllerRepresentable {
    var onPick: @MainActor (Data?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current   // giữ nguyên GIF động
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var parent: LibraryPicker

        init(parent: LibraryPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            guard let provider = results.first?.itemProvider else { return }
            let onPick = parent.onPick
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                Task { @MainActor in onPick(data) }
            }
        }
    }
}
