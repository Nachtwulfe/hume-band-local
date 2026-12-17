#!/bin/bash
# Install HumeBridge as a launchd user agent on this Mac (optional collector).
# Run from the repo: ./mac/install-bridge.sh
set -euo pipefail

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV="$PROJECT/.venv-bridge"
BRIDGE="$PROJECT/hume/bridge.py"
REQ="$PROJECT/bridge-requirements.txt"
TOKEN_FILE="${HUME_BRIDGE_TOKEN_FILE:-$HOME/.hume-bridge-token}"
LABEL="${HUME_BRIDGE_LABEL:-com.hume.local-bridge}"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
PYTHON="${PYTHON:-$(command -v python3.12 || command -v python3 || true)}"

if [ -z "$PYTHON" ] || [ ! -x "$PYTHON" ]; then
  echo "Missing Python 3.12 (or python3). Install it or set PYTHON=/path/to/python3." >&2
  exit 1
fi
if [ ! -f "$BRIDGE" ]; then
  echo "Missing $BRIDGE" >&2
  exit 1
fi
if [ ! -f "$REQ" ]; then
  echo "Missing $REQ" >&2
  exit 1
fi

mkdir -p "$HOME/.hume-bridge" "$HOME/Library/LaunchAgents" "$PROJECT/data"
if [ ! -f "$TOKEN_FILE" ]; then
  "$PYTHON" -c 'import secrets; print(secrets.token_urlsafe(32))' > "$TOKEN_FILE"
fi
chmod 600 "$TOKEN_FILE"
TOKEN="$(cat "$TOKEN_FILE")"

echo "== creating venv with $PYTHON =="
"$PYTHON" -m venv "$VENV"
"$VENV/bin/pip" install --quiet --upgrade pip
"$VENV/bin/pip" install --quiet -r "$REQ"

echo "== writing launchd agent ($LABEL) =="
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/caffeinate</string>
    <string>-i</string>
    <string>-s</string>
    <string>$VENV/bin/python</string>
    <string>$BRIDGE</string>
    <string>--host</string>
    <string>127.0.0.1</string>
    <string>--port</string>
    <string>8765</string>
    <string>--db</string>
    <string>$PROJECT/data/hume.db</string>
  </array>
  <key>WorkingDirectory</key><string>$PROJECT</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$HOME/.hume-bridge/bridge.out.log</string>
  <key>StandardErrorPath</key><string>$HOME/.hume-bridge/bridge.err.log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>HUME_BRIDGE_TOKEN</key><string>$TOKEN</string>
  </dict>
</dict>
</plist>
PLISTEOF
chmod 600 "$PLIST"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL"

# Private HTTPS endpoint for the phone over Tailscale. The bridge binds loopback.
TS="$(command -v tailscale || true)"
if [ -n "$TS" ]; then
  echo "== configuring Tailscale Serve HTTPS on 8443 -> 127.0.0.1:8765 =="
  "$TS" serve --bg --https=8443 8765 2>&1 || true
  sleep 2
  URL="$("$TS" serve status 2>/dev/null | awk '/:8443/{print $1; exit}')"
  echo
  echo "HumeBridge installed."
  if [ -n "$URL" ]; then
    echo "Collector URL: $URL"
  else
    echo "Collector URL: not detected. Run '$TS serve status' and use the https://...:8443 URL."
  fi
  echo "Token file: $TOKEN_FILE (copy the token into Hume -> Settings -> Collector)"
  echo "Logs: ~/.hume-bridge/bridge.out.log and bridge.err.log"
  echo
  echo "The agent runs under caffeinate -i -s so idle sleep does not stop it."
  echo "Power-loss autostart/auto-login need sudo pmset -a autorestart 1 and"
  echo "System Settings -> Users & Groups -> automatic login (admin)."
  echo "The bridge binds loopback; do not change it to 0.0.0.0 without TLS."
else
  echo
  echo "HumeBridge installed but Tailscale was not found; start it manually:"
  echo "  $VENV/bin/python $BRIDGE --host 127.0.0.1 --port 8765"
  echo "The phone needs an HTTPS URL (for example Tailscale Serve) to reach it."
fi