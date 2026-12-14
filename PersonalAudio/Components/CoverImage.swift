import SwiftUI
import CoreImage
import UIKit

/// Square cover art loaded through the authenticated image loader.
struct CoverImage: View {
    let itemId: String
    var width: Int = 400
    var cornerRadius: CGFloat = 8
    var onLoad: ((UIImage) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Image(systemName: "book.closed.fill")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .task(id: itemId) {
                if let cached = model.images.cachedCover(itemId: itemId, width: width) {
                    image = cached
                    onLoad?(cached)
                    return
                }
                image = nil
                let loaded = await model.images.cover(itemId: itemId, width: width)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    image = loaded
                }
                if let loaded { onLoad?(loaded) }
            }
            .accessibilityHidden(true)
    }
}

/// Circular author photo.
struct AuthorImage: View {
    let authorId: String
    var hasImage: Bool = true
    var width: Int = 300

    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        Circle()
            .fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.fill")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(Circle())
            .task(id: authorId) {
                guard hasImage else { return }
                image = await model.images.authorImage(authorId: authorId, width: width)
            }
            .accessibilityHidden(true)
    }
}

/// Average colour of a cover, used to tint the Now Playing and detail backgrounds.
enum CoverColors {
    static func average(of image: UIImage) async -> UIColor? {
        await Task.detached(priority: .utility) { () -> UIColor? in
            guard let cgImage = image.cgImage else { return nil }
            let ciImage = CIImage(cgImage: cgImage)
            guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: ciImage,
                kCIInputExtentKey: CIVector(cgRect: ciImage.extent),
            ]), let output = filter.outputImage else { return nil }
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CIContext(options: [.workingColorSpace: NSNull()])
            context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        }.value
    }
}
