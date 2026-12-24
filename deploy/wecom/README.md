# TrafArch 企业微信通知

## CNB 代码通知

CNB 的独立通知流水线通过 `cnbcool/webhook` 向
`https://api.trafarch.top/hooks/cnb/trafarch` 发送默认 JSON 上下文。
处理 `push`、`branch.delete` 和 `web_trigger_notify`。卡片标题为
`CNB · 代码推送`，正文按「分支、操作人、内容」排列，按钮为「查看改动」。
代码推送的操作人优先显示 `CNB_COMMITTER`，缺失时显示 `CNB_BUILD_USER`。
前者是最新提交的 Git 提交者，可能与实际推送者不同，也不一定是 GitHub 用户名。
删除分支和手动测试仍显示 `CNB_BUILD_USER`。
普通推送链接使用 `/-/compare/{before}..{sha}`，新分支和手动测试打开提交页。
手动测试的标题带「（测试）」。CNB 构建号仅用于去重，标题不追加 GitHub Actions 运行号。

服务器 `/etc/trafarch-wecom/cnb.json` 保存 `token`、`signature_secret`，文件权限为 600。
配套的 `/etc/trafarch-wecom/cnb-settings.yml` 可直接作为私有密钥仓库的 `wecomWebhook.yml` 内容。
systemd 使用 `LoadCredential` 加载该配置。接口同时验证 Bearer 和原始请求体的
`X-CNB-Signature: sha256=...`。按事件类型和全局唯一 `CNB_BUILD_ID` 去重，
复用永久推送编号表保留 CNB 投递标记，复用原有发送队列和退避重试。
重建产生新构建号时会再次通知。

在私有密钥仓库 `TrafArch/taKeystore` 的 `main/wecomWebhook.yml` 配置插件设置：

```yaml
urls:
  - https://api.trafarch.top/hooks/cnb/trafarch
token_type: Bearer
token_value: <对应 cnb.json 的 token>
signature_secret: <对应 cnb.json 的 signature_secret>
allow_slugs:
  - TrafArch/TrafArch
allow_events:
  - push
  - branch.delete
  - web_trigger_notify
allow_branches:
  - "**"
allow_images:
  - cnbcool/webhook@sha256:c156bd76d4daf4677dfdb6ecd2727ded1fe1480549cf5c7d3c64999a5068e040
```

`settingsFrom` 仅在通知插件步骤加载配置。默认 JSON 保留提交摘要的引号和换行，
服务端仅提取卡片所需字段。日志不记录请求体或认证值。

现有 `main.push` 同时包含 APK 自动发布，把配置推到 main 会启动该任务。
CNB 自动通知验证成功后，将企微对应的 GitHub Webhook `events` 改为 `["issues"]`。
此调整只影响该 Webhook，GitHub Actions 代码镜像同步继续使用原有 push 事件。

GitHub 仓库 `TrafArch/TrafArch` 将 Push 和 Issues 事件发往
`https://api.trafarch.top/hooks/github/trafarch`。宿主机 Nginx 把这个路径转给
`127.0.0.1:8765`。服务验证请求签名，保存待发送卡片，随后通过企微自建应用发送。
推送分支和新建 Issue 触发通知。删除分支的卡片指向仓库。GitHub 的 ping 会生成连通测试卡片。
代码推送标题使用 GitHub Actions「飞书通知」工作流的运行号，例如 `GitHub · 代码推送 #230`。
服务按分支、提交 SHA、操作人及推送时间查询该工作流。运行记录暂不可见时先重试；
多次查询仍无法确认唯一运行时，发送只含「GitHub · 代码推送」的标题。

## 飞书问卷

答卷表的「添加新记录时」工作流向 `https://api.trafarch.top/hooks/feishu/survey` 发送
`POST` 请求。请求头使用 `Content-Type: application/json` 和
`Authorization: Bearer <问卷令牌>`。令牌保存在服务器的
`/etc/trafarch-wecom/survey.token`，由 systemd 加载。首次安装时在该目录以 root 身份
用 `openssl rand -hex 32` 生成令牌，设置文件权限为 600。

JSON 请求体的 `submitted_at`、`issue_type`、`issue_content`、`submitter_qq`、
`record_id`、`record_url` 分别引用提交时间、问题类型、问题内容、提交人QQ号、记录 ID 和飞书记录链接。
提交人QQ号显示在卡片正文末行。原工作流使用 `submitter` 传入数字账号时也可识别。
时间携带时区或使用 Unix 时间戳时，卡片显示北京时间。无时区的飞书显示文本按原样保留。
超出卡片长度的内容显示省略号，点「查看答卷」可读全文。

收到 HTTP 202 表示已入队。该问卷在队列保留期内按记录 ID 去重。日志里的
`Sent survey:…` 表示企微接口已接受。HTTP 401 表示令牌校验失败，400 表示请求体需要核对。

## 配置接收人

在 Debian 上运行以下命令，依次输入 CorpID、AgentId、应用 Secret 和成员 UserID。
多个成员写成 `zhangsan|lisi|wangwu`。成员需要在该应用的可见范围内。

```sh
sudo /opt/trafarch/wecom/configure.py
```

配置保存在 `/etc/trafarch-wecom/application.json`，仅 root 可读。配置程序重启服务后，
之前入队的消息会自动发出。GitHub 验签密钥单独存放在 `/etc/trafarch-wecom/github.secret`。

## 验证投递

在 GitHub 仓库的 Settings → Webhooks → Recent deliveries 查看投递编号。
HTTP 202 表示卡片已入队，204 表示此次事件无需发通知。服务日志中的 `Sent` 和同一编号
表示企微接口已接受消息。部分成员无效时，服务还会记录成员范围告警。

```sh
sudo systemctl status trafarch-wecom
sudo journalctl -u trafarch-wecom -n 30 --no-pager
```

服务使用独立队列 `/var/lib/trafarch-wecom/deliveries.sqlite3`，发送失败后自动退避重试。
成功后清除卡片正文，保留投递编号七天用于去重。要重新测试整条通路，可用 GitHub 的
仓库 Webhook ping 接口产生一个新的投递编号。

## 本地测试

```sh
python3 -m unittest discover -s deploy/wecom -v
```
