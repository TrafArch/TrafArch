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
`127.0.0.1:8765`。服务验证请求签名，随后分别排队到企微和飞书发送渠道。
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

## 飞书逐人私聊

飞书通知使用企业自建应用机器人。服务按配置中的成员手机号调用「通过手机号或邮箱获取用户 ID」接口，取得当前应用下的 `open_id`，再逐人发送卡片。仅缓存解析结果 24 小时，不持久化 open_id。发送队列与企微分离，单个成员失败只重试该成员，最多重试 12 次。接近飞书的一小时 UUID 去重期限时停止重试并标记失败，避免超期重试造成重复消息。失败记录保留七天供排查。飞书和企微各自完成后才清除对应正文，成功投递编号也保留七天。日志只记录收件人标识的 SHA-256 短摘要，不写完整手机号、open_id、凭证或卡片正文。

在飞书开发者后台确认机器人能力，并申请应用身份权限 `im:message:send_as_bot` 和
`contact:user.id:readonly`。将接收成员加入应用可用范围及通讯录数据权限范围后发布版本。
用户需在租户资料中登记可查询的手机号。本服务只需主动发送，因此不用配置事件订阅、回调地址或回调加密策略。

在 Debian 上以 root 身份运行以下命令。App Secret 会隐藏输入，配置文件只允许 root 读取。
逐行填写每个接收人的手机号，使用 `+` 和国家/地区码。输入空行结束。已有 App Secret 可留空保持不变。
配置完成后安装新服务单元并重启服务。

```sh
sudo python3 /opt/trafarch/wecom/configure-feishu.py
```

配置保存在 `/etc/trafarch-wecom/feishu.json`，权限为 600，并通过 systemd `LoadCredential`
传给服务。部署更新后的 systemd 单元前，必须先在服务器创建该文件，否则服务启动会失败。
如果服务日志持续报告权限或收件人错误，检查应用版本是否已发布、两项权限是否生效、三个成员
是否在机器人和通讯录数据权限范围内，以及手机号是否与成员资料匹配。访问令牌在服务端按有效期缓存并自动刷新。
只有查询返回唯一成员、手机号一致且 `open_id` 有效时才发送。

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

企微继续使用 `/var/lib/trafarch-wecom/deliveries.sqlite3`。飞书状态保存在独立的
`/var/lib/trafarch-wecom/feishu-deliveries.sqlite3`，不改现有队列库的表结构。两个库在同一入队事务中写入，
各自失败后独立退避重试。成功后清除对应渠道的卡片正文，保留投递编号七天用于去重。要重新测试整条通路，可用 GitHub 的
仓库 Webhook ping 接口产生一个新的投递编号。
手机号模式下，飞书队列沿用 `open_id` 列名，但保存的是明文规范化手机号，不是查询到的 `open_id`；
请限制队列库及其备份的访问权限，不要将它们作为公开诊断附件。

## 本地测试

```sh
python3 -m unittest discover -s deploy/wecom -v
```
