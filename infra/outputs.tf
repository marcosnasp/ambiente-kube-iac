output "nodes" {
  description = "Lab node names and IPs"
  value = {
    for name, ip in local.nodes : "k8s-lab-${name}" => ip
  }
}

output "api_endpoint" {
  description = "Kubernetes API endpoint"
  value       = "https://${local.nodes["control-plane"]}:6443"
}
