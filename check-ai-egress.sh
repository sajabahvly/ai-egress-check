#!/usr/bin/env bash
# Pre-flight proxy & egress checker for AI CLIs (Claude Code, Codex, Gemini CLI, Cursor)
# Works on macOS (Bash 3.2+) and Linux with curl.

set -u

PROXY=""
EXPECTED_COUNTRY=""
BLOCKED_REGIONS="CN,HK,MO,RU,BY,IR,KP,SY,CU"
TIMEOUT=8
STRICT=0
JSON_OUT=0

usage() {
  cat <<'EOF'
Usage: ./check-ai-egress.sh [options]

Options:
  --proxy URL            Explicit HTTP/SOCKS proxy (e.g. http://127.0.0.1:7890)
  --expect-country CC    Warn (or fail with --strict) if exit country != CC (e.g. JP, US)
  --blocked LIST         Comma-separated blocked country codes (default: CN,HK,MO,RU,BY,IR,KP,SY,CU)
  --timeout SEC          Per-request timeout in seconds (default: 8)
  --strict               Treat warnings as exit code 1
  --json                 Print machine-readable JSON
  -h, --help             Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --proxy) PROXY="${2:-}"; shift 2 ;;
    --expect-country) EXPECTED_COUNTRY="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; shift 2 ;;
    --blocked) BLOCKED_REGIONS="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; shift 2 ;;
    --timeout) TIMEOUT="${2:-8}"; shift 2 ;;
    --strict) STRICT=1; shift ;;
    --json) JSON_OUT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

ENV_HTTP="${HTTP_PROXY:-${http_proxy:-}}"
ENV_HTTPS="${HTTPS_PROXY:-${https_proxy:-}}"
ENV_ALL="${ALL_PROXY:-${all_proxy:-}}"
ENV_NO="${NO_PROXY:-${no_proxy:-}}"

EFFECTIVE_PROXY="$PROXY"
if [ -z "$EFFECTIVE_PROXY" ] && [ -n "$ENV_HTTPS" ]; then EFFECTIVE_PROXY="$ENV_HTTPS"; fi
if [ -z "$EFFECTIVE_PROXY" ] && [ -n "$ENV_HTTP" ]; then EFFECTIVE_PROXY="$ENV_HTTP"; fi
if [ -z "$EFFECTIVE_PROXY" ] && [ -n "$ENV_ALL" ]; then EFFECTIVE_PROXY="$ENV_ALL"; fi

curl_proxy_args=()
if [ -n "$EFFECTIVE_PROXY" ]; then
  curl_proxy_args=(--proxy "$EFFECTIVE_PROXY")
fi

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\t/\\t/g' | tr '\n' ' '
}

extract_json_str() {
  # Minimal portable extraction for simple flat JSON fields without jq dependency
  printf '%s' "$1" | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}

IP=""
COUNTRY=""
REGION=""
CITY=""
ORG=""
HOSTING=0
SOURCE=""

# Primary: ipinfo.io
GEO_RAW="$(curl -sS --max-time "$TIMEOUT" "${curl_proxy_args[@]}" -A "ai-egress-check/1.0" "https://ipinfo.io/json" 2>/dev/null || true)"
if [ -n "$GEO_RAW" ]; then
  IP="$(extract_json_str "$GEO_RAW" "ip")"
  COUNTRY="$(extract_json_str "$GEO_RAW" "country" | tr '[:lower:]' '[:upper:]')"
  REGION="$(extract_json_str "$GEO_RAW" "region")"
  CITY="$(extract_json_str "$GEO_RAW" "city")"
  ORG="$(extract_json_str "$GEO_RAW" "org")"
  [ -n "$IP" ] && SOURCE="ipinfo.io"
fi

