###############################################################################
# Control VM: hosts the Mini-PaaS web interface + backend + Terraform.
# Run ONCE from Windows:  cd control-vm ; terraform init ; terraform apply
# Then open http://192.168.29.50:8080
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
  api_token = var.proxmox_api_token
  insecure  = true
}

locals {
  ip      = "192.168.29.${var.ip_suffix}"
  root    = "${path.module}/.."
  pub_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

resource "proxmox_virtual_environment_vm" "control" {
  name            = "paas-control"
  description     = "Mini-PaaS control VM: web interface, backend and Terraform"
  tags            = ["paas", "control"]
  node_name       = "pve3"
  vm_id           = var.vm_id
  started         = true
  on_boot         = true
  stop_on_destroy = true

  clone {
    vm_id = 9000
    full  = false
  }

  agent {
    enabled = var.use_guest_agent
    timeout = "5m"
  }

  cpu {
    cores = 1
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 8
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
    datastore_id = "local-lvm"
    interface    = "ide2"
    ip_config {
      ipv4 {
        address = "${local.ip}/24"
        gateway = "192.168.29.2"
      }
    }
    dns {
      servers = ["192.168.29.2", "8.8.8.8"]
    }
    user_account {
      username = "debian"
      keys     = [local.pub_key]
    }
  }
}

resource "terraform_data" "setup" {
  triggers_replace = [
    proxmox_virtual_environment_vm.control.id,
    filesha256("${local.root}/backend/server.js"),
    filesha256("${local.root}/terraform/main.tf"),
    filesha256("${local.root}/terraform/variables.tf"),
    filesha256("${local.root}/scripts/deploy.sh"),
    filesha256("${path.module}/control-setup.sh"),
  ]

  connection {
    type        = "ssh"
    host        = local.ip
    user        = "debian"
    private_key = file(pathexpand(var.ssh_private_key_path))
    timeout     = "5m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo cloud-init status --wait > /dev/null 2>&1 || true",
      "mkdir -p ~/paas/terraform ~/paas/scripts ~/paas/backend/public ~/paas/secrets",
    ]
  }

  # Only the source files (not the Windows .terraform folder, state or node_modules)
  provisioner "file" {
    source      = "${local.root}/terraform/main.tf"
    destination = "/home/debian/paas/terraform/main.tf"
  }
  provisioner "file" {
    source      = "${local.root}/terraform/variables.tf"
    destination = "/home/debian/paas/terraform/variables.tf"
  }
  provisioner "file" {
    source      = "${local.root}/terraform/outputs.tf"
    destination = "/home/debian/paas/terraform/outputs.tf"
  }
  provisioner "file" {
    source      = "${local.root}/scripts/deploy.sh"
    destination = "/home/debian/paas/scripts/deploy.sh"
  }
  provisioner "file" {
    source      = "${local.root}/backend/server.js"
    destination = "/home/debian/paas/backend/server.js"
  }
  provisioner "file" {
    source      = "${local.root}/backend/package.json"
    destination = "/home/debian/paas/backend/package.json"
  }
  provisioner "file" {
    source      = "${local.root}/backend/public/"
    destination = "/home/debian/paas/backend/public"
  }
  provisioner "file" {
    content     = trimspace(var.proxmox_api_token)
    destination = "/home/debian/paas/secrets/proxmox_api_token.txt"
  }
  provisioner "file" {
    content     = local.pub_key
    destination = "/home/debian/paas/secrets/windows_key.pub"
  }
  provisioner "file" {
    source      = "${path.module}/control-setup.sh"
    destination = "/tmp/control-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sed -i 's/\\r$//' /tmp/control-setup.sh ~/paas/scripts/deploy.sh",
      "chmod +x /tmp/control-setup.sh",
      "sudo MAX_ACTIVE=${var.max_active} /tmp/control-setup.sh",
    ]
  }
}

output "web_interface" {
  value = "http://${local.ip}:8080"
}

output "ssh_command" {
  value = "ssh debian@${local.ip}"
}
