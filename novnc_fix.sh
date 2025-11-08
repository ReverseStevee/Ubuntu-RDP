#!/usr/bin/env bash
# 24×7 noVNC server – Codespace auto-setup edition
set -euo pipefail
###############################################
VNC_PASS="123456"
IMAGE="thuonghai2711/ubuntu-novnc-pulseaudio:22.04"
CONTAINER="ubuntu-novnc"
LOG="$HOME/eternal.log"
CODESPACE_PORT=8080
###############################################

mkdir -p "$(dirname "$LOG")"
exec &>>"$LOG"

# --- 1. Check if we're in a Codespace ---------------------------------------
in_codespace() {
    [[ -n "${CODESPACES:-}" || -n "${CODESPACE_NAME:-}" || -d "/workspaces" ]]
}

# --- 2. Setup for Codespaces ------------------------------------------------
setup_codespace() {
    echo "[$(date)] Setting up Codespace environment..."
    
    # Install cloudflared if not present
    if ! command -v cloudflared &> /dev/null; then
        echo "[$(date)] Installing cloudflared..."
        wget -q https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -O /tmp/cloudflared
        chmod +x /tmp/cloudflared
        sudo mv /tmp/cloudflared /usr/local/bin/cloudflared
    fi
    
    # Ensure Docker is running (in Codespaces it should be)
    if ! docker info &> /dev/null; then
        echo "[$(date)] Starting Docker..."
        sudo systemctl start docker || true
        sleep 5
    fi
}

# --- 3. Kill off previous instances -----------------------------------------
cleanup() {
    echo "[$(date)] Cleaning up previous instances..."
    pkill -f cloudflared || true
    for old in $(docker ps -aqf "name=.*novnc.*"); do
        docker stop "$old" && docker rm -f "$old" || true
    done
}

# --- 4. Keep Codespace alive ------------------------------------------------
keep_awake(){
    while :; do 
        touch ~/.keepalive
        # Also ping the dev container to prevent shutdown
        curl -s http://localhost:8080 > /dev/null 2>&1 || true
        sleep 240
    done
}

# --- 5. Get Codespace URL ---------------------------------------------------
get_codespace_url() {
    if [[ -n "${CODESPACE_NAME:-}" ]]; then
        echo "https://${CODESPACE_NAME:-}-${CODESPACE_PORT}.preview.app.github.dev"
    elif [[ -n "${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-}" ]]; then
        echo "https://${CODESPACE_NAME:-}-${CODESPACE_PORT}.${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN}"
    else
        # Fallback: try to get URL from cloudflared
        for i in {1..30}; do
            sleep 2
            URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG" 2>/dev/null | tail -n1 || true)
            [[ -n "$URL" ]] && echo "$URL" && return
        done
        echo ""
    fi
}

# --- 6. Wait for service to be ready ----------------------------------------
wait_for_service() {
    local port=$1
    local max_attempts=30
    local attempt=1
    
    echo "[$(date)] Waiting for service on port $port..."
    
    while [[ $attempt -le $max_attempts ]]; do
        if docker exec "$CONTAINER" bash -c "curl -s http://localhost:10000 > /dev/null" 2>/dev/null; then
            echo "[$(date)] Service is ready on port $port"
            return 0
        fi
        echo "[$(date)] Attempt $attempt/$max_attempts: Service not ready yet..."
        sleep 2
        ((attempt++))
    done
    
    echo "[$(date)] Warning: Service might not be fully ready"
    return 1
}

# --- 7. Main setup and run ---------------------------------------------------
main() {
    echo "[$(date)] Starting noVNC setup..."
    
    # Setup environment
    if in_codespace; then
        setup_codespace
    fi
    
    cleanup
    
    # Start keep-alive in background
    keep_awake &
    
    # Self-daemonise
    if [[ "${1:-}" != "child" ]]; then
        nohup bash "$0" child &>>"$LOG" &
        disown
        echo "[$(date)] Daemon spawned. Tail: tail -f $LOG"
        exit 0
    fi
    
    # Immortal loop
    while :; do
        echo "[$(date)] Starting new container instance..."
        
        # Run container with proper port mapping
        if in_codespace; then
            # In Codespaces, use the assigned port
            docker run -d --name "$CONTAINER" --restart=always \
                --shm-size=2g --cap-add=SYS_ADMIN \
                -p 8080:10000 -p 6901:6900 \
                -e VNC_PASSWD="$VNC_PASS" \
                -e PORT=10000 -e WEBSOCKIFY_PORT=6900 \
                "$IMAGE"
        else
            # Local setup
            docker run -d --name "$CONTAINER" --restart=always \
                --shm-size=2g --cap-add=SYS_ADMIN \
                -p 8080:10000 -p 6900:6900 \
                -e VNC_PASSWD="$VNC_PASS" \
                -e PORT=10000 -e WEBSOCKIFY_PORT=6900 \
                "$IMAGE"
        fi
        
        # Wait for container to be ready
        sleep 10
        
        # Install Chrome (optional)
        echo "[$(date)] Installing Chrome..."
        docker exec "$CONTAINER" bash -c \
            'apt-get update -qq && apt-get install -y -qq wget gnupg &&
            wget -qO- https://dl.google.com/linux/linux_signing_key.pub | apt-key add - &&
            echo "deb [arch=amd64] http://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list &&
            apt-get update -qq && apt-get install -y -qq google-chrome-stable' || true
        
        # Wait for VNC service to be ready
        wait_for_service 10000
        
        # Get access URL
        if in_codespace; then
            URL=$(get_codespace_url)
            if [[ -n "$URL" ]]; then
                VNC_URL="${URL}/vnc.html?autoconnect=true&password=$VNC_PASS"
                echo "[$(date)] 🌍 CODESPACE URL: $VNC_URL"
            else
                echo "[$(date)] ⚠️  Waiting for Codespace URL assignment..."
            fi
            
            # Also start cloudflared as backup
            cloudflared tunnel --no-autoupdate --url http://localhost:8080 &>>"$LOG" &
            CF_PID=$!
        else
            # Local setup with cloudflared only
            cloudflared tunnel --no-autoupdate --url http://localhost:8080 &>>"$LOG" &
            CF_PID=$!
            
            # Wait for cloudflared URL
            for i in {1..30}; do
                sleep 2
                URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG" 2>/dev/null | tail -n1 || true)
                [[ -n "$URL" ]] && break
            done
            if [[ -n "$URL" ]]; then
                VNC_URL="${URL}/vnc.html?autoconnect=true&password=$VNC_PASS"
                echo "[$(date)] 🌍 CLOUDFLARE URL: $VNC_URL"
            fi
        fi
        
        # Watchdog loop
        while docker ps | grep -q "$CONTAINER" && ([[ ! in_codespace ]] || kill -0 $CF_PID 2>/dev/null || true); do
            sleep 30
            # Refresh keep-alive
            touch ~/.keepalive
        done
        
        echo "[$(date)] Container or tunnel died - respawning in 10s..."
        cleanup
        sleep 10
    done
}

# Run main function
main "$@"