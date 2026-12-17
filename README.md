# ai-egress-check：Claude Code / Codex / Gemini CLI 代理与出口 IP 自检脚本

轻量级、零依赖的 **AI CLI 代理与出口自检脚本**（支持 Windows PowerShell 5.1/7+、macOS 与 Linux）。

在启动 **Claude Code、OpenAI Codex CLI、Gemini CLI 或 Cursor** 之前跑一遍，提前拦截以下三类常见事故：
1. **浏览器走了代理，但终端没走上代理**（未开 TUN 且未配 `HTTPS_PROXY`，导致 CLI 直连裸奔）；
2. **出口 IP 落在不支持地区**（例如节点误切回香港、中国大陆或其他受限区域）；
3. **出口属于高风险云机房 ASN**，或到 `api.anthropic.com` / `api.openai.com` / `generativelanguage.googleapis.com` 的 TLS 链路超时。

---

## 运行效果示例

```text
=== AI Egress & Proxy Pre-Flight Check ===
[1/3] Proxy Configuration
  Effective Proxy     : http://127.0.0.1:7890
  Shell HTTPS_PROXY   : http://127.0.0.1:7890
  Win System Proxy    : ON (127.0.0.1:7890)

[2/3] Detected Egress IP
  Exit IP             : 203.0.113.10
  Location            : JP / Tokyo / Tokyo
  Org / ASN           : ASxxxx Example ISP
  IP Type Hint        : ISP / Non-major cloud

[3/3] AI Endpoint Reachability
  Anthropic API       : OK (HTTP 404, 412 ms)
  Claude Web          : OK (HTTP 403, 385 ms)
  OpenAI API          : OK (HTTP 421, 360 ms)
  ChatGPT Web         : OK (HTTP 200, 620 ms)
  Gemini API          : OK (HTTP 404, 290 ms)
  Cursor API          : OK (HTTP 404, 310 ms)

Result: PASS (exit code 0)
```

---

## 快速开始

### Windows (PowerShell)

```powershell
# 默认检测当前终端环境与出口
.\check-ai-egress.ps1

# 指定期望出口国家（如日本 JP / 美国 US / 新加坡 SG）
.\check-ai-egress.ps1 -ExpectedCountry JP

# 显式指定本地代理端口并输出 JSON
.\check-ai-egress.ps1 -Proxy http://127.0.0.1:7890 -Json

# 未设终端环境变量时，直接复用 Windows 系统代理端口做检测
.\check-ai-egress.ps1 -UseSystemProxy
```

### macOS / Linux (Bash)

```bash
chmod +x check-ai-egress.sh

# 默认检测
./check-ai-egress.sh

# 指定期望出口国家并在不一致时返回非零错误码
./check-ai-egress.sh --expect-country US --strict

# 显式指定本地代理端口并输出 JSON
./check-ai-egress.sh --proxy http://127.0.0.1:7890 --json
```

---

## 检测项与退出码

脚本依次执行 3 项检查：

1. **代理配置检查**：读取 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` / `NO_PROXY`；在 Windows 上额外比对系统代理状态，若系统代理开启而终端变量为空，会提示排查 TUN 模式或补全环境变量。
2. **公网出口与 ASN 识别**：依次通过 `ipinfo.io`、`ip-api.com` 与 Cloudflare Trace 探测真实出口 IP、国家/地区、ASN/运营商，并对常见云厂商机房段给出提示。
3. **AI 端点可达性与延迟测试**：探测 `api.anthropic.com`、`claude.ai`、`api.openai.com`、`chatgpt.com`、`generativelanguage.googleapis.com`、`api2.cursor.sh` 的响应状态与耗时（注：API 根路径返回 `401`/`403`/`404` 均表示 TLS 与网络路由可达）。

### 退出码约定（便于接入启动包装命令）

| 退出码 | 状态 | 含义 |
| :---: | :---: | :--- |
| `0` | `PASS` | 出口地区合规、无高风控提示、全部目标端点可达 |
| `2` | `WARN` | 端点可达但存在提醒（如机房 ASN、出口国家与期望不一致、终端未设代理变量） |
| `1` | `FAIL` | 出口位于受限地区、无法解析公网 IP、存在不可达端点，或 `--strict` 模式下命中告警 |

`examples/` 目录提供了直接可用的 PowerShell 与 Shell 包装函数（`claude-safe` / `claude_safe`），可在启动 CLI 前自动拦截 `FAIL` 状态。

---

## 常见问题排查与延伸文档

- **终端显示系统代理已开启，但 `HTTPS_PROXY` 为空**：请参考 `examples/` 为终端配置代理变量，或在客户端开启 TUN 模式，详见 [Clash / Mihomo 断流与 TUN 模式排障指南](https://ainetnotes.com/posts/clash-troubleshooting/)。
- **检测提示出口位于受限地区或出现账号风控**：建议为 Claude / OpenAI 配置固定地区分流规则并避免频繁切换出口，详见 [Claude 与 Claude Code 代理分流及防风控笔记](https://ainetnotes.com/posts/claude-anti-ban/)。
- **想了解输出里 `Datacenter / Cloud` 提示的含义**：可阅读 [原生 IP、住宅家宽 IP 与机房 IP 的区别与核查方法](https://ainetnotes.com/posts/native-ip-vs-residential-ip/)。

---

## License

[MIT](./LICENSE)
