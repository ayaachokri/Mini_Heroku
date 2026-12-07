output "vm_id" {
  value = proxmox_virtual_environment_vm.app.vm_id
}

output "vm_name" {
  value = proxmox_virtual_environment_vm.app.name
}

output "vm_ip" {
  value = local.vm_ip
}

output "app_url" {
  description = "Open this in the browser"
  value       = "http://${local.vm_ip}"
}

output "ssh_command" {
  value = "ssh debian@${local.vm_ip}"
}
