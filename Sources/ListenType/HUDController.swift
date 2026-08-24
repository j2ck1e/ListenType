import AppKit

/// Small non-activating status HUD showing the current pipeline state.
final class HUDController {
    enum Phase {
        case recording
        case processing
        case done
        case error(String)
        case hint(String)

        var label: String {
            switch self {
            case .recording: return "●  Идёт запись… (⌥ отпустить)"
            case .processing: return "⏳  Распознаю…"
            case .done: return "✓  Готово"
            case .error(let msg): return "✕  \(msg)"
            case .hint(let msg): return msg
            }
        }

        var color: NSColor {
            switch self {
            case .recording: return .systemRed
            case .processing: return .systemOrange
            case .done: return .systemGreen
            case .error: return .systemRed
            case .hint: return .secondaryLabelColor
            }
        }
    }

    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?

    func show(_ phase: Phase, autoHideAfter seconds: TimeInterval? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hideWorkItem?.cancel()
            let panel = self.ensurePanel()
            self.label?.stringValue = phase.label
            self.label?.textColor = phase.color
            self.reposition(panel)
            panel.alphaValue = 1
            panel.orderFrontRegardless()

            if let seconds {
                let work = DispatchWorkItem { [weak self] in self?.hide() }
                self.hideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
            }
        }
    }

    func hide() {
        DispatchQueue.main.async { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let visual = NSVisualEffectView()
        visual.material = .hudWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14

        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        visual.addSubview(label)

        panel.contentView = visual
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: visual.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: visual.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: visual.leadingAnchor, constant: 16),
            visual.trailingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 16),
        ])

        self.panel = panel
        self.label = label
        return panel
    }

    private func reposition(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = panel.frame
        let x = screen.frame.midX - frame.width / 2
        let y = screen.visibleFrame.maxY - 80
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