# Fallback: ip-api.com
if [ -z "$IP" ]; then
  GEO2_RAW="$(curl -sS --max-time "$TIMEOUT" "${curl_proxy_args[@]}" -A "ai-egress-check/1.0" "http://ip-api.com/json/?fields=status,countryCode,regionName,city,isp,as,hosting,query" 2>/dev/null || true)"
  if printf '%s' "$GEO2_RAW" | grep -q '"status":"success"'; then
    IP="$(extract_json_str "$GEO2_RAW" "query")"
    COUNTRY="$(extract_json_str "$GEO2_RAW" "countryCode" | tr '[:lower:]' '[:upper:]')"
    REGION="$(extract_json_str "$GEO2_RAW" "regionName")"
    CITY="$(extract_json_str "$GEO2_RAW" "city")"
    ORG="$(extract_json_str "$GEO2_RAW" "as") $(extract_json_str "$GEO2_RAW" "isp")"
    printf '%s' "$GEO2_RAW" | grep -q '"hosting":true' && HOSTING=1
    SOURCE="ip-api.com"
  fi
fi

# Fallback 2: Cloudflare trace
if [ -z "$IP" ]; then
  CF_RAW="$(curl -sS --max-time "$TIMEOUT" "${curl_proxy_args[@]}" "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null || true)"
  if [ -n "$CF_RAW" ]; then
    IP="$(printf '%s\n' "$CF_RAW" | sed -n 's/^ip=//p' | head -n 1)"
    COUNTRY="$(printf '%s\n' "$CF_RAW" | sed -n 's/^loc=//p' | head -n 1 | tr '[:lower:]' '[:upper:]')"
    [ -n "$IP" ] && SOURCE="cloudflare-trace"
  fi
fi

if [ "$HOSTING" -eq 0 ] && [ -n "$ORG" ]; then
  if printf '%s' "$ORG" | grep -Eqi '(amazon|aws|google cloud|microsoft|azure|digitalocean|linode|akamai connected|vultr|ovh|hetzner|oracle|alibaba|tencent|cloudflare|choopa|datacamp|m247|zenlayer|cogent|contabo|leaseweb)'; then
    HOSTING=1
  fi
fi

# Probe AI API endpoints
ENDPOINTS=(
  "Anthropic API|https://api.anthropic.com"
  "Claude Web|https://claude.ai"
  "OpenAI API|https://api.openai.com"
  "ChatGPT Web|https://chatgpt.com"
  "Gemini API|https://generativelanguage.googleapis.com"
  "Cursor API|https://api2.cursor.sh"
)

EP_JSON=""
FAILED_EPS=""
EP_LINES=""

for item in "${ENDPOINTS[@]}"; do
  NAME="${item%%|*}"
  URL="${item#*|}"
  META="$(curl -sS -o /dev/null --max-time "$TIMEOUT" "${curl_proxy_args[@]}" -A "ai-egress-check/1.0" -w "%{http_code}|%{time_total}" "$URL" 2>/dev/null || printf '000|0')"
  CODE="${META%%|*}"
  SECS="${META#*|}"
  MS="$(awk -v s="$SECS" 'BEGIN { printf "%d", (s + 0) * 1000 }')"
  REACH="false"
  if [ "$CODE" != "000" ] && [ -n "$CODE" ]; then
    REACH="true"
    EP_LINES="${EP_LINES}  $(printf '%-18s: OK (HTTP %s, %s ms)' "$NAME" "$CODE" "$MS")\n"
  else
    FAILED_EPS="${FAILED_EPS:+$FAILED_EPS, }$NAME"
    EP_LINES="${EP_LINES}  $(printf '%-18s: FAIL (timeout or connection error)' "$NAME")\n"
  fi
  ENTRY="{\"name\":\"$(json_escape "$NAME")\",\"url\":\"$(json_escape "$URL")\",\"reachable\":$REACH,\"statusCode\":${CODE:-0},\"latencyMs\":${MS:-0}}"
  EP_JSON="${EP_JSON:+$EP_JSON,}$ENTRY"
done

WARNINGS=()
ERRORS=()

if [ -z "$IP" ]; then
  ERRORS+=("Failed to resolve public exit IP. Check network connectivity or proxy port.")
else
  case ",$BLOCKED_REGIONS," in
    *",$COUNTRY,"*)
      ERRORS+=("Exit country '$COUNTRY' is in blocked/restricted list ($BLOCKED_REGIONS). Do NOT launch Claude Code / OpenAI CLI on this egress.")
      ;;
  esac
fi

