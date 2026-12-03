import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MeetSpaceFeatures

/// Создаёт локальный JPEG с ориентацией камеры без файлов пользователя и сетевых запросов.
private func thumbnailJPEG() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

/// Повторное построение аватара использует прежний растр только при совпадении фотографии и размера.
@Test @MainActor func profileThumbnailReusesRasterAndInvalidatesOnPhotoOrSizeChange() async throws {
    let data = try thumbnailJPEG()
    let request = ThumbnailRequest(source: .photo(data), maxPixelSize: 288)
    let decoded = await ThumbnailDecoder.shared.decode(request)
    let thumbnail = try #require(decoded)
    #expect(thumbnail.image.width == 144 && thumbnail.image.height == 288)
    for _ in 0..<120 {
        let current = ThumbnailRequest(source: .photo(data), maxPixelSize: 288)
        #expect(thumbnail.image(for: current) === thumbnail.image)
    }
    #expect(thumbnail.image(for: .init(source: .photo(data), maxPixelSize: 128)) == nil)
    var replacement = data
    replacement[replacement.count - 1] ^= 1
    #expect(thumbnail.image(for: .init(source: .photo(replacement), maxPixelSize: 288)) == nil)
    let invalid = await ThumbnailDecoder.shared.decode(.init(source: .photo(Data()), maxPixelSize: 288))
    #expect(invalid == nil)
}

/// Проверяет размер локальной миниатюры, смену скачанного файла и отказ от удалённых адресов.
@Test func chatThumbnailDownsamplesLocalFileAndRejectsStaleURL() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
    try thumbnailJPEG().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let request = ThumbnailRequest(source: .file(file), maxPixelSize: 768)
    let decoded = await ThumbnailDecoder.shared.decode(request)
    let thumbnail = try #require(decoded)
    #expect(thumbnail.image.width == 384 && thumbnail.image.height == 768)
    #expect(thumbnail.image(for: .init(source: .file(file.appendingPathExtension("new")), maxPixelSize: 768)) == nil)
    let remote = try #require(URL(string: "https://example.invalid/avatar.jpg"))
    let rejected = await ThumbnailDecoder.shared.decode(.init(source: .file(remote), maxPixelSize: 768))
    #expect(rejected == nil)
}
