import SwiftUI
import MeetSpaceDesignSystem

struct InstallerDiagnosticNotice: View {
    let text: String
    let danger: Bool

    var body: some View {
        let color = danger ? MSTheme.danger : MSTheme.muted
        let shape = RoundedRectangle(cornerRadius: 14)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: danger ? "exclamationmark.shield" : "info.circle")
                .font(MSTheme.font(18))
                .accessibilityHidden(true)
            Text(text)
                .font(MSTheme.font(14, relativeTo: .callout))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(danger ? MSTheme.danger.opacity(0.08) : MSTheme.surfaceSecondary, in: shape)
        .overlay { shape.strokeBorder(danger ? color.opacity(0.24) : MSTheme.line) }
    }
}

struct InstallerDiagnosticList: View {
    let rows: [InstallerDiagnosticRow]
    let wide: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: wide ? 20 : 18)
        VStack(alignment: .leading, spacing: 14) {
            Text("Проверка сервера")
                .font(MSTheme.font(18, weight: .semibold, relativeTo: .headline))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle().fill(MSTheme.line).frame(height: 1).accessibilityHidden(true)
                    }
                    InstallerDiagnosticItem(row: row, wide: wide)
                        .padding(.top, row.id == rows.first?.id ? 0 : 16)
                        .padding(.bottom, row.id == rows.last?.id ? 0 : 16)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(wide ? 24 : 20)
        .background(MSTheme.surface, in: shape)
        .overlay { shape.strokeBorder(MSTheme.line) }
    }
}

private struct InstallerDiagnosticItem: View {
    let row: InstallerDiagnosticRow
    let wide: Bool
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.status == .pass ? "checkmark.circle" : "info.circle")
                .font(MSTheme.font(19))
                .foregroundStyle(MSTheme.muted)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).font(MSTheme.font(15, weight: .semibold))
                Text(row.detail)
                    .font(MSTheme.font(14, relativeTo: .callout))
                    .foregroundStyle(MSTheme.muted)
                if !wide {
                    badge.padding(.top, 5)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide {
                badge.frame(maxWidth: 150, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("installer.diagnostic.\(row.id)")
    }

    private var badge: some View {
        Text(row.status.label)
            .font(MSTheme.font(13, weight: .medium, relativeTo: .callout))
            .multilineTextAlignment(wide ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .foregroundStyle(row.status.colors.foreground)
            .background(row.status.colors.background, in: RoundedRectangle(cornerRadius: 7))
    }
}

private extension InstallerDiagnosticRow.Status {
    var label: String {
        switch self {
        case .pass: "PASS · пройдено"
        case .warning: "WARN · внимание"
        case .blocked: "BLOCKED · препятствие"
        case .unknown: "UNKNOWN · неизвестно"
        }
    }

    var colors: (foreground: Color, background: Color) {
        switch self {
        case .pass: (MSTheme.success, MSTheme.adaptive(0xedf8f3, 0x273b35))
        case .warning: (MSTheme.adaptive(0x90651b, 0xe8c27b), MSTheme.adaptive(0xfff7e6, 0x3a3227))
        case .blocked: (MSTheme.danger, MSTheme.adaptive(0xfff0f2, 0x422b35))
        case .unknown: (MSTheme.muted, MSTheme.surfaceSecondary)
        }
    }
}
