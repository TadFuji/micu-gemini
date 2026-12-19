// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import MicuCore

@MainActor
final class HUDViewModel: ObservableObject {
    @Published var phase: AppPhase = .idle
}

@MainActor
final class FloatingHUDController {
    private let viewModel = HUDViewModel()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var isPanelVisible = false

    func prewarm() {
        _ = ensurePanel()
    }

    func update(phase: AppPhase) {
        hideTask?.cancel()
        hideTask = nil

        let wasRecording: Bool
        if case .recording = viewModel.phase {
            wasRecording = true
        } else {
            wasRecording = false
        }

        viewModel.phase = phase

        switch phase {
        case .idle:
            isPanelVisible = false
            panel?.orderOut(nil)
        case .recording:
            if isPanelVisible && wasRecording {
                return
            }
            showPanel()
        case .transcribing, .polishing:
            showPanel()
        case .done:
            showPanel()
            scheduleHide(afterSeconds: 1.5)
        case .error:
            showPanel()
            scheduleHide(afterSeconds: 3.5)
        }
    }

    func updateRecordingMode(_ mode: DictationMode) {
        if case .recording(let elapsed, let level, _) = viewModel.phase {
            viewModel.phase = .recording(elapsed: elapsed, level: level, mode: mode)
        }
    }

    private func scheduleHide(afterSeconds seconds: Double) {
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.isPanelVisible = false
            self?.viewModel.phase = .idle
            self?.panel?.orderOut(nil)
        }
    }

    private func showPanel() {
        let panel = ensurePanel()
        positionPanel(panel)
        panel.orderFrontRegardless()
        isPanelVisible = true
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 66),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: FloatingHUDView(viewModel: viewModel))
        hosting.frame = newPanel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 380, height: 66)
        hosting.autoresizingMask = [.width, .height]
        newPanel.contentView = hosting

        self.panel = newPanel
        return newPanel
    }

    private func positionPanel(_ panel: NSPanel) {
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.minY + 48
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

private struct FloatingHUDView: View {
    @ObservedObject var viewModel: HUDViewModel

    var body: some View {
        Group {
            switch viewModel.phase {
            case .idle:
                EmptyView()
            case .recording(let elapsed, let level, let mode):
                pillContainer {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(mode == .english ? Color.blue : Color.teal)
                            .frame(width: 10, height: 10)
                        if mode == .english {
                            Text("EN")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue, in: Capsule())
                        }
                        WaveformBars(level: level)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode == .english ? "Gemini 英訳  \(formatElapsed(elapsed))" : "録音中（Gemini） \(formatElapsed(elapsed))")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text(mode == .english ? "離すと英文で入力 / Escで中止" : "離すと入力 / Escで中止")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            case .transcribing(let mode):
                pillContainer {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        processingLabel(mode == .english ? "Gemini で文字起こし中…" : "Gemini で文字起こし中…")
                    }
                }
            case .polishing(let mode):
                pillContainer {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        processingLabel(mode == .english ? "Gemini で英文に整理しています…" : "Gemini で文章を整えています…")
                    }
                }
            case .done(let message):
                pillContainer {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(message)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(2)
                    }
                }
            case .error(let message):
                pillContainer {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func pillContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
            )
    }

    private func processingLabel(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text("Esc で中止・メニューから再処理できます")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func formatElapsed(_ elapsed: TimeInterval) -> String {
        let totalSeconds = max(0, Int(elapsed))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

private struct WaveformBars: View {
    let level: Float
    private let multipliers: [Float] = [0.45, 0.75, 1.0, 0.85, 0.65, 0.9, 0.5]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<multipliers.count, id: \.self) { index in
                let scaled = max(0.16, min(1.0, Double(level * multipliers[index])))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.85))
                    .frame(width: 3, height: CGFloat(4 + scaled * 18))
            }
        }
        .frame(height: 24)
        .animation(.linear(duration: 0.06), value: level)
    }
}
