import SwiftUI

struct UndoBannerState: Identifiable, Equatable {
    let id: UUID
    let message: String
    let createdAt: Date

    init(id: UUID = UUID(), message: String, createdAt: Date = Date()) {
        self.id = id
        self.message = message
        self.createdAt = createdAt
    }
}

struct UndoToastView: View {
    let banner: UndoBannerState
    let duration: TimeInterval
    let onUndo: () -> Void

    @State private var progress: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AetherTheme.cyan)

                Text(banner.message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer()

                Button {
                    Haptics.light()
                    onUndo()
                } label: {
                    Text("撤销")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(AetherTheme.indigo)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            GeometryReader { geo in
                Rectangle()
                    .fill(AetherTheme.brandGradient)
                    .frame(width: max(0, geo.size.width * progress), height: 2.5)
            }
            .frame(height: 2.5)
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(AetherTheme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .onAppear {
            progress = 1.0
            withAnimation(.linear(duration: duration)) {
                progress = 0.0
            }
        }
    }
}
