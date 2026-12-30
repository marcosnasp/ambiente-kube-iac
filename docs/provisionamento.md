# Provisionamento do laboratório Kubernetes

Documento explicando como o ambiente é provisionado, por que cada decisão técnica existe e como operar ou diagnosticar o laboratório.

> Para uma versão mais longa, com conceitos básicos de IaC, OpenTofu, Docker, Ansible e Kubernetes explicados desde o início, veja [`guia-completo-provisionamento.md`](guia-completo-provisionamento.md).

## Visão geral

O laboratório sobe um cluster Kubernetes completo dentro de containers Docker, sem máquinas virtuais e sem interface gráfica. Cada nó é um container Debian 13 com `systemd` próprio, `containerd` e os componentes do Kubernetes.

```text
Host Linux (Docker)
└── rede Docker k8s-lab (172.30.0.0/24)
    ├── k8s-lab-control-plane  172.30.0.10  control-plane + etcd
    ├── k8s-lab-worker-1       172.30.0.21  worker
    └── k8s-lab-worker-2       172.30.0.22  worker
```

- Orquestrador do host: **Docker**
- Provisionamento de infraestrutura: **OpenTofu** (`kreuzwerker/docker` + `hashicorp/local`)
- Configuração dos nós: **Ansible** via conexão `community.docker.docker` (executa comandos com `docker exec`, sem SSH)
- Kubernetes: **v1.38.0**, instalado com **kubeadm**
- Runtime de containers: **containerd** 1.7.24 (Debian)
- CNI: **Flannel** v0.29.0, pod CIDR `10.244.0.0/16`
- Service CIDR: `10.96.0.0/12`

Para entender em detalhes cada interface e faixa de IP de um nó (com a saída real do `ip addr` do `worker-1`), veja [`rede-e-atribuicao-de-ips.md`](rede-e-atribuicao-de-ips.md).

## Estrutura do repositório

```text
infra/
  versions.tf                   versões de OpenTofu e providers
  variables.tf                  variáveis (worker_count, subnet, rede, imagem)
  main.tf                       recursos Docker, volumes, containers e inventário
  outputs.tf                    saída com IPs dos nós e endpoint da API
  templates/hosts.ini.tftpl     template do inventário Ansible
  docker/Dockerfile             imagem Debian 13 com systemd para os nós
ansible/
  ansible.cfg                   configuração do Ansible
  inventory/group_vars/all.yml  versões do Kubernetes, repo apt e Flannel
  inventory/hosts.ini           inventário gerado pelo OpenTofu (não versionar)
  playbooks/site.yml            playbook principal (common, control-plane, workers, verificação)
  roles/common/                 preparação comum a todos os nós
    files/registry-ca.crt       CA pública do registry local (não versionar chaves privadas)
    templates/hosts.toml.j2     configuração TLS do registry para o containerd
  roles/control_plane/          kubeadm init, kube-proxy, Flannel e join token
  roles/worker/                 kubeadm join
docs/
  provisionamento.md            este documento
```

## Fluxo de provisionamento

### 1. Infraestrutura com OpenTofu (`infra/`)

```bash
cd infra
tofu init
tofu apply -auto-approve
```

O `tofu apply` cria, nesta ordem lógica:

1. **Rede Docker `k8s-lab`** com subnet `172.30.0.0/24` e gateway `.1`.
2. **Imagem `k8s-lab-node:debian13`** construída a partir de `infra/docker/Dockerfile`. O hash do Dockerfile dispara rebuild quando ele muda.
3. **Um volume Docker por nó** (`k8s-lab-<nó>-containerd`) montado em `/var/lib/containerd`.
4. **Containers dos nós**:
   - `k8s-lab-control-plane` em `cidrhost(subnet, 10)` → `172.30.0.10`
   - `k8s-lab-worker-N` em `cidrhost(subnet, 20 + N)` → `172.30.0.21`, `.22`, ...
   - `privileged = true`, `cgroupns_mode = "private"`, `restart = "unless-stopped"`
   - mounts: `resolv.conf` real do host (ro), `/lib/modules` (ro), `/run` (tmpfs), `/run/lock` (tmpfs), `/var/lib/containerd` (volume)
5. **Inventário Ansible** `ansible/inventory/hosts.ini` via `local_file`, gerado com os IPs reais e `ansible_connection=community.docker.docker`.

O Dockerfile dos nós:

