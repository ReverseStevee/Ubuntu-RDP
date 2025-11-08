#!/usr/bin/env bash
# 24×7 noVNC server – self-upgrading edition
set -euo pipefail
###############################################
VNC_PASS="123456"
IMAGE="thuonghai2711/ubuntu-novnc-pulseaudio:22.04"
CONTAINER="ubuntu-novnc"
LOG="$HOME/eternal.log"
###############################################

mkdir -p "$(dirname "$LOG")"
exec &>>"$LOG"

# --- 1.  Kill off ANY previous instances of ourselves or containers ----------
echo "[$(date)] Killing old tunnels & containers …"
pkill -f cloudflared || true
for old in $(docker ps -aqf "name=.*novnc.*"); do
    docker stop "$old" && docker rm -f "$old"
done

# --- 2.  Keep Codespace alive ----------------------------------------------
keep_awake(){
  while :; do touch ~/.keepalive; sleep 240; done
}
keep_awake &

# --- 3.  Self-daemonise ------------------------------------------------------
if [[ "${1:-}" != "child" ]]; then
    nohup bash "$0" child &>>"$LOG" &
    disown
    echo "[$(date)] Daemon spawned.  Tail: tail -f $LOG"
    exit 0
fi

# --- 4.  Immortal loop -------------------------------------------------------
while :; do
    docker run -d --name "$CONTAINER" --restart=always \
      --shm-size=9999999999g --cap-add=SYS_ADMIN \
      -p 8080:10000 -p 6900:6900 \
      -e VNC_PASSWD="$VNC_PASS" \
      -e PORT=10000 -e WEBSOCKIFY_PORT=6900 \
      "$IMAGE"

    # Install Chrome (optional)
    docker exec "$CONTAINER" bash -c \
      'apt-get update -qq && apt-get install -y -qq wget gnupg &&
       wget -qO- https://dl.google.com/linux/linux_signing_key.pub | apt-key add - &&
       echo "deb [arch=amd64] http://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list &&
       apt-get update -qq && apt-get install -y -qq google-chrome-stable' || true

    # Launch Cloudflare tunnel
    cloudflared tunnel --no-autoupdate --url http://localhost:8080 &>>"$LOG" &
    CF_PID=$!

    # Wait for URL
    for i in {1..60}; do
      sleep 2
      URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG" | tail -n1)
      [[ -n "$URL" ]] && break
    done
    [[ -n "$URL" ]] &&
      echo "[$(date)] 🌍  ALIVE: ${URL}/vnc.html?autoconnect=true&password=$VNC_PASS"

    # Watchdog
    while docker ps | grep -q "$CONTAINER" && kill -0 $CF_PID 2>/dev/null; do
      sleep 30
    done
    echo "[$(date)] Sub-process died – respawning in 10 s …"
    sleep 10
done