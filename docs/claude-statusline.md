# Claude Code 额度补充来源（可选）

安装包含此接收器的 AgentDeck 后，可以在对应 Claude 配置目录的
`settings.json` 中配置以下状态栏。**已有自定义状态栏时不要替换**；
不启用也不会改变原有 OAuth 额度读取。

```json
{
  "statusLine": {
    "type": "command",
    "command": "/usr/bin/python3 '/Applications/AgentDeck.app/Contents/Resources/claude_status_quota.py'"
  }
}
```

Claude Code 会将[状态栏数据](https://code.claude.com/docs/en/statusline)传给命令。
接收器只保存五小时、七日窗口的已用百分比、重置时间和接收时间；不保存原始
JSON、会话内容或登录信息。该时间表示收到 CLI 报告，并非独立请求服务器的时间。
样本存放于 `CLAUDE_CONFIG_DIR`（默认 `~/.claude`）的
`.agentdeck-quota.json`，仅接受最近五分钟且未跨重置点的窗口。不同配置目录
不会互相回退。若在同一目录切换登录账号，请先删除该样本文件。
移除状态栏配置并删除该文件即可关闭。
