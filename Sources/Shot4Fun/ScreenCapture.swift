import AppKit
import CoreGraphics
import ScreenCaptureKit

struct CapturedScreen {
    let screen: NSScreen
    let cgImage: CGImage
    let scale: CGFloat
    /// Screen size in AppKit points
    var pointSize: CGSize { screen.frame.size }
}

enum ScreenCaptureError: LocalizedError {
    case noScreen
    case permissionDenied
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .noScreen:
            return "Nenhuma tela encontrada para captura."
        case .permissionDenied:
            return "Permissão de Gravação de Tela necessária. Habilite o Shot4Fun em Ajustes do Sistema → Privacidade e Segurança → Gravação de Tela."
        case .captureFailed(let reason):
            return "Falha ao capturar a tela: \(reason)"
        }
    }
}

enum ScreenCapturer {
    static func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }

    @MainActor
    static func captureActiveScreen() async throws -> CapturedScreen {
        guard let screen = activeScreen() else {
            throw ScreenCaptureError.noScreen
        }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            throw ScreenCaptureError.permissionDenied
        }

        let cgImage: CGImage
        if #available(macOS 14.0, *) {
            cgImage = try await captureWithScreenCaptureKit(screen: screen)
        } else {
            cgImage = try captureWithCLI(screen: screen)
        }

        return CapturedScreen(
            screen: screen,
            cgImage: cgImage,
            scale: screen.backingScaleFactor
        )
    }

    @available(macOS 14.0, *)
    private static func captureWithScreenCaptureKit(screen: NSScreen) async throws -> CGImage {
        let targetID = displayID(for: screen)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == targetID })
            ?? content.displays.first
        else {
            throw ScreenCaptureError.noScreen
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        config.captureResolution = .best

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Fallback for macOS 13 without calling SDK-removed CGWindowListCreateImage.
    @MainActor
    private static func captureWithCLI(screen: NSScreen) throws -> CGImage {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shot4fun_cap_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let displayIndex = (NSScreen.screens.firstIndex(of: screen) ?? 0) + 1
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-t", "png", "-D", "\(displayIndex)", tmpURL.path]

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              let image = NSImage(contentsOf: tmpURL),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            throw ScreenCaptureError.captureFailed("screencapture retornou status \(process.terminationStatus)")
        }
        return cgImage
    }
}
