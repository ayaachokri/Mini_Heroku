#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Mini-PaaS provisioning script, run as root inside the new VM by Terraform.
#   usage: deploy.sh <github-url> [app-port|0] [vm-ip]
#
# Detects the kind of project and runs it behind nginx on port 80:
#   - Node.js  (package.json)            -> npm install + npm start (systemd)
#                                           or npm run build + static files
#   - Python   (requirements.txt/app.py) -> venv + pip install + python app (systemd)
#   - Static   (index.html)              -> served directly by nginx
# -----------------------------------------------------------------------------
set -euo pipefail

REPO_URL="${1:?usage: deploy.sh <github-url> [port] [ip]}"
APP_PORT="${2:-0}"
VM_IP="${3:-$(hostname -I | awk '{print $1}')}"
APP_DIR=/opt/app
APP_USER=debian
SERVICE=paas-app
export DEBIAN_FRONTEND=noninteractive

log() { echo "[paas] $*"; }

# Only accept a plain GitHub URL (it ends up in shell commands)
if ! [[ "$REPO_URL" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/?$ ]]; then
  log "ERROR: invalid repository URL: $REPO_URL"; exit 1
fi
[[ "$APP_PORT" =~ ^[0-9]+$ ]] || APP_PORT=0

# --- 1. Swap: the VM only has 512 MB of RAM (npm/pip need more) -------------
if ! swapon --show | grep -q /swapfile; then
  log "creating a 1 GB swap file"
  fallocate -l 1G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=1024
  chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q /swapfile /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# --- 2. Base packages ---------------------------------------------------------
log "installing git, nginx, curl"
apt-get update -y -q
apt-get install -y -q git nginx curl ca-certificates

# --- 3. Clone the repository -------------------------------------------------
log "cloning $REPO_URL"
systemctl stop "$SERVICE" 2>/dev/null || true
rm -rf "$APP_DIR"
git clone --depth 1 "$REPO_URL" "$APP_DIR"
chown -R "$APP_USER:$APP_USER" "$APP_DIR"
cd "$APP_DIR"

# --- 4. Detect the project type ----------------------------------------------
TYPE=static
if [[ -f package.json ]]; then
  TYPE=node
elif [[ -f requirements.txt || -f app.py || -f main.py || -f server.py || -f wsgi.py ]]; then
  TYPE=python
fi
log "detected project type: $TYPE"

STATIC_ROOT=""   # set when nginx serves files directly
START_CMD=""     # set when a process must run behind nginx
DEFAULT_PORT=0

find_index_dir() {  # first folder that contains index.html
  for d in "$@"; do
    [[ -f "$APP_DIR/$d/index.html" ]] && { echo "$APP_DIR/$d"; return; }
  done
  local f; f=$(find "$APP_DIR" -maxdepth 3 -name index.html -not -path '*/node_modules/*' | head -n1)
  [[ -n "$f" ]] && dirname "$f"
}

as_app() { sudo -u "$APP_USER" -H bash -c "cd '$APP_DIR' && $*"; }

case "$TYPE" in
  node)
    log "installing Node.js and npm"
    apt-get install -y -q nodejs npm
    log "node $(node -v), npm $(npm -v)"
    log "npm install (can take a few minutes)"
    as_app "npm install --no-audit --no-fund"
    KIND=$(node -e '
      const p = require("./package.json"); const s = p.scripts || {};
      if (s.start) console.log("start");
      else if (s.build) console.log("build");
      else console.log("main:" + (p.main || ""));')
    if [[ "$KIND" == start ]]; then
      START_CMD="/usr/bin/npm start"; DEFAULT_PORT=3000
    elif [[ "$KIND" == build ]]; then
      log "no start script, running npm run build (static front-end)"
      as_app "npm run build"
      STATIC_ROOT=$(find_index_dir dist build out public)
    else
      ENTRY="${KIND#main:}"
      for f in "$ENTRY" server.js app.js index.js; do
        [[ -n "$f" && -f "$f" ]] && { START_CMD="/usr/bin/node $f"; break; }
      done
      DEFAULT_PORT=3000
      [[ -z "$START_CMD" ]] && STATIC_ROOT=$(find_index_dir . public)
    fi
    ;;

  python)
    log "installing Python venv"
    apt-get install -y -q python3 python3-venv python3-pip
    as_app "python3 -m venv .venv"
    if [[ -f requirements.txt ]]; then
      log "pip install -r requirements.txt"
      as_app ".venv/bin/pip install --no-cache-dir -r requirements.txt"
    fi
    for f in app.py main.py server.py wsgi.py run.py; do
      [[ -f "$f" ]] && { START_CMD="$APP_DIR/.venv/bin/python $f"; break; }
    done
    DEFAULT_PORT=5000
    [[ -z "$START_CMD" ]] && STATIC_ROOT=$(find_index_dir . static public)
    ;;

  static)
    STATIC_ROOT=$(find_index_dir . public docs site dist build)
    ;;
