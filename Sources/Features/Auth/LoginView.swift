import SwiftUI

struct LoginView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.dismiss) private var dismiss

    var isPresentedSheet: Bool = false

    @State private var serverURL: String = "https://mail.zzao.de"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var showBasicForm: Bool = false
    @State private var revealPassword: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                AetherTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 24) {
                        headerHero

                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("服务器地址")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Image(systemName: "server.rack")
                                        .foregroundStyle(AetherTheme.cyan)
                                    TextField("https://mail.zzao.de", text: $serverURL)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .keyboardType(.URL)
                                }
                                .padding(12)
                                .background(AetherTheme.elevatedSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(AetherTheme.border, lineWidth: 1)
                                )
                            }

                            Button {
                                Task {
                                    let ok = await authManager.signInWithOAuth(serverURL: serverURL)
                                    if ok && isPresentedSheet {
                                        dismiss()
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    if authManager.isAuthenticating && !showBasicForm {
                                        ProgressView()
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "person.badge.key.fill")
                                    }
                                    Text("使用 OAuth 2.0 登录")
                                        .fontWeight(.semibold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(AetherTheme.brandGradient)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .disabled(authManager.isAuthenticating)

                            Divider()
                                .padding(.vertical, 4)

                            DisclosureGroup(
                                isExpanded: $showBasicForm,
                                content: {
                                    basicAuthFields
                                        .padding(.top, 12)
                                },
                                label: {
                                    Label("使用账号密码 / 应用密码登录", systemImage: "key.fill")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                }
                            )
                        }
                        .padding(20)
                        .background(AetherTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20)
                                .stroke(AetherTheme.border, lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.06), radius: 16, y: 6)

                        if let error = authManager.errorMessage {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                            }
                            .padding(14)
                            .background(Color.red.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }

                        Text("基于纯原生 SwiftUI + JMAP 协议构建")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 28)
                }
            }
            .toolbar {
                if isPresentedSheet {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
            }
        }
    }

    private var headerHero: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(AetherTheme.indigo.opacity(0.22))
                    .frame(width: 96, height: 96)
                    .blur(radius: 16)

                RoundedRectangle(cornerRadius: 22)
                    .fill(AetherTheme.brandGradient)
                    .frame(width: 72, height: 72)
                    .overlay(
                        Image(systemName: "envelope.open.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .shadow(color: AetherTheme.indigo.opacity(0.4), radius: 14, y: 6)
            }

            Text("Aether Mail")
                .font(.largeTitle.bold())

            Text("轻量、安全的原生 JMAP 邮箱客户端")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private var basicAuthFields: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "at")
                    .foregroundStyle(.secondary)
                TextField("邮箱地址（例如 admin@zzao.de）", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
            }
            .padding(12)
            .background(AetherTheme.elevatedSurface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AetherTheme.border, lineWidth: 1)
            )

            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                if revealPassword {
                    TextField("密码 / 应用密码", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    SecureField("密码 / 应用密码", text: $password)
                }
                Button {
                    revealPassword.toggle()
                } label: {
                    Image(systemName: revealPassword ? "eye.slash.fill" : "eye.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(AetherTheme.elevatedSurface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AetherTheme.border, lineWidth: 1)
            )

            Button {
                Task {
                    let ok = await authManager.signInWithBasic(
                        serverURL: serverURL,
                        username: username,
                        password: password
                    )
                    if ok && isPresentedSheet {
                        dismiss()
                    }
                }
            } label: {
                HStack {
                    if authManager.isAuthenticating && showBasicForm {
                        ProgressView()
                            .tint(.white)
                    }
                    Text("密码登录")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(AetherTheme.elevatedSurface)
                .foregroundStyle(.primary)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AetherTheme.indigo.opacity(0.6), lineWidth: 1)
                )
            }
            .disabled(authManager.isAuthenticating)
        }
    }
}
