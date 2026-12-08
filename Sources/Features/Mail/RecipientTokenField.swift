import SwiftUI

struct TokenFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct RecipientTokenField: View {
    let label: String
    @Binding var recipients: [String]
    @Binding var draftInput: String
    let suggestions: [EmailAddress]
    var trailingAccessory: AnyView? = nil

    @FocusState private var isFocused: Bool

    private var matchingSuggestions: [EmailAddress] {
        let query = draftInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty, isFocused else { return [] }
        let existing = Set(recipients.map { $0.lowercased() })
        return suggestions.filter { addr in
            !existing.contains(addr.email.lowercased()) &&
            (addr.email.lowercased().contains(query) || (addr.name?.lowercased().contains(query) ?? false))
        }
        .prefix(5)
        .map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
                    .padding(.top, 5)

                TokenFlowLayout(spacing: 6) {
                    ForEach(recipients, id: \.self) { email in
                        let valid = Self.isValidEmail(email)
                        HStack(spacing: 4) {
                            Text(email)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Button {
                                Haptics.light()
                                recipients.removeAll { $0 == email }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(valid ? AetherTheme.indigo.opacity(0.18) : Color.red.opacity(0.18))
                        .foregroundStyle(valid ? AetherTheme.indigo : .red)
                        .clipShape(Capsule())
                    }

                    TextField(recipients.isEmpty ? "输入邮箱，回车确认" : "", text: $draftInput)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .submitLabel(.done)
                        .focused($isFocused)
                        .frame(minWidth: 130)
                        .padding(.vertical, 4)
                        .onSubmit {
                            commitDraft()
                        }
                        .onChange(of: draftInput) { _, newValue in
                            if let last = newValue.last, last == "," || last == ";" || last == "，" || last == " " {
                                commitDraft()
                            }
                        }
                        .onChange(of: isFocused) { _, focused in
                            if !focused {
                                commitDraft()
                            }
                        }
                }

                if let trailingAccessory {
                    trailingAccessory
                        .padding(.top, 4)
                }
            }

            if !matchingSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(matchingSuggestions, id: \.email) { addr in
                        Button {
                            Haptics.selection()
                            addToken(addr.email)
                            draftInput = ""
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(AetherTheme.avatarGradient(for: addr.email))
                                    .frame(width: 24, height: 24)
                                    .overlay(
                                        Text(addr.initials)
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                    )
                                VStack(alignment: .leading, spacing: 1) {
                                    if let name = addr.name, !name.isEmpty {
                                        Text(name)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                    }
                                    Text(addr.email)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(AetherTheme.hairline)
                    }
                }
                .background(AetherTheme.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(AetherTheme.border, lineWidth: 1)
                )
                .padding(.leading, 60)
            }
        }
    }

    private func commitDraft() {
        let tokens = draftInput
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for token in tokens {
            addToken(token)
        }
        draftInput = ""
    }

    private func addToken(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if !recipients.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            recipients.append(cleaned)
        }
    }

    static func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@"),
              at != trimmed.startIndex else { return false }
        let domain = trimmed[trimmed.index(after: at)...]
        return domain.contains(".") && !domain.hasSuffix(".")
    }
}
