# PaaS Project (Proxmox VE + Terraform): Progress Report

Module: Virtualisation et Cloud. Goal: a mini-Heroku where the user gives a GitHub URL and the platform creates a VM, clones the repo, runs the app and returns `http://<VM-IP>`.

**Architecture:** Web interface → Terraform (`main.tf`) → Proxmox VE (clones a template, starts the VM) → cloud-init (IP, user, SSH key) → git clone + install + run → URL.

---

## 1. Checklist

| Phase | Title | Status |
|---|---|---|
| 0 | Check the environment (VMware, nested virtualization, Proxmox reachable) | ✅ |
| 1 | Network and Proxmox preparation (web access, cluster quorum, internet, DNS) | ✅ |
| 2 | Create the cloud-init template (Debian 12 + QEMU guest agent) | ✅ |
| 3 | User and API token for Terraform | 🔄 user and roles ✅, token: run the command in README |
| 4 | Install Terraform on Windows + SSH key | ⬜ commands in README |
| 5 | Write `main.tf` (provider, VM resource, `started`/`on_boot`, cloud-init) | ✅ written (`terraform/`), to validate with `terraform plan` |
| 6 | Provisioning (SSH, git, dependencies, nginx/Node/Python, clone) | ✅ written (`scripts/deploy.sh`) |
| 7 | Test with a public GitHub repo | ⬜ to run |
| 8 | Web interface and backend (form, Deploy button, destroy) | ✅ written (`backend/`), to run |
| 9 | Final verification, screenshots, summary for the professor | ⬜ screenshot list in README |

---

## 2. Environment

| Item | Value |
|---|---|
| Host | Windows PC, VMware Workstation |
| Proxmox VM | VMware tab "Debian 12.x 64-bit" (2 CPUs, 2 GB RAM, 2 × 20 GB disks) |
| Proxmox VE | 9.2.2, kernel 7.0.2-6-pve, node `pve3` |
| Cluster | `c1` (pve1 and pve2 belong to classmates and are offline; they were not modified) |
| Proxmox web UI | `https://192.168.29.10:8006` |
| VMware network | VMnet8 (NAT), subnet `192.168.29.0/24`, gateway `192.168.29.2`, DHCP `.128` to `.254` |
| Windows on VMnet8 | `192.168.29.1` |
| Storages on pve3 | `local` (dir), `local-lvm` (lvmthin), `Est1` (zfspool) |
| Existing VM | VM 100 (not ours, not a template, left untouched) |
| Template | VM 9000 `debian-template` |

---

## 3. What was done

### Phase 0: nested virtualization

**Problem:** VMware showed "Virtualized AMD-V/RVI is not supported on this platform".

**Cause:** `VirtualizationBasedSecurityStatus = 2` (Memory Integrity / VBS running), which keeps AMD-V for Windows itself.

**Fix:**
1. Windows Security → Device security → Core isolation → **Memory integrity: Off**, then a full restart.
2. Check in PowerShell (Admin):
   ```powershell
   Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard | Select-Object VirtualizationBasedSecurityStatus, SecurityServicesRunning
   ```
   Result: `0 {0}`.
3. VMware → VM Settings → Processors → "Virtualize AMD-V/RVI" ticked.
4. In the Proxmox console:
   ```bash
   egrep -c '(vmx|svm)' /proc/cpuinfo   # result: 2
   pveversion                            # pve-manager/9.2.2
   ```

> To do after the project: turn Memory integrity back on in Windows Security.

**Console login problem:** the numeric keypad (NumLock off) sent `Insert` instead of digits. Using the top-row digits fixed the root login.

### Phase 1: cluster and network

**Cluster quorum:** `pvecm status` showed `Quorate: No` (1 of 3 votes), which blocks VM operations. Fix:

```bash
pvecm expected 1
pvecm status | grep -E "Quorate|Total votes|Expected votes"   # Quorate: Yes
```

> This setting is temporary. If pve3 reboots while pve1 and pve2 are offline, run `pvecm expected 1` again.

**Network:** pve3 had IP `10.174.21.10` and gateway `10.174.21.172` (another network), so there was no internet. The adapter was moved from VMnet0 (bridged) to **VMnet8 (NAT)**. `/etc/network/interfaces` was edited (backup at `/etc/network/interfaces.bak`):

```
auto vmbr0
iface vmbr0 inet static
        address 192.168.29.10/24
        gateway 192.168.29.2
        bridge-ports nic0
        bridge-stp off
        bridge-fd 0
        up ip addr add 10.174.21.10/24 dev vmbr0
```

The old address `10.174.21.10` is kept on the bridge because the cluster configuration refers to it, and `/etc/hosts` was left unchanged. Applied with:

```bash
ifreload -a
ip -4 addr show vmbr0
ping -c 2 192.168.29.2
ping -c 2 8.8.8.8
```

**DNS** (backup at `/etc/resolv.conf.bak`):

```bash
printf "search local\nnameserver 192.168.29.2\nnameserver 8.8.8.8\n" > /etc/resolv.conf
ping -c 2 cloud.debian.org
```

### Phase 2: cloud-init template (VM 9000)

1. The Debian 12 cloud image was downloaded in the web interface (pve3 → local → Import → Download from URL):
   `https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2`
   It lands in `/var/lib/vz/import/` (about 332 MiB).
