// SPDX-License-Identifier: MIT

import AppKit
import MicuCore

@MainActor
enum MenuBarIcon {
    static func image(for phase: AppPhase) -> NSImage {
        let symbol: String
        let description: String
        switch phase {
        case .recording:
            symbol = "waveform.circle.fill"
            description = "micu Gemini、録音中"
        case .transcribing, .polishing:
            symbol = "sparkles"
            description = "micu Gemini、処理中"
        case .idle, .done, .error:
            return voiceM
        }
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description) else {
            return voiceM
        }
        image.isTemplate = true
        return image
    }

    // Draw in points so AppKit can render the same mark on standard and Retina displays.
    private static let voiceM: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            context.setLineWidth(2.15)
            context.move(to: CGPoint(x: 4.5, y: 12.5))
            context.addLine(to: CGPoint(x: 4.5, y: 7.25))
            context.addCurve(to: CGPoint(x: 10, y: 7.25),
                             control1: CGPoint(x: 4.5, y: 3.25), control2: CGPoint(x: 10, y: 3.25))
            context.addLine(to: CGPoint(x: 10, y: 14.1))
            context.move(to: CGPoint(x: 10, y: 7.25))
            context.addCurve(to: CGPoint(x: 15.5, y: 7.25),
                             control1: CGPoint(x: 10, y: 3.25), control2: CGPoint(x: 15.5, y: 3.25))
            context.addLine(to: CGPoint(x: 15.5, y: 12.5))
            context.strokePath()

            context.setLineWidth(1.75)
            context.move(to: CGPoint(x: 1.15, y: 8.2))
            context.addLine(to: CGPoint(x: 1.15, y: 10.35))
            context.move(to: CGPoint(x: 18.85, y: 7.3))
            context.addLine(to: CGPoint(x: 18.85, y: 11.25))
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "micu Gemini"
        return image
    }()
}
