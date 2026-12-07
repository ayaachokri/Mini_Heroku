# Mini-PaaS: Proxmox VE + Terraform

Give it a public GitHub URL. The platform clones the `debian-template` (VM 9000) on `pve3`, configures it with cloud-init, clones the repo, installs and starts the app behind nginx, and gives back `http://<VM-IP>`.

```
Browser (backend/public)  ──POST /api/deployments──►  Node.js backend (backend/server.js)
                                                          │ one Terraform workspace per app
                                                          ▼
                                           terraform apply (terraform/main.tf, bpg/proxmox)
                                                          │ Proxmox API + token
                                                          ▼
                     Proxmox pve3: linked clone of template 9000, start, on_boot
                                                          │ cloud-init: static IP, user debian, SSH key
                                                          ▼
                     SSH provisioner → scripts/deploy.sh: git clone, install, systemd + nginx :80
                                                          ▼
                                              http://192.168.29.<x>
```

## Project layout

| Path | Role |
|---|---|
| `terraform/main.tf` | Provider, the VM resource (clone, `started`, `on_boot`, cloud-init), SSH provisioning |
| `terraform/variables.tf` | All settings (repo URL, VM ID, IP, RAM, disk, SSH key paths) |
| `terraform/outputs.tf` | `app_url`, `vm_ip`, `ssh_command` |
| `scripts/deploy.sh` | Runs inside the VM: swap, git, detects Node/Python/static, systemd service, nginx |
| `backend/server.js` | API and job queue that runs Terraform (one workspace per deployment) |
| `backend/public/` | Web interface: form, Deploy button, status, logs, Destroy button |
| `control-vm/` | Terraform config + setup script for the control VM that hosts the web interface (VM 200, `.50`) |
| `sample-app/` | Tiny Node.js app you can push to GitHub to test |
| `secrets/` | Holds the API token file (ignored by Git) |

## Addressing plan

| Item | Value |
|---|---|
| Network | VMnet8 NAT `192.168.29.0/24`, gateway `.2`, DHCP `.128`–`.254` |
| Control VM (web interface) | VM `200`, `http://192.168.29.50:8080` |
| CLI test (Phase 7) | VM `201`, IP `192.168.29.51` |
| Web interface deployments | VM `211`, `212`, … with IPs `.61`, `.62`, … (max 2 at a time because of the 2 GB RAM) |

Static IPs are outside the DHCP range, so the IP is known before the VM starts and the backend can show the URL right away.

---

## Runbook

All Windows commands are for **PowerShell**. Unzip the project to a folder without spaces, for example `C:\paas-project`.

### Before each session: Proxmox quorum

On pve3 (web shell or VMware console):

```bash
pvecm status | grep Quorate     # if "No":
pvecm expected 1
```

### Phase 3: API token (on pve3)

```bash
pveum user token add terraform@pve terraform-token --privsep 0 --comment "Token for Terraform"
```

Copy the `value` immediately (it is shown only once). The full token string Terraform needs is:

```
terraform@pve!terraform-token=<value>
```

Save it in `C:\paas-project\secrets\proxmox_api_token.txt` (one line, Notepad is fine). The `secrets` folder is in `.gitignore`.

### Phase 4: Terraform and SSH key (Windows)

```powershell
winget install --id Hashicorp.Terraform -e
# close and reopen PowerShell, then:
terraform version
```

If `winget` is not available: download the Windows AMD64 zip from developer.hashicorp.com/terraform/install, extract `terraform.exe` to `C:\terraform`, and add `C:\terraform` to the user `Path`.

SSH key (press **Enter** three times, with **no passphrase**, because Terraform cannot use a protected key):

```powershell
ssh-keygen -t ed25519
dir $env:USERPROFILE\.ssh      # id_ed25519 and id_ed25519.pub
```

### Phase 5: check the configuration

```powershell
cd C:\paas-project\terraform
$env:TF_VAR_proxmox_api_token = Get-Content ..\secrets\proxmox_api_token.txt
terraform init
terraform validate
terraform plan -var "repo_url=https://github.com/cloudacademy/static-website-example"
```

The plan should show `2 to add` (`proxmox_virtual_environment_vm.app` and `terraform_data.deploy`).

### Phases 6 and 7: first real deployment (CLI)

```powershell
terraform apply -var "repo_url=https://github.com/cloudacademy/static-website-example"
# type yes
```

It takes about 2 to 5 minutes. The end of the output shows `[paas] DONE` and `app_url = "http://192.168.29.51"`. Open that URL in the Windows browser. Check in the Proxmox UI: VM `201 paas-app` is running, with tags `paas` and `terraform`.

Useful checks:

```powershell
terraform output
ssh debian@192.168.29.51
#   inside the VM:  systemctl status nginx ; sudo journalctl -u paas-app -n 50
```

Test a Node.js app too (good for a screenshot), then destroy:

```powershell
terraform apply -var "repo_url=https://github.com/heroku/node-js-getting-started"
terraform destroy -var "repo_url=https://github.com/heroku/node-js-getting-started"
```

Changing `repo_url` on an existing VM re-runs only the deploy step (the same VM gets the new app). **Always run `terraform destroy` before using the web interface**, because RAM is limited.

