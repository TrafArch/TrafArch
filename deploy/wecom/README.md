# TrafArch 企业微信通知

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