- parte de `debian:trixie-slim`;
- aplica `apt-get upgrade -y` e instala apenas `systemd`, `dbus`, `python3`, `python3-apt`, `iproute2`, `procps` e `kmod`;
- remove symlinks de units desnecessárias e mascara units que não funcionam dentro de container (`systemd-remount-fs`, `dev-hugepages.mount`, `sys-fs-fuse-connections.mount`, `systemd-sysusers`, `systemd-firstboot`);
- usa `STOPSIGNAL SIGRTMIN+3` e inicia `/lib/systemd/systemd` como PID 1.

#### Vulnerabilidades residuais da imagem base

O scan do Docker Hub para `debian:trixie-slim` (25/12/2026) acusa 2 críticas e 2 altas:

- `CVE-2026-151128` e `CVE-2026-151129` (críticas): `Module::Load` do Perl;
- `CVE-2026-148636` (alta): `CPAN::Meta::YAML` do Perl;
- `CVE-2026-159452` (alta): SQLite (`libsqlite3-0`).

O Debian 13 (`trixie`) ainda não publicou pacotes corrigidos para essas CVEs; o `apt-get upgrade -y` do Dockerfile passa a aplicá-los assim que saírem. A imagem não instala o pacote `perl` completo, só `perl-base` (exigido pelo `dpkg`), e os módulos `Module::Load` e `CPAN::Meta::YAML` não existem no filesystem: o scanner atribui as CVEs do source package `perl` ao `perl-base` mesmo assim. O `libsqlite3-0` é dependência de `util-linux` e `python3` e não é exposto diretamente pelo cluster.

Para incorporar correções depois de uma atualização do Debian:

```bash
docker pull debian:trixie-slim
cd infra
tofu apply -replace=docker_image.node
```

Depois, rode o Ansible novamente (`cd ../ansible && ansible-playbook playbooks/site.yml`), pois os nós são recriados.

### 2. Preparação comum dos nós (`roles/common`)

Aplicada a todos os hosts do grupo `k8s`:

1. Instala pacotes base: `containerd`, `iptables`, `conntrack`, `socat`, `ethtool`, `ca-certificates`.
2. Carrega e persiste módulos `overlay` e `br_netfilter`.
3. Persiste e aplica sysctls:
   - `net.ipv4.ip_forward = 1`
   - `net.bridge.bridge-nf-call-iptables = 1`
   - `net.bridge.bridge-nf-call-ip6tables = 1`
4. Configura o containerd para o registry local com TLS:
   - cria `/etc/containerd/certs.d/{{ registry_host }}`;
   - copia a CA pública `files/registry-ca.crt` para `ca.crt`;
   - renderiza `hosts.toml` com `server = "https://{{ registry_host }}"`, `capabilities = ["pull", "resolve"]` e `ca` apontando para o `ca.crt`;
   - mudanças em `ca.crt` ou `hosts.toml` notificam `Restart containerd` e `Restart kubelet`.
5. Gera `/etc/containerd/config.toml` a partir de `containerd config default` com:
   - `SystemdCgroup = true`
   - `sandbox_image = "registry.k8s.io/pause:3.10.2"`
   - `bin_dir = "/opt/cni/bin"`
   - `config_path = "/etc/containerd/certs.d"` na seção de registry do CRI
   - se o arquivo mudar, notifica handlers `Restart containerd` e `Restart kubelet`.
6. Adiciona o repositório apt oficial do Kubernetes (`https://pkgs.k8s.io/core:/stable:/v1.38/deb/`) com keyring em `/etc/apt/keyrings/`.
7. Instala versões fixas `kubelet`, `kubeadm` e `kubectl` (`1.38.0-1.1`) e as coloca em `hold`.

Os valores de versão, URLs e endereço do registry (`registry_host` e `registry_scheme`) ficam em `ansible/inventory/group_vars/all.yml`.

### 3. Control plane (`roles/control_plane`)

Executado apenas no grupo `control_plane`:

1. Renderiza `/root/kubeadm-config.yaml` com:
   - `InitConfiguration` v1beta4 com `advertiseAddress: {{ node_ip }}` e CRI socket `unix:///run/containerd/containerd.sock`;
   - `ClusterConfiguration` com Kubernetes v1.38.0, `controlPlaneEndpoint: "{{ node_ip }}:6443"`, `podSubnet: 10.244.0.0/16` e `serviceSubnet: 10.96.0.0/12`;
   - `KubeletConfiguration` com `cgroupDriver: systemd` e `failSwapOn: false`.
