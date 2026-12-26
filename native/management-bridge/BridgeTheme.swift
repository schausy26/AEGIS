import SwiftUI

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

enum BridgeTheme {
    static let background = Color(hex: 0x0D1118)
    static let sidebar = Color(hex: 0x111720)
    static let panel = Color(hex: 0x151C26)
    static let panelRaised = Color(hex: 0x1B2431)
    static let panelDeep = Color(hex: 0x111822)
    static let border = Color(hex: 0x2A3545)
    static let borderStrong = Color(hex: 0x304B6E)
    static let accent = Color(hex: 0x5EACFF)
    static let accentSoft = Color(hex: 0x8FC7FF)
    static let text = Color(hex: 0xE2EAF4)
    static let secondary = Color(hex: 0x9BAEC6)
    static let muted = Color(hex: 0x7F91A8)
    static let success = Color(hex: 0x80C8B0)
    static let warning = Color(hex: 0xDCC69E)
    static let danger = Color(hex: 0xFF8585)

    static func color(for category: BridgeCategory) -> Color {
        switch category {
        case .ok: return success
        case .approvalRequired, .staleHeartbeat, .deadlineExceeded, .serviceUnavailable,
             .listenerUnavailable, .stateUnavailable, .notReady, .overloaded, .expiredRequest,
             .replayRefused:
            return warning
        default:
            return danger
        }
    }

    static func color(for phase: ConnectionPhase) -> Color {
        switch phase {
        case .connected: return success
        case .stale, .connecting: return warning
        case .unavailable: return danger
        }
    }
}

struct PanelBox<Content: View>: View {
    let eyebrow: String?
    let title: String
    let trailing: String?
    let content: Content

    init(
        _ title: String,
        eyebrow: String? = nil,
        trailing: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if let eyebrow {
                        Text(eyebrow.uppercased())
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .tracking(1.1)
                            .foregroundColor(BridgeTheme.muted)
                    }
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(BridgeTheme.text)
                }
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(BridgeTheme.accentSoft)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(BridgeTheme.panelRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(BridgeTheme.border, lineWidth: 1))
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BridgeTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(BridgeTheme.border, lineWidth: 1))
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.5)
                .foregroundColor(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(color.opacity(0.32), lineWidth: 1))
    }
}

struct BridgeActionButton: View {
    let title: String
    var icon: String?
    var prominent: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                }
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(disabled ? BridgeTheme.muted : (prominent ? BridgeTheme.accentSoft : BridgeTheme.text))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(disabled ? BridgeTheme.panelDeep : (prominent ? BridgeTheme.accent.opacity(0.15) : BridgeTheme.panelRaised))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(prominent && !disabled ? BridgeTheme.borderStrong : BridgeTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.7 : 1)
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let detail: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(1.0)
                    .foregroundColor(BridgeTheme.muted)
                Spacer()
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(color)
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(detail)
                .font(.system(size: 10))
                .foregroundColor(BridgeTheme.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(BridgeTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(BridgeTheme.border, lineWidth: 1))
    }
}

struct FactRow: View {
    let label: String
    let value: String
    var color: Color = BridgeTheme.text
    var mono: Bool = false
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(BridgeTheme.muted)
                    .frame(width: 176, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value)
                        .font(.system(size: 11, weight: .medium, design: mono ? .monospaced : .default))
                        .foregroundColor(color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundColor(BridgeTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            Rectangle()
                .fill(BridgeTheme.border.opacity(0.65))
                .frame(height: 1)
                .padding(.top, 4)
        }
        .padding(.vertical, 4)
    }
}

struct NoticeBox: View {
    let title: String
    let message: String
    let color: Color
    var icon: String = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(color)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(color)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(BridgeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .background(color.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.32), lineWidth: 1))
    }
}

struct DiagnosticCard: View {
    let operation: BridgeOperation
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(enabled ? BridgeTheme.accent : BridgeTheme.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(operation.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(BridgeTheme.text)
                    Text(operation.detail)
                        .font(.system(size: 10))
                        .foregroundColor(BridgeTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack {
                Text(operation.rawValue)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BridgeTheme.muted)
                Spacer()
                BridgeActionButton(title: "Run", icon: "play.fill", prominent: true, disabled: !enabled, action: action)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
        .background(BridgeTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(BridgeTheme.border, lineWidth: 1))
    }

    private var iconName: String {
        switch operation {
        case .verifyIdentity: return "person.badge.shield.checkmark"
        case .selfTest: return "checkmark.shield"
        case .verifySignatures: return "signature"
        case .inspectListeners: return "waveform.path.ecg"
        case .checkReadiness: return "list.bullet.clipboard"
        case .diagnosticSummary: return "doc.text.magnifyingglass"
        default: return "terminal"
        }
    }
}
