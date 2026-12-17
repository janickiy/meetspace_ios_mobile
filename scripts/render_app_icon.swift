// Render the white and dark icons from MeetSpace-Icons.zip using the shared BrandMark.
// swiftc -parse-as-library scripts/render_app_icon.swift -o /tmp/meetspace-icon
// /tmp/meetspace-icon App/Assets.xcassets/AppIcon.appiconset/AppIcon.png \
//   App/Assets.xcassets/AppIcon.appiconset/AppIconDark.png
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

@main @MainActor struct AppIconRenderer {
    /// Сохраняет светлую и, при наличии второго пути, тёмную иконку приложения.
    static func main() throws {
        let paths = CommandLine.arguments.dropFirst()
        guard let lightPath = paths.first, paths.count <= 2 else {
            throw NSError(domain: "AppIconRenderer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Supply a light PNG path and optionally a dark PNG path"])
        }
        let markURL = URL(fileURLWithPath: "Packages/MeetSpaceKit/Sources/DesignSystem/Resources/BrandAssets.xcassets/BrandMark.imageset/BrandMark.svg")
        guard let mark = NSImage(contentsOf: markURL) else {
            throw NSError(domain: "AppIconRenderer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Run the renderer from the repository root so it can load BrandMark.svg"])
        }
        try render(mark, to: lightPath, colors: [.white, Color(red: 243 / 255, green: 246 / 255, blue: 1)])
        if let darkPath = paths.dropFirst().first {
            try render(mark, to: darkPath, colors: [
                Color(red: 21 / 255, green: 35 / 255, blue: 63 / 255),
                Color(red: 7 / 255, green: 12 / 255, blue: 34 / 255)
            ])
        }
    }

    private static func render(_ mark: NSImage, to path: String, colors: [Color]) throws {
        let output = URL(fileURLWithPath: path)
        // The SVG centers a 200 × 210 mark at 0.836 scale on a 256-point tile.
        // BrandMark's canvas includes ten points of padding on each side.
        let scale = 0.836 * 4.0
        let background = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        let renderer = ImageRenderer(content: Image(nsImage: mark)
            .resizable()
            .scaledToFit()
            .frame(width: 220 * scale, height: 230 * scale)
            .frame(width: 1024, height: 1024)
            .background(background))
        renderer.scale = 1
        guard let image = renderer.cgImage,
              let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                  bytesPerRow: 4096, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw NSError(domain: "AppIconRenderer", code: 2)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let opaque = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "AppIconRenderer", code: 3)
        }
        CGImageDestinationAddImage(destination, opaque, nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "AppIconRenderer", code: 4) }
        print("PASS: opaque 1024×1024 sRGB \(output.lastPathComponent)")
    }
}
