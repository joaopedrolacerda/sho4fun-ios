import AppKit
import CoreGraphics
import UniformTypeIdentifiers

enum ExportError: LocalizedError {
    case emptySelection
    case renderFailed
    case pngEncodingFailed

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "Área selecionada está vazia."
        case .renderFailed:
            return "Falha ao renderizar a captura recortada."
        case .pngEncodingFailed:
            return "Falha ao codificar a imagem PNG."
        }
    }
}

enum ScreenshotExporter {
    /// Renders the selected rect (in flipped AppKit view points) at full Retina resolution with annotations.
    static func renderCroppedImage(
        captured: CapturedScreen,
        selection: CGRect,
        annotations: [Annotation]
    ) throws -> (cgImage: CGImage, pixelWidth: Int, pixelHeight: Int) {
        let clamped = selection.intersection(CGRect(origin: .zero, size: captured.pointSize))
        guard clamped.width >= 2, clamped.height >= 2 else {
            throw ExportError.emptySelection
        }

        let scaleX = CGFloat(captured.cgImage.width) / captured.pointSize.width
        let scaleY = CGFloat(captured.cgImage.height) / captured.pointSize.height

        let cropPixelRect = CGRect(
            x: (clamped.minX * scaleX).rounded(),
            y: (clamped.minY * scaleY).rounded(),
            width: max(1, (clamped.width * scaleX).rounded()),
            height: max(1, (clamped.height * scaleY).rounded())
        )

        guard let cropped = captured.cgImage.cropping(to: cropPixelRect) else {
            throw ExportError.renderFailed
        }

        let pixelW = cropped.width
        let pixelH = cropped.height

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ExportError.renderFailed
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Draw cropped desktop background
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        // Map flipped point coordinates -> Retina bottom-left CGContext coordinates
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scaleX, y: -scaleY)
        ctx.translateBy(x: -clamped.minX, y: -clamped.minY)
        for ann in annotations {
            AnnotationRenderer.draw(ann, in: ctx)
        }
        ctx.restoreGState()

        guard let finalImage = ctx.makeImage() else {
            throw ExportError.renderFailed
        }

        return (finalImage, pixelW, pixelH)
    }

    static func pngData(from cgImage: CGImage) throws -> Data {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw ExportError.pngEncodingFailed
        }
        return data
    }

    @MainActor
    static func copyToClipboard(cgImage: CGImage, pointSize: CGSize) throws {
        let png = try pngData(from: cgImage)
        let nsImage = NSImage(cgImage: cgImage, size: pointSize)

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        if let tiff = nsImage.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
    }

    @MainActor
    static func saveWithPanel(cgImage: CGImage) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "Salvar captura — Shot4Fun"
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let data = try pngData(from: cgImage)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "Shot4Fun_\(formatter.string(from: Date())).png"
    }
}
