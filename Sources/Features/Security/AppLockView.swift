import SwiftUI

struct AppLockView: View {
    @Environment(AppLockManager.self) private var lockManager

    var body: some View {
        ZStack {
            AetherTheme.background.ignoresSafeArea()

            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .fill(AetherTheme.indigo.opacity(0.24))
                        .frame(width: 112, height: 112)
                        .blur(radius: 18)

                    RoundedRectangle(cornerRadius: 24)
                        .fill(AetherTheme.brandGradient)
                        .frame(width: 78, height: 78)
                        .overlay(
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                }

                VStack(spacing: 6) {
                    Text("Aether Mail 已锁定")
                        .font(.title2.bold())
                    Text("请使用面容 ID 或设备密码解锁")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let error = lockManager.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Button {
                    Task { await lockManager.authenticate() }
                } label: {
                    HStack(spacing: 8) {
                        if lockManager.isAuthenticating {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "faceid")
                        }
                        Text("立即解锁")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 13)
                    .background(AetherTheme.brandGradient)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                }
                .disabled(lockManager.isAuthenticating)
            }
            .padding()
        }
        .task {
            await lockManager.authenticate()
        }
    }
}