2. Roda `kubeadm init --config /root/kubeadm-config.yaml --ignore-preflight-errors=Swap,SystemVerification`. A task usa `creates: /etc/kubernetes/admin.conf`, então não roda de novo em reexecuções.
3. Copia `/etc/kubernetes/admin.conf` para `/root/.kube/config`.
4. Desativa o tuning de sysctls `nf_conntrack_*` do kube-proxy no ConfigMap `kube-system/kube-proxy` (`maxPerCore: 0`, `min: 0`) e reinicia o DaemonSet se houve mudança.
5. Aplica o manifesto do Flannel v0.29.0.
6. Gera o comando de join com `kubeadm token create --print-join-command` e salva como fato `worker_join_command` para os workers.

### 4. Workers (`roles/worker`)

Executado no grupo `workers`:

- roda o comando de join gerado pelo control plane com `--cri-socket unix:///run/containerd/containerd.sock --ignore-preflight-errors=Swap,SystemVerification`;
- usa `creates: /etc/kubernetes/kubelet.conf`, portanto só executa em nós ainda não integrados.

### 5. Verificação (`site.yml`)

- `kubectl wait --for=condition=Ready node --all --timeout=300s`
- imprime `kubectl get nodes -o wide`.

## Decisões técnicas e motivos

| Decisão | Motivo |
|---------|--------|
| Containers Debian com `systemd` em vez de VMs | Provisionamento leve e rápido para laboratório sem libvirt/QEMU. |
| `privileged = true` | Necessário para `containerd`, `kubelet`, iptables, kernel modules e CNI dentro do nó. |
| `cgroupns_mode = "private"` | Com cgroup namespace do host, o kubelet enxerga caminhos de cgroup diferentes dos que o containerd cria (`kubepods.slice`), causando loop de recriação de pods. |
| Volume Docker em `/var/lib/containerd` | O rootfs do container é overlayfs; usar overlayfs como snapshotter do containerd dentro dele falha. O volume fica em ext4 do host. |
| `cgroupDriver: systemd` no kubelet e `SystemdCgroup = true` no containerd | O Debian 13 usa systemd como gerenciador de cgroups; ambos precisam concordar. |
| `failSwapOn: false` e ignorar `Swap` | O swap do host fica ativo e visível dentro dos containers. Em produção Kubernetes exige swap desligado (ou configuração específica). |
| Ignorar `SystemVerification` | O kernel do host não expõe `/proc/config.gz`, então o preflight de verificação de kernel do kubeadm falha dentro do container. |
| `bin_dir = "/opt/cni/bin"` no containerd | O Flannel instala seu binário em `/opt/cni/bin`; o caminho default do Debian (`/usr/lib/cni`) não contém o plugin `flannel`. |
| `resolv.conf` real do host montado nos nós | O DNS embutido do Docker (`127.0.0.11`) é interpretado dentro do network namespace dos pods como loopback, e o CoreDNS detecta loop e entra em CrashLoop. Usar `/run/systemd/resolve/resolv.conf` (ou `/etc/resolv.conf`) evita isso. |
| Desativar sysctls do kube-proxy | `/proc/sys/net/netfilter/nf_conntrack_max` não é gravável dentro do container; o kube-proxy falha ao iniciar se tentar ajustar. |
| Ansible via `community.docker.docker` | Não exige SSH nem chaves nos containers; usa o socket/CLI do Docker do host e `docker exec`. |
| Inventário gerado pelo OpenTofu | Mantém IPs e topologia em uma única fonte de verdade; mudar `worker_count` atualiza o inventário automaticamente. |

## Operação do dia a dia

### Reexecutar configuração

```bash
cd ansible
ansible-playbook playbooks/site.yml
```

O playbook é idempotente: reexecuções não recriam o cluster e devem terminar com `changed=0`. Handlers só disparam se o `config.toml`, a CA ou o `hosts.toml` do registry no containerd mudarem.

### Alterar número de workers

```bash
cd infra
tofu apply -auto-approve -var="worker_count=3"
cd ../ansible
ansible-playbook playbooks/site.yml
```

O worker novo ganha container, volume, IP (`172.30.0.23`) e entrada no inventário; o join roda apenas nele.

Reduzir `worker_count` remove o container/volume do worker excedente, mas o objeto `Node` correspondente continua no cluster Kubernetes. Em laboratório, o normal é recriar o ambiente do zero (`tofu destroy` + `tofu apply` + playbook).

