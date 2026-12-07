###############################################################################
# Mini-PaaS: one GitHub repo -> one Proxmox VM -> http://<VM-IP>
#
# 1. Clone template 9000 (debian-template) as a linked clone on pve3
# 2. cloud-init sets a static IP, the user "debian" and our SSH public key
# 3. Terraform connects over SSH, uploads scripts/deploy.sh and runs it:
#    git clone + install dependencies + start the app behind nginx on port 80
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.80.0"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token # "terraform@pve!terraform-token=<secret>"
  insecure  = true                  # self-signed certificate of the lab Proxmox
}

locals {
  vm_ip       = "${var.network_prefix}.${var.ip_suffix}"
  ssh_pub_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

# --------------------------------------------------------------------------
# The VM
# --------------------------------------------------------------------------
resource "proxmox_virtual_environment_vm" "app" {
  name        = "paas-${var.app_name}"
  description = "Mini-PaaS deployment of ${var.repo_url} (managed by Terraform)"
  tags        = ["paas", "terraform"]
  node_name   = var.proxmox_node
  vm_id       = var.vm_id

  started         = true # start the VM right after the clone
  on_boot         = true # start it again when pve3 reboots
  stop_on_destroy = true # hard stop on destroy instead of waiting for a shutdown

  clone {
    vm_id = var.template_id # 9000 = debian-template
    full  = false           # linked clone: almost no extra disk space
  }

  agent {
    enabled = var.use_guest_agent
    timeout = "5m"
  }

  cpu {
    cores = var.cores
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = var.datastore
    interface    = "scsi0"
    size         = var.disk_gb # cloud-init grows the root partition at boot
  }

  network_device {
    bridge = "vmbr0"
    model  = "virtio"
  }

  serial_device {}

  vga {
    type = "serial0"
  }

  operating_system {
    type = "l26"
  }

  initialization {
    datastore_id = var.datastore
    interface    = "ide2"

    ip_config {
      ipv4 {
        address = "${local.vm_ip}/24"
        gateway = var.gateway
      }
    }

    dns {
      servers = var.dns_servers
    }

    user_account {
      username = "debian"
      keys     = concat([local.ssh_pub_key], var.extra_ssh_keys)
    }
  }
}

# --------------------------------------------------------------------------
# Provisioning: kept in its own resource so that a failed deploy does not
# destroy the VM (re-run "terraform apply" to retry only this step).
# --------------------------------------------------------------------------
resource "terraform_data" "deploy" {
  triggers_replace = [
    proxmox_virtual_environment_vm.app.id,
    var.repo_url,
    var.app_port,
    filesha256("${path.module}/../scripts/deploy.sh"),
  ]

  connection {
    type        = "ssh"
    host        = local.vm_ip
    user        = "debian"
    private_key = file(pathexpand(var.ssh_private_key_path))
    timeout     = "5m"
  }

  provisioner "file" {
    source      = "${path.module}/../scripts/deploy.sh"
    destination = "/tmp/deploy.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "echo '[paas] waiting for cloud-init to finish...'",
      "sudo cloud-init status --wait > /dev/null 2>&1 || true",
      "sed -i 's/\\r$//' /tmp/deploy.sh", # in case the file got Windows line endings
      "chmod +x /tmp/deploy.sh",
      "sudo /tmp/deploy.sh '${var.repo_url}' '${var.app_port}' '${local.vm_ip}'",
    ]
  }
}
