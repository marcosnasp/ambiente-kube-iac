variable "network_name" {
  description = "Docker network name for the lab"
  type        = string
  default     = "k8s-lab"
}

variable "subnet" {
  description = "Subnet used by the lab network"
  type        = string
  default     = "172.30.0.0/24"
}

variable "worker_count" {
  description = "Number of worker nodes"
  type        = number
  default     = 2

  validation {
    condition     = var.worker_count >= 1 && var.worker_count <= 10
    error_message = "worker_count must be between 1 and 10."
  }
}

variable "node_image" {
  description = "Image name for the Debian node image"
  type        = string
  default     = "k8s-lab-node:debian13"
}