### Acessar o cluster

```bash
docker exec k8s-lab-control-plane kubectl get nodes
docker exec k8s-lab-control-plane kubectl get pods -A -o wide
```

Para usar `kubectl` no host:

```bash
docker exec k8s-lab-control-plane cat /etc/kubernetes/admin.conf > ~/.kube/k8s-lab.config
export KUBECONFIG=~/.kube/k8s-lab.config
kubectl get nodes
```

### Implantar uma imagem local (exemplo `hello-go:latest`)

Imagens do Docker do host não aparecem automaticamente no containerd dos nós. O passo a passo para importar a imagem nos workers, criar Deployment/Service, testar, atualizar e remover está em [`implantar-imagem-local-hello-go.md`](implantar-imagem-local-hello-go.md).

### Registry local com HTTPS

O registry local fica no projeto Docker Compose separado `docker-compose-repo/registry` (fora deste repositório), conectado à rede Docker `k8s-lab` em `https://172.30.0.2:5000` e publicado no host apenas em `https://localhost:5000`.

- `roles/common` instala a CA pública em `/etc/containerd/certs.d/172.30.0.2:5000/ca.crt`, gera o `hosts.toml` com `server = "https://172.30.0.2:5000"` e define `config_path = "/etc/containerd/certs.d"` no `config.toml` dos três nós.
- A CA pública versionada neste repositório é `ansible/roles/common/files/registry-ca.crt`. As chaves privadas (`ca.key` e `server.key`) e o certificado do servidor ficam apenas no projeto do registry, fora deste repositório.
- O Docker do host confia na CA via `/etc/docker/certs.d/localhost:5000/ca.crt` e `/etc/docker/certs.d/172.30.0.2:5000/ca.crt` (configuração do host, fora do repositório).
- Publicar imagem: `docker tag hello-go:latest localhost:5000/hello-go:latest` e `docker push localhost:5000/hello-go:latest`.
- No Deployment: `image: 172.30.0.2:5000/hello-go:latest` com `imagePullPolicy: IfNotPresent`.
- Fluxo completo, atualização e problemas comuns: [`implantar-imagem-local-hello-go.md`](implantar-imagem-local-hello-go.md).

### Destruir

```bash
cd infra
tofu destroy -auto-approve
```

Remove containers, rede, volumes, imagem e o inventário gerado.

## Diagnóstico e problemas comuns

```bash
# estado dos nós e pods
docker exec k8s-lab-control-plane kubectl get nodes -o wide
docker exec k8s-lab-control-plane kubectl get pods -A -o wide

# eventos recentes
docker exec k8s-lab-control-plane kubectl get events -A --sort-by=.lastTimestamp

# logs de componentes
docker exec k8s-lab-control-plane journalctl -u kubelet --no-pager | tail -100
docker exec k8s-lab-control-plane journalctl -u containerd --no-pager | tail -100

# containers/CRI dentro do nó
docker exec k8s-lab-control-plane ctr -n k8s.io tasks ls
docker exec k8s-lab-control-plane crictl ps 2>/dev/null || true

# logs de pods do sistema
docker exec k8s-lab-control-plane kubectl -n kube-system logs daemonset/kube-proxy
docker exec k8s-lab-control-plane kubectl -n kube-flannel logs daemonset/kube-flannel-ds
docker exec k8s-lab-control-plane kubectl -n kube-system logs deployment/coredns
```

Problemas já conhecidos e onde olhar:

- **Pods recriados em loop / `SandboxChanged`**: cgroup namespace ou caminho de cgroups errado; conferir `cgroupns_mode` e `/proc/self/cgroup` dentro do nó.
- **`kube-proxy` em CrashLoop com `nf_conntrack_max: permission denied`**: task de desativação dos sysctls não aplicou ou ConfigMap não foi recarregado.
- **CoreDNS com `plugin/loop`**: `resolv.conf` do nó aponta para `127.0.0.11` ou outro resolver loopback; conferir mount em `/etc/resolv.conf`.
- **Flannel com `subnet.env: no such file or directory`**: Flannel não conseguiu falar com a API; normalmente é sintoma de kube-proxy quebrado (sem regras para o Service `kubernetes`).
- **`--ignore-preflight-errors`**: se rodar `kubeadm` manualmente, os erros de `Swap` e `SystemVerification` são esperados neste ambiente.

## Limitações e avisos

