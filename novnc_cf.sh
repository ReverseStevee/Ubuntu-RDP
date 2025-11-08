#!/usr/bin/env bash
# 24×7 noVNC server – eternal edition
set -euo pipefail
###############################################
VNC_PASS="123456"
IMAGE="thuonghai2711/ubuntu-novnc-pulseaudio:22.04"
CONTAINER="ubuntu-novnc"
LOG="$HOME/eternal.log"
###############################################

mkdir -p "$(dirname "$LOG")"
exec &>>"$LOG"

# Function to generate Cloudflare tunnel and extract link
generate_cloudflare_link() {
    echo "[$(date)] 🔄 Starting Cloudflare tunnel..."
    
    # Kill any existing cloudflared processes
    pkill -f "cloudflared tunnel" || true
    sleep 2
    
    # Start cloudflared tunnel and capture output
    cloudflared tunnel --url http://localhost:8080 2>&1 | \
    while IFS= read -r line; do
        echo "$line"
        # Extract Cloudflare URL
        if echo "$line" | grep -qE 'https://[a-z0-9-]+\.trycloudflare\.com'; then
            CLOUDFLARE_URL=$(echo "$line" | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | head -1)
            if [[ -n "$CLOUDFLARE_URL" ]]; then
                FULL_URL="${CLOUDFLARE_URL}/vnc.html?autoconnect=true&password=$VNC_PASS"
                echo "=================================================="
                echo "🌍 CLOUDFLARE LINK: $FULL_URL"
                echo "=================================================="
                echo "$FULL_URL" > "$HOME/cloudflare_link.txt"
                
                # Also display on terminal if possible
                if [[ -t 1 ]]; then
                    echo "=================================================="
                    echo "🌍 YOUR CLOUDFLARE LINK: $FULL_URL"
                    echo "=================================================="
                fi
            fi
        fi
    done &
    
    CF_PID=$!
    echo $CF_PID > "$HOME/cf_pid.txt"
    echo "[$(date)] 📝 Cloudflared started with PID: $CF_PID"
}

# Function to keep system awake
keep_awake(){
    echo "[$(date)] 🔋 Starting keep-alive routine..."
    while true; do 
        touch ~/.keepalive
        sleep 240
    done
}

# Function to cleanup and restart
cleanup_and_restart() {
    echo "[$(date)] 🧹 Cleaning up before restart..."
    pkill -f cloudflared || true
    pkill -f "keep_awake" || true
    docker stop "$CONTAINER" 2>/dev/null || true
    docker rm -f "$CONTAINER" 2>/dev/null || true
    rm -f "$HOME/cf_pid.txt"
    sleep 5
}

# Main eternal loop
echo "[$(date)] 🚀 Starting eternal noVNC server..."
echo "[$(date)] 📝 Log file: $LOG"

# Start keep-alive in background
keep_awake &

# Eternal main loop
while true; do
    echo "[$(date)] ============ NEW CYCLE STARTING ============"
    
    # Cleanup any existing instances
    cleanup_and_restart
    
    # Start Docker container
    echo "[$(date)] 🐳 Starting Docker container..."
    if ! docker run -d --name "$CONTAINER" --restart=always \
        --shm-size=2g --cap-add=SYS_ADMIN \
        -p 8080:10000 -p 6900:6900 \
        -e VNC_PASSWD="$VNC_PASS" \
        -e PORT=10000 -e WEBSOCKIFY_PORT=6900 \
        "$IMAGE"; then
        echo "[$(date)] ❌ Failed to start container, retrying in 30s..."
        sleep 30
        continue
    fi
    
    echo "[$(date)] ✅ Docker container started successfully"
    
    # Wait for container to be ready
    echo "[$(date)] ⏳ Waiting for container to be ready..."
    sleep 10
    
    # Install Chrome in background (non-blocking)
    echo "[$(date)] 🌐 Installing Chrome (background)..."
    docker exec "$CONTAINER" bash -c '
        apt-get update -qq && apt-get install -y -qq wget gnupg > /dev/null 2>&1
        wget -qO- https://dl.google.com/linux/linux_signing_key.pub | apt-key add - > /dev/null 2>&1
        echo "deb [arch=amd64] http://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list
        apt-get update -qq && apt-get install -y -qq google-chrome-stable > /dev/null 2>&1
        echo "Chrome installation completed"' &
    
    # Generate Cloudflare link
    generate_cloudflare_link
    
    # Wait for Cloudflare link to be generated
    echo "[$(date)] ⏳ Waiting for Cloudflare link..."
    for i in {1..60}; do
        if [[ -f "$HOME/cloudflare_link.txt" ]] && [[ -n "$(cat "$HOME/cloudflare_link.txt" 2>/dev/null)" ]]; then
            CLOUDFLARE_LINK=$(cat "$HOME/cloudflare_link.txt")
            echo "[$(date)] ✅ Cloudflare link ready!"
            echo "[$(date)] 🌐 Your persistent link: $CLOUDFLARE_LINK"
            break
        fi
        sleep 2
    done
    
    if [[ -f "$HOME/cloudflare_link.txt" ]]; then
        echo "[$(date)] 🌐 FINAL CLOUDFLARE LINK: $(cat "$HOME/cloudflare_link.txt")"
    else
        echo "[$(date)] ⚠️  Cloudflare link not generated, but continuing..."
    fi
    
    # Eternal monitoring loop
    echo "[$(date)] 🔍 Starting health monitoring..."
    while true; do
        # Check if container is running
        if ! docker ps | grep -q "$CONTAINER"; then
            echo "[$(date)] ❌ Container died, restarting cycle..."
            break
        fi
        
        # Check if cloudflared is running
        if [[ ! -f "$HOME/cf_pid.txt" ]] || ! kill -0 $(cat "$HOME/cf_pid.txt") 2>/dev/null; then
            echo "[$(date)] ❌ Cloudflared died, restarting cycle..."
            break
        fi
        
        # Check if container is responsive
        if ! docker exec "$CONTAINER" echo "alive" >/dev/null 2>&1; then
            echo "[$(date)] ❌ Container unresponsive, restarting cycle..."
            break
        fi
        
        # Everything is healthy
        echo "[$(date)] ✓ All systems operational - Container: UP, Tunnel: UP"
        sleep 30
    done
    
    echo "[$(date)] 🔄 Restarting in 10 seconds..."
    sleep 10
done