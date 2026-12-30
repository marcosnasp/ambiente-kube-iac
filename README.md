# Kubernetes lab IaC

Laboratório Kubernetes local em containers Docker Debian 13 (sem GUI): 1 control-plane + N workers, Kubernetes v1.38.0, containerd, kubeadm e Flannel CNI. Provisionamento com OpenTofu e configuração com Ansible (conexão via `docker exec`, sem SSH).

## Pré-requisitos

- Docker em execução e acessível pelo usuário atual (sem `sudo`)
- OpenTofu >= 1.8
- Ansible + collection `community.docker`

```bash
ansible-galaxy collection install community.docker
```

DNS: os containers usam o `resolv.conf` real do host (`/run/systemd/resolve/resolv.conf` com fallback para `/etc/resolv.conf`). O DNS embutido do Docker (`127.0.0.11`) faz loop com o CoreDNS.

## Estrutura

```text
infra/     OpenTofu: rede, imagem, containers, volumes containerd, inventário
ansible/   Playbooks, roles e group_vars
docs/      Documentação detalhada do provisionamento e links de estudo
```

Documentação do provisionamento:

- Índice da documentação: [`docs/README.md`](docs/README.md)
- Referência técnica: [`docs/provisionamento.md`](docs/provisionamento.md)
- Guia completo para iniciantes (IaC, OpenTofu, Docker, Ansible e Kubernetes): [`docs/guia-completo-provisionamento.md`](docs/guia-completo-provisionamento.md)
- Como rodar uma imagem Docker local no cluster (`hello-go:latest`) e usar o registry local com HTTPS: [`docs/implantar-imagem-local-hello-go.md`](docs/implantar-imagem-local-hello-go.md)
- Rede e atribuição de IPs no laboratório (interfaces do `worker-1`, pods, Flannel/VXLAN e Services): [`docs/rede-e-atribuicao-de-ips.md`](docs/rede-e-atribuicao-de-ips.md)

## Deploy

```bash
cd infra
tofu init
tofu apply -auto-approve

cd ../ansible
ansible-playbook playbooks/site.yml
```

O inventário `ansible/inventory/hosts.ini` é gerado pelo OpenTofu.

## Acesso ao cluster

Copie o kubeconfig do control-plane ou execute `kubectl` direto no container:

```bash
docker exec k8s-lab-control-plane cat /etc/kubernetes/admin.conf > ~/.kube/k8s-lab.config
export KUBECONFIG=~/.kube/k8s-lab.config

# ou sem kubeconfig local
docker exec k8s-lab-control-plane kubectl get nodes
```

## Teste rápido

```bash
docker exec k8s-lab-control-plane bash -lc '
kubectl create deployment nginx --image=nginx:stable-alpine --replicas=2
kubectl expose deployment nginx --port=80
kubectl rollout status deployment/nginx --timeout=120s
kubectl get pods -o wide -l app=nginx
kubectl run smoke --rm -i --restart=Never --image=busybox:1.36 -- \
  wget -qO- http://nginx | head -n 2
kubectl delete service/nginx deployment/nginx
'
```

## Variáveis (OpenTofu)

Edite `infra/variables.tf` ou use `-var`:

| Variável       | Padrão                  | Descrição                       |
|----------------|-------------------------|---------------------------------|
| `worker_count` | `2`                     | Número de workers (1 a 10)      |
| `subnet`       | `172.30.0.0/24`         | Subnet da rede Docker do lab    |
| `network_name` | `k8s-lab`               | Nome da rede Docker             |
| `node_image`   | `k8s-lab-node:debian13` | Nome da imagem dos nós          |

Versões e manifestos ficam em `ansible/inventory/group_vars/all.yml`.

## Destruir

```bash
cd infra
tofu destroy -auto-approve
```

## Notas

- Swap do host é mantido; kubeadm/kubelet sobem com `failSwapOn: false` e `Swap,SystemVerification` ignorados nos preflights.
- `/var/lib/containerd` de cada nó fica em volume Docker ext4 (overlayfs aninhado no rootfs do container falha).
- Containers usam `cgroupns_mode = "private"` para o kubelet enxergar `/sys/fs/cgroup/kubepods.slice`.
- kube-proxy tem o tuning de sysctls `nf_conntrack_*` desativado (`maxPerCore: 0`, `min: 0`), pois `/proc/sys/net/netfilter` não é gravável no container.
- Pacotes Kubernetes ficam em `hold`; os nós usam Debian 13 e systemd.