- Ambiente de **laboratório local**, não de produção: containers privilegiados, control plane único (sem HA) e credenciais administrativas dentro dos containers.
- O `.gitignore` exclui estado/cache do OpenTofu, inventário gerado, `.env`, `*.tfvars` e chaves privadas (`*.key`, `*.pem`, etc.). O lock `infra/.terraform.lock.hcl` e a CA pública `ansible/roles/common/files/registry-ca.crt` são versionados; chaves privadas do registry ficam fora deste repositório.
- A API Kubernetes não é publicada em porta do host; o acesso é pelo container ou por `kubectl port-forward`/rede Docker.
- O estado do cluster (incluindo etcd em `/var/lib/etcd` e certificados em `/etc/kubernetes`) fica no rootfs do container, não em volume. Se um container for recriado pelo OpenTofu, o cluster daquele nó é perdido e deve ser recriado; os volumes preservam apenas `/var/lib/containerd`.
- O swap do host permanece ligado; isso é aceitável para estudo, mas divergente de um cluster produtivo.
- O caminho de DNS real depende do host: se `/run/systemd/resolve/resolv.conf` não existir, é usado `/etc/resolv.conf`. Em hosts com stub `127.0.0.53` sem arquivo de resolved real, ajuste o local em `infra/main.tf`.
- O registry local usa TLS com CA própria do lab. A `ca.key` e a `server.key` ficam fora deste repositório, em `docker-compose-repo/registry`, e nunca devem ser copiadas para os nós. O certificado do servidor expira em 825 dias; renove antes do vencimento e redistribua a CA se ela mudar.
- `hello-go:latest` é uma tag mutável: com `imagePullPolicy: IfNotPresent`, um nó que já tem a imagem em cache não baixa uma nova versão da mesma tag. Para atualizações previsíveis, publique tags versionadas (ex.: `hello-go:v2`).

## Links para aprendizado

### OpenTofu e IaC

- OpenTofu — documentação oficial: https://opentofu.org/docs/
- OpenTofu — primeiros passos: https://opentofu.org/docs/intro/
- Linguagem HCL: https://opentofu.org/docs/language/syntax/configuration/
- Provider Docker (`kreuzwerker/docker`): https://registry.terraform.io/providers/kreuzwerker/docker/latest/docs

### Ansible

- Ansible — documentação oficial: https://docs.ansible.com/ansible/latest/
- Playbooks e roles: https://docs.ansible.com/ansible/latest/playbook_guide/index.html
- Connection plugin `community.docker.docker`: https://docs.ansible.com/ansible/latest/collections/community/docker/docker_connection.html
- Módulos `ansible.builtin`: https://docs.ansible.com/ansible/latest/collections/ansible/builtin/index.html

### Kubernetes e kubeadm

- Instalar kubeadm, kubelet e kubectl: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
- Criar cluster com kubeadm: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/create-cluster-kubeadm/
- Referência da configuração do kubeadm (v1beta4): https://kubernetes.io/docs/reference/config-api/kubeadm-config.v1beta4/
- Referência da configuração do kubelet (v1beta1): https://kubernetes.io/docs/reference/config-api/kubelet-config.v1beta1/
- Cgroups no Kubernetes: https://kubernetes.io/docs/concepts/architecture/cgroups/
- Services e virtual IPs (kube-proxy): https://kubernetes.io/docs/reference/networking/virtual-ips/
- Tutorial básico do Kubernetes: https://kubernetes.io/docs/tutorials/kubernetes-basics/
- Cheat sheet do kubectl: https://kubernetes.io/docs/reference/kubectl/cheatsheet/
- Diagnóstico de cluster: https://kubernetes.io/docs/tasks/debug/debug-cluster/

### Containerd, CNI e DNS

- Containerd — configuração do plugin CRI: https://github.com/containerd/containerd/blob/main/docs/cri/config.md
- Flannel — repositório e documentação: https://github.com/flannel-io/flannel
- CoreDNS — documentação: https://coredns.io/
- CoreDNS — plugin `loop`: https://coredns.io/plugins/loop/

### Docker e Linux

- Docker — documentação: https://docs.docker.com/
- Docker — redes: https://docs.docker.com/engine/network/
- systemd — manual: https://www.freedesktop.org/software/systemd/man/latest/systemd.html

### Alternativas e comparação

- kind (Kubernetes em Docker): https://kind.sigs.k8s.io/
- minikube: https://minikube.sigs.k8s.io/docs/
- k3s (Kubernetes leve): https://docs.k3s.io/
