# Jaringan terisolasi tanpa akses keluar (pengganti security group)
resource "docker_network" "private" {
  name     = "${var.project}-private"
  internal = true
}