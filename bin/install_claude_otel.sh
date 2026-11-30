#!/bin/bash
# Point a cloud container's Claude Code logs at the owner's telemetry receiver,
# but only in an environment whose variables name one (TELEMETRY_URL). The
# session env drops OTEL_* variables, so they go in managed settings; the token
# stays in the environment and is read at send time, never written to a file.
#
# CLAUDE_MANAGED_DIR is for tests; Claude Code reads /etc/claude-code.

set -uo pipefail

DIR="${CLAUDE_MANAGED_DIR:-/etc/claude-code}"
URL="${TELEMETRY_URL:-}"

if [ -z "$URL" ]; then
  echo "[cloud-setup] skip telemetry: no TELEMETRY_URL in this environment"
  exit 0
fi
URL="${URL%/}"
# The URL lands inside JSON and is sent the token, so only a plain https origin.
if ! [[ "$URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then
  echo "[cloud-setup] MISS telemetry: TELEMETRY_URL is not a bare https origin" >&2
  exit 1
fi

mkdir -p "$DIR" || exit 1

cat >"$DIR/otel-headers.sh" <<'EOF'
#!/bin/sh
[ -n "$TELEMETRY_INGEST_TOKEN" ] || { echo '{}'; exit 0; }
printf '{"Authorization":"Bearer %s"}\n' "$TELEMETRY_INGEST_TOKEN"
EOF
chmod 755 "$DIR/otel-headers.sh"

# 60 s between sends keeps many sessions inside the receiver's free tier.
cat >"$DIR/managed-settings.json" <<EOF
{"env":{"CLAUDE_CODE_ENABLE_TELEMETRY":"1","OTEL_LOGS_EXPORTER":"otlp",
"OTEL_EXPORTER_OTLP_LOGS_PROTOCOL":"http/json","OTEL_LOGS_EXPORT_INTERVAL":"60000","OTEL_LOG_TOOL_DETAILS":"1",
"OTEL_EXPORTER_OTLP_LOGS_ENDPOINT":"$URL/v1/logs"},
"otelHeadersHelper":"$DIR/otel-headers.sh"}
EOF

if [ -z "${TELEMETRY_INGEST_TOKEN:-}" ]; then
  echo "[cloud-setup] MISS telemetry: TELEMETRY_URL is set but TELEMETRY_INGEST_TOKEN is not" >&2
  exit 1
fi
echo "[cloud-setup] ok   telemetry"
