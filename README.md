# Aether Mail iOS

纯原生 SwiftUI + JMAP (RFC 8620 / 8621) iOS 邮箱客户端，通过 XcodeGen 与 GitHub Actions 自动云编译并发布未签名 `.ipa` 与全能签（ESign）软件源。

- **全能签（ESign / AltStore）软件源**：`https://0xSny.github.io/aether-mail-ios/apps.json`
- **OAuth Client Metadata**：`https://0xSny.github.io/aether-mail-ios/oauth-client.json`
- **最低系统要求**：iOS 17.0+

## 发版流程

1. 修改 `project.yml` 中的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`（CI 从这里读取版本号，无需再改 workflow）。
2. 更新 `.github/release-notes.md`：第一段作为软件源里的简短描述，全文作为 GitHub Release 正文。
3. 推送到 `main` 会编译并发布 Release 与软件源；向 `main` 发起的 Pull Request 只编译打包、不发布，可用来先验证改动。