2. VM creation and disk import:
   ```bash
   qm create 9000 --name debian-template --memory 512 --cores 1 --cpu host --net0 virtio,bridge=vmbr0 --ostype l26 --scsihw virtio-scsi-single --agent enabled=1
   qm set 9000 --scsi0 local-lvm:0,import-from=/var/lib/vz/import/debian-12-genericcloud-amd64.qcow2
   ```
3. Boot order, cloud-init drive and serial console:
   ```bash
   qm set 9000 --boot order=scsi0
   qm set 9000 --ide2 local-lvm:cloudinit
   qm set 9000 --serial0 socket --vga serial0
   ```
4. Temporary first boot to install the guest agent:
   ```bash
   qm set 9000 --ciuser debian --cipassword 'TempPass' --ipconfig0 ip=dhcp
   qm start 9000
   qm terminal 9000
   ```
   Inside the VM (user `debian`):
   ```bash
   sudo apt update
   sudo apt install -y qemu-guest-agent
   sudo systemctl start qemu-guest-agent
   systemctl status qemu-guest-agent --no-pager   # active (running)
   ```
5. Cleanup inside the VM, then shutdown:
   ```bash
   sudo apt clean
   sudo passwd -l debian
   sudo cloud-init clean --logs
   sudo truncate -s 0 /etc/machine-id
   sudo poweroff
   ```
6. Conversion to a template:
   ```bash
   qm set 9000 --delete cipassword
   qm template 9000
   qm config 9000     # template: 1, scsi0: local-lvm:base-9000-disk-0
   ```

Final template configuration: `agent: enabled=1`, `boot: order=scsi0`, `ide2` cloud-init drive, `serial0: socket`, `vga: serial0`, `ciuser: debian`, `ipconfig0: ip=dhcp`, `template: 1`.

### Phase 3: Terraform user and API token (in progress)

```bash
pveum user add terraform@pve --comment "Terraform automation"
pveum acl modify / --users terraform@pve --roles PVEVMAdmin,PVEDatastoreUser,PVESDNUser,PVEAuditor
pveum acl list
```

Result: four rows for `terraform@pve` on `/` (PVEAuditor, PVESDNUser, PVEVMAdmin, PVEDatastoreUser).

**Next command (token creation):**

```bash
pveum user token add terraform@pve terraform-token --privsep 0 --comment "Token for Terraform"
pveum user token list terraform@pve
```

> The token secret is shown **only once**. Save the `full-tokenid` (`terraform@pve!terraform-token`) and the `value` in a local file outside any Git repository, and never share the secret.

---

### Phases 5, 6 and 8: code written

- **Provider:** `bpg/proxmox` (actively maintained, supports Proxmox VE 9), authenticated with the API token.
- **VM:** linked clone of template 9000 on `pve3` (`local-lvm`), 1 core, 512 MB RAM, 6 GB disk, `started = true`, `on_boot = true`, tags `paas` and `terraform`.
- **cloud-init:** static IP `192.168.29.x/24` (outside the DHCP range), gateway `192.168.29.2`, DNS, user `debian` with the Windows SSH public key.
- **Provisioning:** a separate `terraform_data` resource uploads `scripts/deploy.sh` over SSH and runs it: swap, git, nginx, detection of Node.js / Python / static site, systemd service, nginx reverse proxy on port 80, HTTP check.
- **Web interface:** Node.js + Express backend; each deployment is a Terraform workspace with its own VM ID (211, 212, …) and IP (.61, .62, …); jobs run one at a time, maximum two apps at the same time; live logs and a Destroy button.

## 4. Problems met and solutions

| Problem | Cause | Solution |
|---|---|---|
| AMD-V/RVI popup in VMware | Memory Integrity (VBS) running | Turned off Memory integrity and restarted Windows |
| "Login incorrect" in the console | NumLock off on the keypad, so `Insert` was sent | Typed digits with the top row |
| Web shell stayed black | Terminal helper error in the browser shell | Used the VMware console, later the web shell worked again |
| `Quorate: No`, "Bulk start" task stuck | 1 of 3 cluster votes online | `pvecm expected 1` |
| No internet on pve3 | IP and gateway of another network | Moved to VMnet8 NAT, `192.168.29.10/24`, gateway `192.168.29.2` |
| Name resolution failure | `resolv.conf` pointed to `10.174.21.172` | DNS set to `192.168.29.2` and `8.8.8.8` |
| `print: command not found` | Typo (`print` instead of `printf`) | Re-ran with `printf` |

---

## 5. Important notes

- **Do not remove pve1 and pve2** from the cluster: they are classmates' nodes. Only the vote count on pve3 was changed.
- **VM 100** is not part of this project and was not modified.
- After a reboot of pve3, check quorum with `pvecm status` and re-run `pvecm expected 1` if needed.
- Memory is limited (2 GB for the whole Proxmox VM), so deployed VMs must stay small.
- Disk space is limited (`Est1` about 11 GB free, `local-lvm` about 7 GB free).

---

## 6. Remaining work

1. **Phase 3:** create the API token and save it safely.
2. **Phase 4:** install Terraform on Windows (`terraform version`).
3. **Phase 5:** write `main.tf` (provider, clone of template 9000, `started = true`, `on_boot`, cloud-init user and SSH key, `repo_url` variable), then `terraform init` and `terraform plan`.
4. **Phase 6:** provisioning over SSH (git, web server or runtime, `git clone`, start the app).
5. **Phase 7:** `terraform apply` with a public GitHub repo, check `http://<VM-IP>`, then `terraform destroy`.
6. **Phase 8:** web interface and backend.
7. **Phase 9:** final tests, screenshots and summary for the professor.
