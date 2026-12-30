resource "docker_network" "lab" {
  name = var.network_name

  ipam_config {
    subnet  = var.subnet
    gateway = cidrhost(var.subnet, 1)
  }
}

resource "docker_image" "node" {
  name = var.node_image

  build {
    context    = "${path.module}/docker"
    dockerfile = "Dockerfile"
  }

  triggers = {
    dockerfile_sha = filesha256("${path.module}/docker/Dockerfile")
  }
}

locals {
  nodes = merge(
    { "control-plane" = cidrhost(var.subnet, 10) },
    { for i in range(var.worker_count) : "worker-${i + 1}" => cidrhost(var.subnet, 21 + i) }
  )

  resolv_conf = fileexists("/run/systemd/resolve/resolv.conf") ? "/run/systemd/resolve/resolv.conf" : "/etc/resolv.conf"
}

resource "docker_volume" "containerd" {
  for_each = local.nodes
  name     = "k8s-lab-${each.key}-containerd"
}

resource "docker_container" "node" {
  for_each = local.nodes

  name          = "k8s-lab-${each.key}"
  hostname      = each.key
  image         = docker_image.node.image_id
  privileged    = true
  cgroupns_mode = "private"
  restart       = "unless-stopped"

  networks_advanced {
    name         = docker_network.lab.name
    ipv4_address = each.value
  }

  # Bind host's real resolv.conf; Docker's embedded 127.0.0.11 loops with CoreDNS.
  mounts {
    target    = "/etc/resolv.conf"
    source    = local.resolv_conf
    type      = "bind"
    read_only = true
  }

  mounts {
    target    = "/lib/modules"
    source    = "/lib/modules"
    type      = "bind"
    read_only = true
  }

  mounts {
    target = "/run"
    type   = "tmpfs"
  }

  mounts {
    target = "/run/lock"
    type   = "tmpfs"
  }

  # Backing store on a Docker volume (host ext4) so containerd's overlayfs
  # snapshotter is not nested on the container's own overlayfs root.
  mounts {
    target = "/var/lib/containerd"
    source = docker_volume.containerd[each.key].name
    type   = "volume"
  }
}

resource "local_file" "inventory" {
  filename = "${path.module}/../ansible/inventory/hosts.ini"

  content = templatefile("${path.module}/templates/hosts.ini.tftpl", {
    control_plane    = "k8s-lab-control-plane"
    control_plane_ip = local.nodes["control-plane"]
    workers = {
      for name, ip in local.nodes : "k8s-lab-${name}" => ip
      if name != "control-plane"
    }
  })

  file_permission = "0644"
  depends_on      = [docker_container.node]
}
