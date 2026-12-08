import SwiftUI

struct EmailRowView: View {
    let email: EmailSummary

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Circle()
                    .fill(email.isUnread ? AnyShapeStyle(AetherTheme.brandGradient) : AnyShapeStyle(AetherTheme.elevatedSurface))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Text(email.senderInitials)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(email.isUnread ? Color.white : Color.secondary)
                    )

                if email.isUnread {
                    Circle()
                        .fill(AetherTheme.cyan)
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle().stroke(AetherTheme.background, lineWidth: 2)
                        )
                        .offset(x: 2, y: -2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(email.displaySender)
                        .font(.subheadline.weight(email.isUnread ? .bold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    HStack(spacing: 4) {
                        if email.hasAttachment == true {
                            Image(systemName: "paperclip")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if email.isFlagged {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                        }
                        Text(Self.formatRelativeDate(email.receivedDate))
                            .font(.caption)
                            .foregroundStyle(email.isUnread ? AetherTheme.cyan : .secondary)
                    }
                }

                Text(email.displaySubject)
                    .font(.subheadline.weight(email.isUnread ? .semibold : .regular))
                    .foregroundStyle(email.isUnread ? .primary : .secondary)
                    .lineLimit(1)

                if let preview = email.preview, !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(preview.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private static func formatRelativeDate(_ date: Date) -> String {
        guard date != .distantPast else { return "" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "昨天"
        }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
