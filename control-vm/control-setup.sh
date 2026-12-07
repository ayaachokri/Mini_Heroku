#!/usr/bin/env bash
# Runs as root on the control VM: installs Terraform + Node.js and starts the
# Mini-PaaS backend as a systemd service on port 8080.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
U=debian
H=/home/$U
P=$H/paas
MAX_ACTIVE="${MAX_ACTIVE:-1}"
log() { echo "[control] $*"; }

# Swap (512 MB RAM + terraform + npm)
if ! swapon --show | grep -q /swapfile; then
  log "creating a 1 GB swap file"
  fallocate -l 1G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=1024
  chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q /swapfile /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

log "installing base packages, Node.js and npm"
apt-get update -y -q
apt-get install -y -q curl gnupg ca-certificates git nodejs npm python3

if ! command -v terraform >/dev/null; then
  log "installing Terraform from the HashiCorp apt repository"
  curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor --yes -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
  echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com bookworm main" \
    > /etc/apt/sources.list.d/hashicorp.list
  apt-get update -y -q
  apt-get install -y -q terraform
fi
log "$(terraform version | head -n1), node $(node -v)"

# SSH key used by the backend's Terraform to reach the app VMs
if [[ ! -f $H/.ssh/id_ed25519 ]]; then
  log "creating the control VM SSH key"
  sudo -u $U mkdir -p $H/.ssh
  sudo -u $U ssh-keygen -t ed25519 -N "" -f $H/.ssh/id_ed25519 -C "paas-control" >/dev/null
fi

# The Windows key is also put on app VMs, so you can still "ssh debian@<app-ip>" from Windows
python3 - "$P" <<'EOF'
import json, sys
p = sys.argv[1]
key = open(f"{p}/secrets/windows_key.pub").read().strip()
json.dump({"extra_ssh_keys": [key]}, open(f"{p}/terraform/extra.auto.tfvars.json", "w"))
EOF

chown -R $U:$U "$P"
chmod 700 "$P/secrets"
chmod 600 "$P/secrets/proxmox_api_token.txt"

log "npm install (backend)"
sudo -u $U -H bash -c "cd $P/backend && npm install --omit=dev --no-audit --no-fund"

log "terraform init (downloads the Proxmox provider)"
sudo -u $U -H bash -c "cd $P/terraform && terraform init -input=false -no-color" | tail -n 3

cat > /etc/systemd/system/paas-backend.service <<EOF
[Unit]
Description=Mini-PaaS web interface and backend
After=network-online.target
Wants=network-online.target

[Service]
User=$U
WorkingDirectory=$P/backend
Environment=HOME=$H
Environment=PORT=8080
Environment=MAX_ACTIVE=$MAX_ACTIVE
ExecStart=/usr/bin/node server.js
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable paas-backend >/dev/null 2>&1
systemctl restart paas-backend
sleep 3

CODE=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/api/health || true)
log "backend health check: $CODE"
IP=$(hostname -I | awk '{print $1}')
log "DONE: web interface at http://$IP:8080"
