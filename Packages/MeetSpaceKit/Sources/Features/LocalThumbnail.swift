import SwiftUI
import ImageIO

/// Загруженные вложения получают новый локальный URL при каждой загрузке.
struct ThumbnailRequest: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case photo(Data)
        case file(URL)
    }

    let source: Source
    let maxPixelSize: Int
}

/// Кэш принадлежит одной ячейке. Данные аккаунта не попадают в общий кэш.
struct DecodedThumbnail: Sendable {
    let request: ThumbnailRequest
    let image: CGImage

    /// Скрывает предыдущую фотографию сразу при замене источника или размера.
    /// - Parameter request: Актуальный запрос представления.
    func image(for request: ThumbnailRequest) -> CGImage? {
        self.request == request ? image : nil
    }
}

/// Последовательно декодирует локальные миниатюры вне главного актора.
actor ThumbnailDecoder {
    static let shared = ThumbnailDecoder()

    /// Декодирует первый кадр с учётом ориентации без загрузки полноразмерного растра в интерфейс.
    /// - Parameter request: Байты фотографии или URL локального файла и предел размера миниатюры.
    func decode(_ request: ThumbnailRequest) -> DecodedThumbnail? {
        guard !Task.isCancelled, request.maxPixelSize > 0 else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source: CGImageSource?
        switch request.source {
        case .photo(let data):
            source = CGImageSourceCreateWithData(data as CFData, options)
        case .file(let url):
            guard url.isFileURL else { return nil }
            source = CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let source, !Task.isCancelled,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: request.maxPixelSize
              ] as CFDictionary) else { return nil }
        return DecodedThumbnail(request: request, image: image)
    }
}

struct LocalThumbnail<Placeholder: View>: View {
    let request: ThumbnailRequest
    var mode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: DecodedThumbnail?

    var body: some View {
        Group {
            if let image = loaded?.image(for: request) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: mode)
            } else {
                placeholder()
            }
        }.task(id: request) {
            guard loaded?.image(for: request) == nil else { return }
            loaded = nil
            let result = await ThumbnailDecoder.shared.decode(request)
            guard !Task.isCancelled else { return }
            loaded = result
        }
    }
}
