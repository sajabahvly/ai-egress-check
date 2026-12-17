# Changelog

## v1.1.0 (2026-12-17)

- Added Cursor API (`https://api2.cursor.sh`) reachability & latency probe to both PowerShell and Bash scripts.
- Added `-UseSystemProxy` switch to `check-ai-egress.ps1` so Windows users can test through their active Windows System Proxy without setting shell variables manually.
- Improved the Windows proxy warning message with a direct copy-pasteable `$env:HTTPS_PROXY` fix hint.

## v1.0.0 (2026-12-16)

- Initial cross-platform release (`check-ai-egress.ps1` and `check-ai-egress.sh`) with proxy config check, exit IP/ASN geo lookup, restricted-region detection, JSON output, and profile wrapper examples.
