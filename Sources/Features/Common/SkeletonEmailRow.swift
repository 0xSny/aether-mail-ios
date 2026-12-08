import SwiftUI

struct SkeletonEmailRow: View {
    @State private var phase: CGFloat = 0.3

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(AetherTheme.elevatedSurface)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(AetherTheme.elevatedSurface)
                        .frame(width: 120, height: 14)
                    Spacer()
                    RoundedRectangle(cornerRadius: 5)
                        .fill(AetherTheme.elevatedSurface)
                        .frame(width: 44, height: 12)
                }

                RoundedRectangle(cornerRadius: 5)
                    .fill(AetherTheme.elevatedSurface)
                    .frame(height: 14)
                    .padding(.trailing, 40)

                RoundedRectangle(cornerRadius: 5)
                    .fill(AetherTheme.elevatedSurface.opacity(0.75))
                    .frame(height: 12)
                    .padding(.trailing, 16)
            }
        }
        .padding(.vertical, 8)
        .opacity(phase)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                phase = 0.85
            }
        }
    }
}
