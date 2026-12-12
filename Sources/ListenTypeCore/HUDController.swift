import AppKit

/// Small non-activating status HUD showing the current pipeline state and live input level.
final class HUDController {
    enum Phase {
        case recording(hint: String)
        case processing
        case done
        case error(String)
        case hint(String)

        var label: String {
            switch self {
            case .recording(let hint): return "●  Идёт запись… (\(hint))"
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

        var showsLevel: Bool {
            if case .recording = self { return true }
            return false
        }
    }

    private var panel: NSPanel?
    private var label: NSTextField?
    private var levelTrack: NSView?
    private var levelFill: NSView?
    private var levelWidthConstraint: NSLayoutConstraint?
    private var hideWorkItem: DispatchWorkItem?
    private var smoothedLevel: Float = 0

    private let maxLevelWidth: CGFloat = 280

    func show(_ phase: Phase, autoHideAfter seconds: TimeInterval? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hideWorkItem?.cancel()
            let panel = self.ensurePanel()
            self.label?.stringValue = phase.label
            self.label?.textColor = phase.color
            self.levelTrack?.isHidden = !phase.showsLevel
            if !phase.showsLevel {
                self.smoothedLevel = 0
                self.levelWidthConstraint?.constant = 0
            }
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

    func updateLevel(_ level: Float) {
        let clamped = min(1, max(0, level))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.levelTrack?.isHidden == false else { return }
            self.smoothedLevel = self.smoothedLevel * 0.55 + clamped * 0.45
            let targetWidth = max(4, CGFloat(self.smoothedLevel) * self.maxLevelWidth)
            self.levelWidthConstraint?.constant = targetWidth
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
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 52),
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
        label.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        visual.addSubview(label)

        let track = NSView()
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        track.layer?.cornerRadius = 2
        track.translatesAutoresizingMaskIntoConstraints = false
        track.isHidden = true
        visual.addSubview(track)

        let fill = NSView()
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor.systemRed.cgColor
        fill.layer?.cornerRadius = 2
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        let widthConstraint = fill.widthAnchor.constraint(equalToConstant: 0)

        panel.contentView = visual
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: visual.centerXAnchor),
            label.topAnchor.constraint(equalTo: visual.topAnchor, constant: 12),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: visual.leadingAnchor, constant: 16),
            visual.trailingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 16),

            track.centerXAnchor.constraint(equalTo: visual.centerXAnchor),
            track.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -8),
            track.widthAnchor.constraint(equalToConstant: maxLevelWidth),
            track.heightAnchor.constraint(equalToConstant: 4),

            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            widthConstraint,
        ])

        self.panel = panel
        self.label = label
        self.levelTrack = track
        self.levelFill = fill
        self.levelWidthConstraint = widthConstraint
        return panel
    }

    private func reposition(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = panel.frame
        let x = screen.frame.midX - frame.width / 2
        let y = screen.visibleFrame.maxY - 84
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
