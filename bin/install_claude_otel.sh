#!/bin/bash
# Point a cloud container's Claude Code logs and metrics at the owner's telemetry receiver,
# but only where the setup script names one (TELEMETRY_URL). The session env
# drops OTEL_* variables, so they go in managed settings; the token stays in the
# environment and is read at send time, never written to a file.
#
# A setup script cannot read the environment's saved variables, so the URL must
# be given on the setup line itself, and the token is never there to check.
# Each run leaves its outcome in otel-setup.status next to the settings, since a
# session cannot read the setup log: an absent file means setup never reached
# this script, a "skip" line that the URL was not passed.
#
# CLAUDE_MANAGED_DIR is for tests; Claude Code reads /etc/claude-code.

set -uo pipefail

DIR="${CLAUDE_MANAGED_DIR:-/etc/claude-code}"
URL="${TELEMETRY_URL:-}"

report() {
  echo "[cloud-setup] $1"
  mkdir -p "$DIR" 2>/dev/null && TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T %s\n' -1 "$1" >"$DIR/otel-setup.status"
}

if [ -z "$URL" ]; then
  report "skip telemetry: no TELEMETRY_URL given to the setup script (it cannot read the environment's variables)"
  exit 0
fi
URL="${URL%/}"
# The URL lands inside JSON and is sent the token, so only a plain https origin.
if ! [[ "$URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then
  report "MISS telemetry: TELEMETRY_URL is not a bare https origin" >&2
  exit 1
fi

mkdir -p "$DIR" || exit 1

cat >"$DIR/otel-headers.sh" <<'EOF'
#!/bin/sh
[ -n "$TELEMETRY_INGEST_TOKEN" ] || { echo '{}'; exit 0; }
printf '{"Authorization":"Bearer %s"}\n' "$TELEMETRY_INGEST_TOKEN"
EOF
chmod 755 "$DIR/otel-headers.sh"

# 60 s between sends keeps many sessions inside the receiver's free tier; metrics
# already export every 60 s by default, and carry PRs opened and active time.
cat >"$DIR/managed-settings.json" <<EOF
{"env":{"CLAUDE_CODE_ENABLE_TELEMETRY":"1","OTEL_LOGS_EXPORTER":"otlp",
"OTEL_EXPORTER_OTLP_LOGS_PROTOCOL":"http/json","OTEL_LOGS_EXPORT_INTERVAL":"60000","OTEL_LOG_TOOL_DETAILS":"1",
"OTEL_EXPORTER_OTLP_LOGS_ENDPOINT":"$URL/v1/logs","OTEL_METRICS_EXPORTER":"otlp",
"OTEL_EXPORTER_OTLP_METRICS_PROTOCOL":"http/json","OTEL_EXPORTER_OTLP_METRICS_ENDPOINT":"$URL/v1/metrics"},
"otelHeadersHelper":"$DIR/otel-headers.sh"}
EOF

report "ok   telemetry (the token is read from the session's environment when sending)"
