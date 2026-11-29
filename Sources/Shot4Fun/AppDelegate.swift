import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var hotKeyManager: HotKeyManager?
    private var overlayController: OverlayWindowController?
    private var toastWindow: ToastWindow?
    private var isCapturing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only app (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()

        hotKeyManager = HotKeyManager { [weak self] in
            self?.startCapture(delayMs: 0)
        }

        let captureOnStart = CommandLine.arguments.contains("--capture")
            || CommandLine.arguments.contains("-c")

        if captureOnStart {
            startCapture(delayMs: 120)
        } else {
            showToast(
                title: "Shot4Fun ativo",
                subtitle: "Use ⌘⇧S ou ⌘⇧2 (ou o ícone na barra superior) para capturar"
            )
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = createMenuBarIcon()
            button.image?.isTemplate = true
            button.toolTip = "Shot4Fun — ⌘⇧S ou ⌘⇧2 para capturar tela"
        }

        let menu = NSMenu()
        let captureItem = NSMenuItem(
            title: "Capturar tela  (⌘⇧S / ⌘⇧2)",
            action: #selector(menuCaptureClicked),
            keyEquivalent: ""
        )
        captureItem.target = self
        menu.addItem(captureItem)

        menu.addItem(.separator())

        let shortcutsItem = NSMenuItem(
            title: "Ver atalhos",
            action: #selector(menuShortcutsClicked),
            keyEquivalent: ""
        )
        shortcutsItem.target = self
        menu.addItem(shortcutsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Sair do Shot4Fun",
            action: #selector(menuQuitClicked),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    @objc private func menuCaptureClicked() {
        // Small delay so the menu closes cleanly before taking the screenshot
        startCapture(delayMs: 180)
    }

    @objc private func menuShortcutsClicked() {
        let alert = NSAlert()
        alert.messageText = "Atalhos do Shot4Fun"
        alert.informativeText = """
        • Capturar tela: ⌘⇧S ou ⌘⇧2
        • Ferramentas: 1 Lápis · 2 Seta · 3 Linha · 4 Retângulo · 5 Marca-texto · V Mover
        • Shift ao desenhar: trava ângulo (45°) ou quadrado perfeito
        • Scroll / Trackpad: ajusta espessura do traço
        • ⌘Z / ⌘⇧Z: Desfazer / Refazer
        • ⌘C ou Enter: Copiar imagem
        • ⌘S: Salvar como PNG
        • ⌘A ou clique duplo: Selecionar tela inteira
        • Esc: Cancelar
        """
        alert.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func menuQuitClicked() {
        NSApp.terminate(nil)
    }

    func startCapture(delayMs: UInt64) {
        guard !isCapturing, overlayController == nil else { return }
        isCapturing = true
        toastWindow?.orderOut(nil)

        Task { @MainActor [weak self] in
            guard let self else { return }
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            do {
                let captured = try await ScreenCapturer.captureActiveScreen()
                self.isCapturing = false
                let controller = OverlayWindowController(captured: captured) { [weak self] result in
                    guard let self else { return }
                    self.overlayController = nil
                    self.handleOverlayResult(result)
                }
                self.overlayController = controller
                controller.show()
            } catch {
                self.isCapturing = false
                self.showToast(title: "Shot4Fun — Aviso", subtitle: error.localizedDescription)
            }
        }
    }

    private func handleOverlayResult(_ result: OverlayResult) {
        switch result {
        case .cancelled:
            break
        case .copied(let width, let height):
            showToast(
                title: "Shot4Fun — Copiado!",
                subtitle: "Imagem (\(width) × \(height)) copiada (⌘V para colar)"
            )
        case .saved(let url, let width, let height):
            showToast(
                title: "Shot4Fun — Salvo!",
                subtitle: "\(url.lastPathComponent) (\(width) × \(height))"
            )
        case .error(let msg):
            showToast(title: "Shot4Fun — Erro", subtitle: msg)
        }
    }

    private func showToast(title: String, subtitle: String) {
        toastWindow?.orderOut(nil)
        let toast = ToastWindow(title: title, subtitle: subtitle)
        toastWindow = toast
        toast.showBriefly()
    }

    private func createMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Viewfinder corners
            let corners = NSBezierPath()
            corners.lineWidth = 1.6
            corners.lineCapStyle = .round
            corners.lineJoinStyle = .round

            // Top-left
            corners.move(to: NSPoint(x: 2.5, y: 12.5))
            corners.line(to: NSPoint(x: 2.5, y: 15.5))
            corners.line(to: NSPoint(x: 5.5, y: 15.5))
            // Top-right
            corners.move(to: NSPoint(x: 12.5, y: 15.5))
            corners.line(to: NSPoint(x: 15.5, y: 15.5))
            corners.line(to: NSPoint(x: 15.5, y: 12.5))
            // Bottom-right
            corners.move(to: NSPoint(x: 15.5, y: 5.5))
            corners.line(to: NSPoint(x: 15.5, y: 2.5))
            corners.line(to: NSPoint(x: 12.5, y: 2.5))
            // Bottom-left
            corners.move(to: NSPoint(x: 5.5, y: 2.5))
            corners.line(to: NSPoint(x: 2.5, y: 2.5))
            corners.line(to: NSPoint(x: 2.5, y: 5.5))
            corners.stroke()

            // Diagonal arrow inside
            let shaft = NSBezierPath()
            shaft.lineWidth = 1.8
            shaft.lineCapStyle = .round
            shaft.move(to: NSPoint(x: 5.5, y: 5.5))
            shaft.line(to: NSPoint(x: 11.5, y: 11.5))
            shaft.stroke()

            let head = NSBezierPath()
            head.move(to: NSPoint(x: 12.8, y: 12.8))
            head.line(to: NSPoint(x: 8.2, y: 12.2))
            head.line(to: NSPoint(x: 12.2, y: 8.2))
            head.close()
            head.fill()

            return true
        }
        return img
    }
}

/// Sleek self-dismissing floating toast HUD (works with zero notification entitlements).
@MainActor
private final class ToastWindow: NSPanel {
    private var dismissTask: Task<Void, Never>?

    init(title: String, subtitle: String) {
        let width: CGFloat = 330
        let height: CGFloat = 62
        let screenFrame = ScreenCapturer.activeScreen()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: screenFrame.maxX - width - 18,
            y: screenFrame.maxY - height - 18
        )

        super.init(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .transient]

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.frame = NSRect(x: 14, y: 34, width: width - 28, height: 18)

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        subLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.frame = NSRect(x: 14, y: 12, width: width - 28, height: 18)

        container.addSubview(titleLabel)
        container.addSubview(subLabel)
        contentView = container
    }

    func showBriefly(seconds: Double = 2.8) {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().alphaValue = 1
        }
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                self.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    self.orderOut(nil)
                }
            })
        }
    }
}