esac

# --- 5. Start the app as a systemd service ------------------------------------
if [[ -n "$START_CMD" ]]; then
  RUN_PORT=$APP_PORT; [[ "$RUN_PORT" == 0 ]] && RUN_PORT=$DEFAULT_PORT
  log "starting the app: $START_CMD (PORT=$RUN_PORT)"
  BEFORE=$(ss -ltnH | awk '{print $4}' | sed 's/.*://' | sort -u)

  cat > /etc/systemd/system/$SERVICE.service <<EOF
[Unit]
Description=Mini-PaaS application ($REPO_URL)
After=network-online.target
Wants=network-online.target

[Service]
User=$APP_USER
WorkingDirectory=$APP_DIR
Environment=PORT=$RUN_PORT
Environment=HOST=0.0.0.0
Environment=NODE_ENV=production
Environment=PYTHONUNBUFFERED=1
ExecStart=$START_CMD
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now $SERVICE

  # Find the port the app really listens on (many apps ignore $PORT)
  if [[ "$APP_PORT" == 0 ]]; then
    for _ in $(seq 1 60); do
      sleep 2
      NEW=$(ss -ltnH | awk '{print $4}' | sed 's/.*://' | sort -u | comm -13 <(echo "$BEFORE") - | grep -vxE '22|80' | head -n1 || true)
      [[ -n "$NEW" ]] && { APP_PORT=$NEW; break; }
      systemctl is-active --quiet $SERVICE || { log "the app stopped, last logs:"; journalctl -u $SERVICE -n 40 --no-pager; exit 1; }
    done
    if [[ "$APP_PORT" == 0 ]]; then
      log "WARNING: no listening port detected, using $RUN_PORT"; APP_PORT=$RUN_PORT
    fi
  fi
  log "the app listens on port $APP_PORT"
fi

# --- 6. nginx on port 80 ------------------------------------------------------
if [[ -n "$START_CMD" ]]; then
  cat > /etc/nginx/sites-available/paas <<EOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    client_max_body_size 20m;

    location / {
        proxy_pass http://127.0.0.1:$APP_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 120s;
    }
}
EOF
else
  [[ -z "$STATIC_ROOT" ]] && STATIC_ROOT=$APP_DIR
  log "serving static files from $STATIC_ROOT"
  chmod -R o+rX "$APP_DIR"; chmod o+x /opt
  cat > /etc/nginx/sites-available/paas <<EOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    root $STATIC_ROOT;
    index index.html index.htm;
    autoindex on;

    location / {
        try_files \$uri \$uri/ =404;
    }
    location ~ /\.git { deny all; }
}
EOF
fi
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/paas /etc/nginx/sites-enabled/paas
nginx -t
systemctl enable nginx >/dev/null 2>&1
systemctl restart nginx

# --- 7. Check -----------------------------------------------------------------
CODE=000
for _ in $(seq 1 15); do
  CODE=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/ || true)
  [[ "$CODE" =~ ^(2|3) ]] && break
  sleep 2
done
log "HTTP check on port 80: $CODE"
log "DONE: application available at http://$VM_IP"
