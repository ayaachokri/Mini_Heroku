variable "proxmox_endpoint" {
  type    = string
  default = "https://192.168.29.10:8006/"
}

variable "proxmox_api_token" {
  description = "terraform@pve!terraform-token=<secret> (TF_VAR_proxmox_api_token). Also copied to the control VM so its backend can run Terraform."
  type        = string
  sensitive   = true
}

variable "vm_id" {
  type    = number
  default = 200
}

variable "ip_suffix" {
  type    = number
  default = 50
}

variable "memory_mb" {
  type    = number
  default = 512
}

variable "max_active" {
  description = "Apps deployed at the same time from the web interface (the host only has 2 GB RAM)"
  type        = number
  default     = 1
}

variable "use_guest_agent" {
  type    = bool
  default = true
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "ssh_private_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519"
}
