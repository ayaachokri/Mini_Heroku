###############################################################################
# Proxmox connection
###############################################################################
variable "proxmox_endpoint" {
  description = "Proxmox VE API URL"
  type        = string
  default     = "https://192.168.29.10:8006/"
}

variable "proxmox_api_token" {
  description = "API token: terraform@pve!terraform-token=<secret>. Set it with the TF_VAR_proxmox_api_token environment variable, never in a file that goes to Git."
  type        = string
  sensitive   = true
}

variable "proxmox_node" {
  type    = string
  default = "pve3"
}

variable "template_id" {
  description = "ID of the cloud-init template (debian-template)"
  type        = number
  default     = 9000
}

variable "datastore" {
  description = "Storage for the clone disk and the cloud-init drive (must be the template's storage for a linked clone)"
  type        = string
  default     = "local-lvm"
}

###############################################################################
# The application
###############################################################################
variable "repo_url" {
  description = "Public GitHub repository to deploy, e.g. https://github.com/user/repo"
  type        = string

  validation {
    condition     = can(regex("^https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?(\\.git)?/?$", var.repo_url))
    error_message = "repo_url must look like https://github.com/<owner>/<repo>."
  }
}

variable "app_name" {
  description = "Short name used for the VM name (paas-<app_name>)"
  type        = string
  default     = "app"

  validation {
    condition     = can(regex("^[a-z0-9-]{1,30}$", var.app_name))
    error_message = "app_name: lowercase letters, digits and dashes only (max 30)."
  }
}

variable "app_port" {
  description = "Port the app listens on inside the VM. 0 = detect it automatically."
  type        = number
  default     = 0
}

###############################################################################
# VM size and addressing (the Proxmox host only has 2 GB RAM)
###############################################################################
variable "vm_id" {
  description = "Proxmox VM ID of the deployed VM"
  type        = number
  default     = 201
}

variable "ip_suffix" {
  description = "Last byte of the static IP. Keep it outside the VMware DHCP range (.128-.254), e.g. 50-99."
  type        = number
  default     = 51

  validation {
    condition     = var.ip_suffix >= 20 && var.ip_suffix <= 120
    error_message = "ip_suffix must be between 20 and 120 (outside the DHCP range and away from .1, .2 and .10)."
  }
}

variable "network_prefix" {
  type    = string
  default = "192.168.29"
}

variable "gateway" {
  type    = string
  default = "192.168.29.2"
}

variable "dns_servers" {
  type    = list(string)
  default = ["192.168.29.2", "8.8.8.8"]
}

variable "cores" {
  type    = number
  default = 1
}

variable "memory_mb" {
  type    = number
  default = 512
}

variable "disk_gb" {
  type    = number
  default = 6
}

variable "use_guest_agent" {
  description = "Let Terraform talk to the QEMU guest agent. Set to false if apply hangs at 'waiting for the agent'."
  type        = bool
  default     = true
}

###############################################################################
# SSH key used by cloud-init and by the provisioner
###############################################################################
variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "ssh_private_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519"
}

variable "extra_ssh_keys" {
  description = "Other public keys allowed to log in (e.g. the Windows key when Terraform runs on the control VM)"
  type        = list(string)
  default     = []
}
