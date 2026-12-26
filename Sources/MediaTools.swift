import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Chuẩn bị ảnh và GIF đúng cỡ mạch hiển thị được.
enum MediaTools {
    static let screenSize = CGSize(width: 240, height: 240)
    static let gifSide = 50          // mạch hiện GIF tối đa 50 điểm mỗi cạnh
    static let gifFrames = 24

    /// Cắt giữa thành hình vuông 240x240 rồi nén JPEG dưới 48 KB.
    static func screenJPEG(from image: UIImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: screenSize, format: format).image { _ in
            let ratio = max(screenSize.width / image.size.width, screenSize.height / image.size.height)
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            image.draw(in: CGRect(x: (screenSize.width - size.width) / 2,
                                  y: (screenSize.height - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        for quality in [0.9, 0.8, 0.65, 0.5] {
            if let data = square.jpegData(compressionQuality: quality), data.count <= 48 * 1024 { return data }
        }
        return nil
    }

    /// Thu nhỏ GIF và bớt khung hình để vừa bộ nhớ của mạch.
    static func screenGIF(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let step = max(1, Int((Double(count) / Double(gifFrames)).rounded(.up)))
        let frames = Array(stride(from: 0, to: count, by: step))

        let output = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, frames.count, nil)
        else { return nil }
        CGImageDestinationSetProperties(target, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for index in frames {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: gifSide
            ] as CFDictionary) else { return nil }
            let delay = min(frameDelay(source, index) * Double(step), 1)
            CGImageDestinationAddImage(target, frame, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(target), output.length <= DisplayAPI.maxFileSize else { return nil }
        return output as Data
    }

    static func frames(of data: Data) -> (images: [UIImage], duration: Double) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return ([], 0) }
        var images: [UIImage] = []
        var duration = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            images.append(UIImage(cgImage: frame))
            duration += frameDelay(source, index)
        }
        return (images, duration)
    }

    private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = all?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
        return delay > 0.01 ? delay : 0.1
    }
}