### Phase 8: web interface

```powershell
cd C:\paas-project\backend
npm install
npm start
```

Open `http://localhost:8080`. The badge at the top right must say `Terraform vX · token OK`. Paste a GitHub URL, click **Deploy**, follow the logs live, open the URL when the status is `running`, then click **Destroy**.

The backend runs one Terraform job at a time and allows two deployed apps at the same time (`MAX_ACTIVE`, can be changed with `$env:MAX_ACTIVE=1`).

### Phase 8 (variant): web interface on its own VM (control VM)

The backend can run on a dedicated VM instead of Windows. `control-vm/` creates **VM 200 `paas-control`** at `192.168.29.50`, installs Terraform, Node.js and the backend, and starts it as the `paas-backend` service.

```powershell
# 1. free the RAM first: destroy the CLI test VM if it still exists
cd C:\paas-project\terraform
terraform destroy -var "repo_url=https://github.com/cloudacademy/static-website-example"

# 2. create the control VM (5 to 10 minutes the first time)
cd C:\paas-project\control-vm
$env:TF_VAR_proxmox_api_token = Get-Content ..\secrets\proxmox_api_token.txt
terraform init
terraform apply
```

At the end: `[control] DONE` and `web_interface = "http://192.168.29.50:8080"`. Open it from Windows and deploy from there. Apps get VM IDs `211`, `212`, … and IPs `.61`, `.62`, …. Because the control VM uses 512 MB, only **one** app at a time is allowed (`max_active`).

How it works: the control VM has its own SSH key, which cloud-init puts on every app VM, and your Windows key is added too, so `ssh debian@192.168.29.61` still works from Windows. The API token is copied to `~/paas/secrets/` on the control VM (mode 600).

Useful commands:

```powershell
ssh debian@192.168.29.50
#   sudo systemctl status paas-backend
#   sudo journalctl -u paas-backend -f
```

After changing the backend or Terraform files on Windows, run `terraform apply` again in `control-vm/`: only the files and setup are re-run, the VM is kept.

### Phase 9: screenshots for the report

1. `terraform version`, and `pveum user token list terraform@pve` (without the secret)
2. `terraform plan` output
3. End of `terraform apply` with `[paas] DONE` and `app_url`
4. Proxmox UI: VM 201 running, Summary tab showing the IP (guest agent)
5. The deployed site in the browser at `http://192.168.29.51`
6. Web interface: form, a deployment in `deploying` with logs, then `running` with its URL
7. The app opened from the web interface
8. After **Destroy**: VM gone from Proxmox, status `destroyed`

---

## How the app type is detected (`scripts/deploy.sh`)

| Repo contains | What happens |
|---|---|
| `package.json` with a `start` script | `npm install`, `npm start` as the `paas-app` systemd service, nginx proxies port 80 to the app |
| `package.json` with only `build` | `npm run build`, nginx serves `dist/`, `build/` or `out/` |
| `requirements.txt` / `app.py` / `main.py` | Python venv, `pip install -r requirements.txt`, `python app.py` as a service, nginx proxy |
| `index.html` (anywhere up to 3 levels) | nginx serves the folder directly |

The script finds the port the app really listens on (it compares `ss -ltn` before and after start), so apps that ignore `$PORT` (for example Flask on 5000, or the Heroku sample on 5006) still work. You can force it with `-var "app_port=8000"` or the Advanced field in the web interface. A 1 GB swap file is created because the VM only has 512 MB of RAM.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `401 authentication failure` / `no such token` | Check the token file: one line, `terraform@pve!terraform-token=<value>`, and that the token was created with `--privsep 0` |
| `403 Permission check failed` | On pve3: `pveum acl list` must show the 4 roles of `terraform@pve` on `/` |
| Apply stuck at "waiting for the QEMU agent" | Add `-var "use_guest_agent=false"` (the IP is static, so the agent is optional) |
| `cluster not ready - no quorum` | `pvecm expected 1` on pve3 |
| SSH `timeout` in the provisioner | From Windows: `ping 192.168.29.51`. In the Proxmox console of the VM, check `ip a`. Make sure the key has no passphrase |
| `npm install` killed / very slow | Normal on 512 MB, the swap helps. For a heavy app: `-var "memory_mb=768"` (only one app at a time then) |
| `can't lock file ... lock-201.conf` | Wait a few seconds and run `terraform apply` again |
| Deploy step failed but the VM exists | Fix the cause and run the same `terraform apply` again: only `terraform_data.deploy` is re-run |
| Web interface shows `failed` | Click **Logs**, then **Destroy** to free the VM ID and IP |

## Security notes

- The token secret is never written in a `.tf` file: it comes from `TF_VAR_proxmox_api_token` or `secrets/proxmox_api_token.txt`, and `.gitignore` excludes `secrets/`, `*.tfvars` and the state files.
- Only `https://github.com/<owner>/<repo>` URLs are accepted (checked by the backend, by a Terraform `validation`, and again in `deploy.sh`) because the URL ends up in a shell command.
- The backend has no login: run it only on your PC for the demo.
- After the project: turn **Memory integrity** back on in Windows Security.
