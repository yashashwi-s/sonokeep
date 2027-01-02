import SonoKeepCore
import SwiftUI

/// What the app says for a few seconds. One line where it fits. Longer ones get a second line below, so that nothing is
/// squeezed beside the title or cut off. It waits while the pointer is on it and goes away with a click.
struct MessageBar: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.openSettings) private var openSettings
    let toast: ToastNotification

    @Environment(\.skTextSize) private var textSize
    private var detail: String? { toast.detail.flatMap { $0.isEmpty ? nil : $0 } }
    private var actionTitle: String? {
        toast.actionTitle ?? (toast.detail == ToastNotification.turnOnTagWriting ? String(localized: "Settings") : nil)
    }
    private var symbol: String? { toast.symbol ?? (toast.isError ? "exclamationmark.triangle" : nil) }

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(toast.isError ? palette.criticalTextColor : palette.secondaryInk)
                    .accessibilityHidden(true)
            }
            if detail?.contains("\n") == true {
                twoLines
            } else {
                ViewThatFits(in: .horizontal) {
                    oneLine
                    twoLines
                }
            }
            if let actionTitle {
                Button(actionTitle, action: act)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, actionTitle == nil ? 14 : 8)
        .padding(.vertical, 8)
        .background { shape.fill(palette.surface).shadow(color: .black.opacity(0.16), radius: 8, y: 2) }
        .overlay(shape.stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)))
        .contentShape(shape)
        .onTapGesture { appState.dismissToast() }
        .onHover { appState.holdToast($0) }
        .frame(maxWidth: 520)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(detail.map { "\(toast.title). \($0)" } ?? toast.title)
        .accessibilityAction(named: Text(actionTitle ?? String(localized: "Dismiss"))) {
            if actionTitle == nil { appState.dismissToast() } else { act() }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous) }

    private var oneLine: some View {
        HStack(spacing: 8) {
            title
            if let detail { words(detail) }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private var twoLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            title.lineLimit(2)
            if let detail { words(detail).lineLimit(5) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: some View {
        Text(toast.title)
            .font(SKTokens.bodyFont(textSize, weight: .medium))
            .foregroundStyle(palette.ink)
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(SKTokens.bodyFont(textSize))
            .foregroundStyle(palette.secondaryInk)
    }

    private func act() {
        if toast.actionTitle == nil {
            appState.dismissToast()
            openSettings()
        } else {
            appState.triggerToastAction()
        }
    }
}