if [ -n "$EXPECTED_COUNTRY" ] && [ -n "$COUNTRY" ] && [ "$COUNTRY" != "$EXPECTED_COUNTRY" ]; then
  MSG="Exit country '$COUNTRY' does not match expected '$EXPECTED_COUNTRY'."
  if [ "$STRICT" -eq 1 ]; then ERRORS+=("$MSG"); else WARNINGS+=("$MSG"); fi
fi

if [ "$HOSTING" -eq 1 ]; then
  WARNINGS+=("ASN/Org looks like a datacenter/cloud provider ($ORG). Watch for stricter verification or account risk.")
fi

if [ -n "$FAILED_EPS" ]; then
  ERRORS+=("Unreachable endpoint(s): $FAILED_EPS")
fi

VERDICT="PASS"
EXIT_CODE=0
if [ "${#ERRORS[@]}" -gt 0 ]; then
  VERDICT="FAIL"
  EXIT_CODE=1
elif [ "${#WARNINGS[@]}" -gt 0 ]; then
  VERDICT="WARN"
  EXIT_CODE=$([ "$STRICT" -eq 1 ] && echo 1 || echo 2)
fi

if [ "$JSON_OUT" -eq 1 ]; then
  W_JSON=""
  for w in "${WARNINGS[@]:-}"; do
    [ -z "$w" ] && continue
    W_JSON="${W_JSON:+$W_JSON,}\"$(json_escape "$w")\""
  done
  E_JSON=""
  for e in "${ERRORS[@]:-}"; do
    [ -z "$e" ] && continue
    E_JSON="${E_JSON:+$E_JSON,}\"$(json_escape "$e")\""
  done
  HOST_BOOL=$([ "$HOSTING" -eq 1 ] && echo "true" || echo "false")
  printf '{"verdict":"%s","exitCode":%d,"proxy":{"effective":"%s","httpsProxy":"%s","httpProxy":"%s","allProxy":"%s","noProxy":"%s"},"egress":{"ip":"%s","country":"%s","region":"%s","city":"%s","org":"%s","hostingHint":%s,"source":"%s"},"endpoints":[%s],"warnings":[%s],"errors":[%s]}\n' \
    "$VERDICT" "$EXIT_CODE" \
    "$(json_escape "$EFFECTIVE_PROXY")" "$(json_escape "$ENV_HTTPS")" "$(json_escape "$ENV_HTTP")" "$(json_escape "$ENV_ALL")" "$(json_escape "$ENV_NO")" \
    "$(json_escape "$IP")" "$(json_escape "$COUNTRY")" "$(json_escape "$REGION")" "$(json_escape "$CITY")" "$(json_escape "$ORG")" "$HOST_BOOL" "$(json_escape "$SOURCE")" \
    "$EP_JSON" "$W_JSON" "$E_JSON"
  exit "$EXIT_CODE"
fi

echo ""
echo "=== AI Egress & Proxy Pre-Flight Check ==="
echo "[1/3] Proxy Configuration"
printf "  %-18s: %s\n" "Effective Proxy" "${EFFECTIVE_PROXY:-(direct / TUN)}"
printf "  %-18s: %s\n" "Shell HTTPS_PROXY" "${ENV_HTTPS:-(unset)}"
printf "  %-18s: %s\n" "Shell ALL_PROXY" "${ENV_ALL:-(unset)}"

echo ""
echo "[2/3] Detected Egress IP"
printf "  %-18s: %s\n" "Exit IP" "${IP:-(unknown)}"
printf "  %-18s: %s\n" "Location" "${COUNTRY:-?} / ${REGION:-?} / ${CITY:-?}"
printf "  %-18s: %s\n" "Org / ASN" "${ORG:-(unknown)}"
printf "  %-18s: %s\n" "IP Type Hint" "$([ "$HOSTING" -eq 1 ] && echo 'Datacenter / Cloud (higher verification risk)' || echo 'ISP / Non-major cloud')"

echo ""
echo "[3/3] AI Endpoint Reachability"
printf "%b" "$EP_LINES"

echo ""
for e in "${ERRORS[@]:-}"; do
  [ -n "$e" ] && echo "  [FAIL] $e"
done
for w in "${WARNINGS[@]:-}"; do
  [ -n "$w" ] && echo "  [WARN] $w"
done

echo ""
echo "Result: $VERDICT (exit code $EXIT_CODE)"
echo ""
exit "$EXIT_CODE"
