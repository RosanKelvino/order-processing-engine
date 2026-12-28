output "network" {
  value = docker_network.private.name
}

output "volume" {
  value = docker_volume.backup.name
}