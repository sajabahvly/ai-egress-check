# Shell 代理快捷函数（写入 ~/.zshrc 或 ~/.bashrc）
# 请将默认端口 7890 改为你本地 Clash Verge Rev / Mihomo / sing-box 的混合端口（如 7897）

ai_proxy_on() {
  local port="${1:-7890}"
  export HTTP_PROXY="http://127.0.0.1:${port}"
  export HTTPS_PROXY="http://127.0.0.1:${port}"
  export NO_PROXY="localhost,127.0.0.1,::1,.local"
  echo "Terminal proxy set to http://127.0.0.1:${port}"
}

ai_proxy_off() {
  unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
  echo "Terminal proxy cleared."
}

claude_safe() {
  local expect="${1:-US}"
  shift 2>/dev/null || true
  if ! /path/to/ai-egress-check/check-ai-egress.sh --expect-country "$expect"; then
    local rc=$?
    if [ "$rc" -eq 1 ]; then
      echo "Aborted launch due to failed egress check." >&2
      return 1
    fi
  fi
  claude "$@"
}
