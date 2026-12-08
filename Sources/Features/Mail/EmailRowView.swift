import SwiftUI

struct EmailRowView: View {
    let email: EmailSummary
    var threadCount: Int = 1
    var isEditMode: Bool = false
    var isSelected: Bool = false

    private var avatarSeed: String {
        email.from?.first?.email ?? email.displaySender
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isEditMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AetherTheme.indigo : .secondary)
                    .frame(width: 26, height: 42)
                    .transition(.scale.combined(with: .opacity))
            }

            ZStack(alignment: .topTrailing) {
                Circle()
                    .fill(AetherTheme.avatarGradient(for: avatarSeed))
                    .frame(width: 44, height: 44)
                    .opacity(email.isUnread ? 1.0 : 0.78)
                    .overlay(
                        Text(email.senderInitials)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                    )

                if email.isUnread {
                    Circle()
                        .fill(AetherTheme.cyan)
                        .frame(width: 11, height: 11)
                        .overlay(
                            Circle().stroke(AetherTheme.background, lineWidth: 2)
                        )
                        .offset(x: 2, y: -2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(spacing: 6) {
                        if email.isDraft {
                            Text("草稿")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.2))
                                .foregroundStyle(.orange)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }

                        Text(email.displaySender)
                            .font(.subheadline.weight(email.isUnread ? .bold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 4) {
                        if threadCount > 1 {
                            Text("\(threadCount)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AetherTheme.elevatedSurface)
                                .foregroundStyle(.secondary)
                                .clipShape(Capsule())
                        }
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
        .contentShape(Rectangle())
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
