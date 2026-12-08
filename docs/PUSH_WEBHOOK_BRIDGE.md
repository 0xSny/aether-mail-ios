# JMAP PushSubscription -> Bark / Webhook 扩展方案

由于全能签（ESign）自签应用无法使用自有 Apple Push Notification service (APNs) 证书，**Aether Mail** 当前已内置：
1. **前台**：JMAP EventSource (SSE) 实时监听新邮件。
2. **后台**：`BGAppRefreshTask`（`com.sny.aethermail.refresh`）定时增量拉取，并通过 `UNUserNotificationCenter` 发送本地通知与更新未读角标。
3. **Deep Link 跳转**：已注册 `aethermail://email/<emailId>` 与 `zzaomail://email/<emailId>`，点击即可直达对应邮件详情页。

## 后续零成本实时推送扩展（VPS 中继）
如需在 App 完全被杀进程时也能秒级弹窗，可在 VPS 部署一个极简的 Webhook 中继服务：

1. 客户端或脚本向 Stalwart JMAP 提交 `PushSubscription/set`：
   ```json
   {
     "using": ["urn:ietf:params:jmap:core"],
     "methodCalls": [
       ["PushSubscription/set", {
         "create": {
           "sub1": {
             "deviceClientId": "aether-vps-bridge",
             "url": "https://your-vps.example.com/jmap-push",
             "types": ["Email"]
           }
         }
       }, "p0"]
     ]
   }
   ```
2. 当 Stalwart 收到新邮件向 `url` 推送 `StateChange` 时，VPS 脚本拉取最新未读邮件摘要，并调用 **Bark** 推送给 iPhone：
   ```
   https://api.day.app/<BARK_KEY>/<发件人>/<主题>?url=aethermail://email/<emailId>
   ```
3. 点击 Bark 通知即可直接唤起 **Aether Mail** 并跳转到指定邮件。
