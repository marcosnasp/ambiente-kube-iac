# Guia completo do provisionamento para iniciantes

Este guia explica, do zero, como este laboratório Kubernetes foi construído. Ele cobre os conceitos de **IaC**, **OpenTofu**, **Docker**, **Ansible** e **Kubernetes**, ligando cada conceito aos arquivos reais do repositório.

Se você nunca usou uma dessas ferramentas, comece lendo as seções conceituais e depois acompanhe o passo a passo do provisionamento.

## Sumário

1. [O que estamos construindo](#1-o-que-estamos-construindo)
2. [Conceitos básicos](#2-conceitos-básicos)
3. [Mapa do repositório](#3-mapa-do-repositório)
4. [História do provisionamento em ordem](#4-história-do-provisionamento-em-ordem)
5. [Detalhando o OpenTofu](#5-detalhando-o-opentofu)
6. [Detalhando o Dockerfile dos nós](#6-detalhando-o-dockerfile-dos-nós)
7. [Detalhando o Ansible](#7-detalhando-o-ansible)
8. [O que o kubeadm faz](#8-o-que-o-kubeadm-faz)
9. [Rede do laboratório](#9-rede-do-laboratório)
10. [Por que cada decisão técnica existe](#10-por-que-cada-decisão-técnica-existe)
11. [Operando o laboratório](#11-operando-o-laboratório)
12. [Diagnóstico para iniciantes](#12-diagnóstico-para-iniciantes)
13. [Limitações e segurança](#13-limitações-e-segurança)
14. [Exercícios sugeridos](#14-exercícios-sugeridos)
15. [Links para aprender mais](#15-links-para-aprender-mais)
16. [Glossário](#16-glossário)

---

## 1. O que estamos construindo

O objetivo é ter um cluster Kubernetes funcionando na sua máquina Linux, sem interface gráfica e sem máquinas virtuais, para estudo.

O cluster tem:

- **1 nó control-plane**: o cérebro do cluster. Guarda o estado (etcd), recebe comandos pela API e decide onde os aplicativos rodam.
- **N workers** (2 por padrão): os nós que executam os aplicativos.
- **Rede própria entre os nós** (`172.30.0.0/24`).
- **Rede própria para os pods** (`10.244.0.0/16`), criada pelo Flannel.
- **Rede de Services** (`10.96.0.0/12`), usada pelos IPs virtuais dos serviços do Kubernetes.

Cada "nó" do cluster não é uma máquina virtual: é um **container Docker** rodando Debian 13 com `systemd`. Dentro dele rodam `containerd` (runtime de containers dos pods), `kubelet`, `kube-proxy` e os demais componentes.

```text
Sua máquina Linux
│
├── Docker
│   ├── rede Docker "k8s-lab" (172.30.0.0/24)
│   │   ├── container local-registry (172.30.0.2) — registry HTTPS (projeto separado)
│   │   ├── container k8s-lab-control-plane (172.30.0.10)
│   │   │   ├── systemd
│   │   │   ├── kubelet
│   │   │   ├── containerd
│   │   │   └── pods do control plane (etcd, apiserver, scheduler, controller-manager)
│   │   ├── container k8s-lab-worker-1 (172.30.0.21)
│   │   │   └── kubelet + containerd + kube-proxy + pods da aplicação
│   │   └── container k8s-lab-worker-2 (172.30.0.22)
│   │       └── kubelet + containerd + kube-proxy + pods da aplicação
│   └── volumes Docker k8s-lab-<nó>-containerd
│
└── OpenTofu + Ansible (executados no seu usuário, a partir do repositório)
```

A construção é dividida em duas ferramentas:

- **OpenTofu** (pasta `infra/`): cria a infraestrutura — rede, imagem, volumes, containers e inventário.
- **Ansible** (pasta `ansible/`): entra nos containers e configura o Kubernetes.

---

## 2. Conceitos básicos

### 2.1 IaC (Infrastructure as Code)

**IaC** significa "infraestrutura como código". Em vez de criar máquinas clicando em painéis ou rodando comandos soltos, você descreve o que quer em arquivos versionáveis e uma ferramenta aplica essa descrição.

Vantagens:

- **Reprodutibilidade**: qualquer pessoa com os mesmos arquivos consegue recriar o ambiente.
- **Revisão**: mudanças aparecem como diferenças em arquivos, então podem ser revisadas antes de aplicar.
- **Documentação viva**: o código mostra o que existe e por quê.
- **Destruição fácil**: o mesmo código que cria também apaga o ambiente.

Existem duas abordagens comuns:

- **Declarativa**: você diz *o que* quer ("quero 2 workers com IP X"); a ferramenta descobre *como* chegar lá. É o estilo do OpenTofu (e de Kubernetes).
- **Imperativa**: você escreve *o passo a passo* ("instale este pacote, rode este comando"). É mais ou menos o estilo de um playbook Ansible, embora o Ansible também busque idempotência.

**Idempotência** é a propriedade de rodar a mesma automação várias vezes e o resultado continuar correto: se algo já está no estado desejado, nada muda. Neste projeto:

- `tofu apply` duas vezes seguidas não recria recursos sem necessidade.
- `ansible-playbook` duas vezes seguidas termina com `changed=0` (nenhuma mudança).

### 2.2 OpenTofu

OpenTofu é um fork aberto do Terraform, compatível com a linguagem HCL e com providers do Terraform. Um arquivo `.tf` descreve recursos.

Conceitos principais:

- **Provider**: plugin que sabe conversar com um sistema externo. Aqui usamos:
  - `kreuzwerker/docker`: cria redes, imagens, volumes e containers no Docker;
  - `hashicorp/local`: escreve arquivos locais (o inventário do Ansible).
- **Resource**: objeto gerenciado pelo OpenTofu, por exemplo `docker_container.node`.
- **Variable**: valor configurável, como `worker_count`.
- **Local**: valor calculado internamente, como a lista de nós e seus IPs.
- **Output**: informação exibida ao final, como os IPs dos nós e o endpoint da API.
- **State**: arquivo (`terraform.tfstate`) que guarda o mapeamento entre o que está escrito no código e o que existe de verdade no Docker. É por causa dele que o OpenTofu sabe o que já criou e o que precisa alterar ou destruir.
- **templatefile**: Renderiza um arquivo de template com variáveis. Usado para gerar `ansible/inventory/hosts.ini`.

Fluxo de comandos:

```bash
tofu init     # baixa providers necessários e prepara o diretório
tofu validate # valida sintaxe e coerência do código
tofu plan     # mostra o que seria criado/alterado/destruído, sem fazer
tofu apply    # executa o plano
tofu output   # mostra saídas, como IPs e endpoint
tofu destroy  # remove todos os recursos gerenciados
```

### 2.3 Docker, containers, imagens, redes e volumes

Um **container** é um processo isolado com sua própria visão de sistema de arquivos, rede, processos, etc., compartilhando o kernel do Linux com o host. Diferente de uma **VM**, ele não carrega outro kernel.

Conceitos usados neste laboratório:

- **Imagem**: modelo somente leitura para criar containers. Aqui construímos a imagem `k8s-lab-node:debian13`.
- **Container**: instância executando a imagem. Cada nó Kubernetes é um container.
- **Rede Docker**: permite que containers conversem entre si e cria isolamento. A rede `k8s-lab` tem subnet `172.30.0.0/24`.
- **Volume Docker**: armazenamento persistente gerenciado pelo Docker. Cada nó tem um volume montado em `/var/lib/containerd` para guardar imagens e camadas dos containers internos do Kubernetes.
- **Bind mount**: montar um diretório/arquivo do host dentro do container. Usamos para `/lib/modules` e `/etc/resolv.conf`.
- **tmpfs**: armazenamento em memória, usado em `/run` e `/run/lock`.
- **Privileged**: modo que dá ao container poderes amplos no host (semelhante a root total). Necessário aqui para que o nó Kubernetes consiga manipular iptables, cgroups e módulos do kernel. É uma configuração de laboratório, não recomendada para produção.
- **Namespace de cgroup**: cada container pode ver uma árvore de cgroups diferente. Explicamos isso na seção de decisões técnicas.

Comandos úteis para inspecionar:

```bash
docker ps
docker inspect k8s-lab-control-plane
docker exec k8s-lab-control-plane bash -lc 'cat /etc/os-release'
docker stats --no-stream
docker volume ls
docker network inspect k8s-lab
```

### 2.4 Ansible

**Ansible** é uma ferramenta de automação de configuração. Em vez de instalar um agente em cada máquina, ele se conecta usando algum método (SSH, `docker exec`, etc.) e executa tarefas.

Neste projeto usamos a collection `community.docker` e o plugin de conexão `community.docker.docker`. Ele executa comandos dentro dos containers usando o Docker do host, sem SSH.

Conceitos:

- **Inventário (`inventory/hosts.ini`)**: lista de máquinas e grupos. Gerado pelo OpenTofu.
- **Play**: bloco que aplica configuração a um grupo de hosts (ex.: `hosts: workers`).
- **Task**: uma ação, como instalar um pacote ou copiar um arquivo.
- **Module**: implementação de uma ação (`ansible.builtin.apt`, `ansible.builtin.copy`, `ansible.builtin.template`, `ansible.builtin.command`, etc.).
- **Role**: pasta organizada com tarefas, handlers, templates e variáveis padrão. Usamos `common`, `control_plane` e `worker`.
- **Handler**: tarefa especial executada apenas quando notificada por uma mudança, e apenas uma vez no final do play. Aqui: `Restart containerd` e `Restart kubelet`.
- **Facts**: informações coletadas do host (SO, IPs, CPU, memória).
- **Template Jinja2**: arquivo com variáveis (`{{ ... }}`, `{% ... %}`) renderizado para o host.
- **`creates`**: argumento de `ansible.builtin.command` que pula a tarefa se o arquivo indicado já existir. Usado para não rodar `kubeadm init`/`join` de novo.
- **`changed_when`**: diz ao Ansible quando considerar uma tarefa como "mudou" ou não. Útil porque `command` sempre parece "changed" por padrão.
- **`register`**: salva a saída de uma tarefa em uma variável para usar depois.
- **`when`**: executa a tarefa só se uma condição for verdadeira.

Execução:

```bash
cd ansible
ansible-playbook playbooks/site.yml
```

Saída típica:

- `ok`: nada precisou mudar;
- `changed`: algo foi alterado;
- `skipped`: tarefa pulada por condição;
- `fatal`: erro.

### 2.5 Kubernetes (K8s)

Kubernetes é um orquestrador de containers. Ele mantém um **estado desejado** (por exemplo, "quero 2 réplicas do nginx rodando") e tenta continuamente fazer o mundo real se parecer com esse estado.

Conceitos essenciais:

- **Cluster**: conjunto de nós gerenciados juntos.
- **Control plane**: componentes que tomam decisões e guardam o estado:
  - **kube-apiserver**: porta de entrada da API; tudo conversa com ele;
  - **etcd**: banco chave-valor com o estado do cluster;
  - **kube-scheduler**: escolhe em qual nó um pod deve rodar;
  - **kube-controller-manager**: executa controladores que reconciliam o estado (ex.: garantir número de réplicas).
- **Node**: máquina (aqui, container) que executa pods. Tem:
  - **kubelet**: agente que recebe PodSpecs da API e garante que os containers rodem;
  - **containerd**: runtime que efetivamente cria e executa containers (via CRI);
  - **kube-proxy**: implementa as regras de rede dos Services;
  - **CNI (Flannel)**: configura a rede dos pods.
- **Pod**: menor unidade implantável; um ou mais containers que compartilham rede e volumes.
- **Deployment**: objeto que gerencia réplicas de pods e atualizações.
- **Service**: endereço estável (ClusterIP) e balanceamento para um conjunto de pods.
- **Namespace**: divisão lógica de recursos (ex.: `kube-system`, `default`).
- **Static Pod**: pod definido por arquivo no nó e gerenciado diretamente pelo kubelet, sem passar pelo scheduler. No control plane, os pods de etcd, apiserver, scheduler e controller-manager são static pods em `/etc/kubernetes/manifests`.
- **kubeadm**: ferramenta que automatiza a criação do cluster (`kubeadm init`) e a entrada de novos nós (`kubeadm join`).

Objetos e comandos úteis:

```bash
kubectl get nodes
kubectl get pods -A -o wide
kubectl get deployments -A
kubectl get services -A
kubectl describe pod <nome>
kubectl logs <pod>
kubectl get events -A --sort-by=.lastTimestamp
```

### 2.6 Control groups (cgroups) e namespaces do Linux

Kubernetes precisa controlar e isolar recursos dos pods. O Linux oferece:

- **Namespaces**: isolam o que um processo enxerga (processos, rede, hostname, pontos de montagem, etc.).
- **Cgroups (control groups)**: organizam processos em hierarquias e permitem limitar/medir CPU, memória, I/O, etc. O systemd usa cgroups para gerenciar serviços e escopos; o kubelet organiza os pods em cgroups como `/sys/fs/cgroup/kubepods.slice/...`.

Neste laboratório, cada nó é um container com seu próprio namespace de cgroup (`cgroupns_mode = "private"`). Isso faz com que o `systemd` e o `kubelet` dentro do nó vejam a mesma árvore de cgroups.

---

## 3. Mapa do repositório

```text
infra/
  versions.tf                   versões do OpenTofu e providers
  variables.tf                  variáveis de entrada (worker_count, subnet, etc.)
  main.tf                       recursos Docker, volumes, containers, inventário
  outputs.tf                    saídas (nodes, api_endpoint)
  templates/hosts.ini.tftpl     template Jinja2 do inventário Ansible
  docker/Dockerfile             imagem base dos nós (Debian + systemd)
  .terraform/                   cache de providers (não versionado)
  .terraform.lock.hcl           versões/checksums dos providers (versionado)
  terraform.tfstate*            estado do OpenTofu (não versionado)

ansible/
  ansible.cfg                   configuração padrão do Ansible
  inventory/hosts.ini           inventário gerado pelo OpenTofu (não versionado)
  inventory/group_vars/all.yml  variáveis globais (versões do K8s, URLs)
  playbooks/site.yml            playbook que executa tudo em ordem
  roles/common/tasks/main.yml   preparação comum dos nós
  roles/common/handlers/main.yml handlers de restart
  roles/common/files/registry-ca.crt  CA pública do registry local
  roles/common/templates/hosts.toml.j2 configuração TLS do registry no containerd
  roles/control_plane/tasks/main.yml      init, kube-proxy, Flannel, token
  roles/control_plane/templates/kubeadm-config.yaml.j2  config do kubeadm
  roles/worker/tasks/main.yml   join dos workers

docs/
  provisionamento.md            referência técnica resumida
  guia-completo-provisionamento.md  este guia
README.md                       início rápido
.gitignore                      ignora cache, state, inventário gerado, segredos e chaves privadas
```

---

## 4. História do provisionamento em ordem

Imagine que você acabou de clonar o repositório. O que acontece quando você roda os comandos?

### Passo 1 — `cd infra && tofu init`

O OpenTofu lê `versions.tf`, baixa os providers `kreuzwerker/docker` e `hashicorp/local` para a pasta oculta `.terraform/` e grava o lock em `.terraform.lock.hcl`.

### Passo 2 — `tofu plan` (opcional, mas recomendado)

Mostra o que seria feito:

- criar a rede `k8s-lab`;
- construir a imagem `k8s-lab-node:debian13`;
- criar volumes `k8s-lab-control-plane-containerd`, `k8s-lab-worker-1-containerd`, `k8s-lab-worker-2-containerd`;
- criar os containers dos três nós;
- criar o arquivo `ansible/inventory/hosts.ini`.

### Passo 3 — `tofu apply -auto-approve`

O OpenTofu executa o plano de verdade, respeitando dependências:

1. **Rede** (`docker_network.lab`): cria a rede e atribui gateway `.1`.
2. **Imagem** (`docker_image.node`): executa `docker build` usando `infra/docker/Dockerfile`. Um hash do Dockerfile permite detectar mudanças futuras.
3. **Volumes** (`docker_volume.containerd`): um volume por nó.
4. **Containers** (`docker_container.node`): para cada nó, cria o container com IP fixo, privilégios, cgroupns privado e todos os mounts. O OpenTofu só cria depois que imagem, rede e volume do nó existem.
5. **Inventário** (`local_file.inventory`): depois que os containers existem, renderiza o template e escreve `ansible/inventory/hosts.ini`.

Ao final, `tofu output` mostra algo como:

```text
api_endpoint = "https://172.30.0.10:6443"
nodes = {
  "k8s-lab-control-plane" = "172.30.0.10"
  "k8s-lab-worker-1"      = "172.30.0.21"
  "k8s-lab-worker-2"      = "172.30.0.22"
}
```

Neste momento existem três containers Debian com `systemd` rodando, mas **sem Kubernetes instalado**.

### Passo 4 — `cd ../ansible && ansible-playbook playbooks/site.yml`

O playbook tem quatro plays:

1. **Prepare all Kubernetes nodes** (`hosts: k8s`, role `common`): prepara os três nós.
2. **Initialize the control plane** (`hosts: control_plane`, role `control_plane`): cria o cluster no control-plane.
3. **Join worker nodes** (`hosts: workers`, role `worker`): coloca os workers no cluster.
4. **Verify the cluster** (`hosts: control_plane`): espera os nós ficarem `Ready` e imprime `kubectl get nodes -o wide`.

Quando termina, o cluster existe e está funcional.

### Passo 5 — Teste e uso

Você pode usar `kubectl` de dentro do container do control-plane:

```bash
docker exec k8s-lab-control-plane kubectl get nodes
docker exec k8s-lab-control-plane kubectl get pods -A -o wide
```

Ou copiar o kubeconfig:

```bash
docker exec k8s-lab-control-plane cat /etc/kubernetes/admin.conf > ~/.kube/k8s-lab.config
export KUBECONFIG=~/.kube/k8s-lab.config
kubectl get nodes
```

Para apagar tudo: `cd infra && tofu destroy -auto-approve`.

---

## 5. Detalhando o OpenTofu

### 5.1 `infra/versions.tf`

```hcl
terraform {
  required_version = ">= 1.8"

  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.9"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "docker" {
  host = "unix:///var/run/docker.sock"
}
```

- Fixa versão mínima do OpenTofu.
- Declara os providers e faixas de versão aceitas.
- Diz ao provider Docker para conversar com o daemon local pelo socket `/var/run/docker.sock`. Por isso o seu usuário precisa ter permissão no Docker (rodar sem `sudo`).

### 5.2 `infra/variables.tf`

Quatro variáveis configuráveis:

- `network_name`: nome da rede Docker (padrão `k8s-lab`);
- `subnet`: faixa de IPs da rede (padrão `172.30.0.0/24`);
- `worker_count`: número de workers (padrão `2`, validação entre 1 e 10);
- `node_image`: nome da imagem base (padrão `k8s-lab-node:debian13`).

Você pode sobrescrever na linha de comando:

```bash
tofu apply -var="worker_count=3"
# ou criando um arquivo terraform.tfvars
```

### 5.3 `infra/main.tf`

Recurso por recurso:

**`docker_network.lab`** cria a rede com subnet e gateway `cidrhost(subnet, 1)`.

**`docker_image.node`** constrói a imagem a partir de `docker/Dockerfile`. O bloco `triggers` guarda o SHA256 do Dockerfile: se o arquivo mudar, o OpenTofu reconstrói a imagem.

**`locals`** calcula os nós:

```hcl
nodes = merge(
  { "control-plane" = cidrhost(var.subnet, 10) },
  { for i in range(var.worker_count) : "worker-${i + 1}" => cidrhost(var.subnet, 21 + i) }
)
```

Para a subnet padrão, isso gera:

- `control-plane` → `.10`
- `worker-1` → `.21`
- `worker-2` → `.22`
- worker extra → `.23`, etc.

Também define `resolv_conf`: usa `/run/systemd/resolve/resolv.conf` se existir (DNS real do systemd-resolved) ou `/etc/resolv.conf`.

**`docker_volume.containerd`** cria um volume por nó usando `for_each = local.nodes`.

**`docker_container.node`** cria um container por nó (`for_each = local.nodes`) com:

- `name`: `k8s-lab-<chave>`;
- `hostname`: nome curto do nó (importante para o Kubernetes identificar o nó);
- `image`: ID da imagem construída;
- `privileged = true`: poderes amplos para rodar Kubernetes;
- `cgroupns_mode = "private"`: cgroup namespace isolado;
- `restart = "unless-stopped"`: o Docker reinicia o container se ele parar, a menos que você o pare manualmente;
- `networks_advanced`: conecta à rede `k8s-lab` com IP fixo;
- `mounts`: `resolv.conf` do host, `/lib/modules`, `/run`, `/run/lock` e `/var/lib/containerd`.

**`local_file.inventory`** usa `templatefile` para gerar `../ansible/inventory/hosts.ini` e depende dos containers (`depends_on`), para só rodar depois que eles existem.

### 5.4 `infra/outputs.tf` e `infra/templates/hosts.ini.tftpl`

`outputs.tf` expõe:

- `nodes`: mapa de nome do container para IP;
- `api_endpoint`: URL da API (`https://<ip-control-plane>:6443`).

O template do inventário gera algo assim:

```ini
[control_plane]
k8s-lab-control-plane node_ip=172.30.0.10 ansible_connection=community.docker.docker

[workers]
k8s-lab-worker-1 node_ip=172.30.0.21 ansible_connection=community.docker.docker
k8s-lab-worker-2 node_ip=172.30.0.22 ansible_connection=community.docker.docker

[k8s:children]
control_plane
workers

[all:vars]
ansible_python_interpreter=/usr/bin/python3
```

Assim, o Ansible sabe:

- quais hosts existem;
- a que grupos pertencem (`control_plane`, `workers`, `k8s`);
- o IP de cada um (usado como `node_ip` no kubeadm);
- como conectar (`community.docker.docker`);
- qual Python usar dentro do container.

---

## 6. Detalhando o Dockerfile dos nós

`infra/docker/Dockerfile`:

```dockerfile
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive \
    container=docker

RUN apt-get update \
 && apt-get upgrade -y \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus \
      python3 python3-apt \
      iproute2 procps kmod \
 ...
```

O que cada parte faz:

- **`FROM debian:trixie-slim`**: imagem mínima do Debian 13.
- **`DEBIAN_FRONTEND=noninteractive`**: evita perguntas interativas no `apt`.
- **`container=docker`**: informa ao systemd que ele está rodando em container.
- **`apt-get upgrade -y`**: aplica atualizações de segurança disponíveis na base ao construir a imagem.
- **Pacotes** (lista mínima; foco em reduzir superfície de ataque):
  - `systemd`/`systemd-sysv`/`dbus`: permitem rodar serviços como no Debian normal;
  - `python3` e `python3-apt`: necessários para o Ansible;
  - `iproute2`, `procps`, `kmod`: ferramentas de rede, processos (`sysctl`) e módulos do kernel (`modprobe`);
  - `curl`, `gnupg`, `sudo` e `iputils-ping` não são instalados na imagem: o papel `common` instala apenas o necessário (`ca-certificates`) e o acesso Ansible é como root via `docker exec`.
- **Remoção de symlinks e máscara de units**: evita que o systemd tente iniciar serviços que não fazem sentido ou falham dentro de um container (remontar `/`, montar `hugepages`, `systemd-firstboot`, `systemd-sysusers` etc.).
- **`STOPSIGNAL SIGRTMIN+3`**: sinal correto para o systemd encerrar de forma limpa quando o container recebe `docker stop`.
- **`CMD ["/lib/systemd/systemd"]`**: o PID 1 do container é o systemd, que inicia `containerd` e `kubelet` como serviços.

Isso transforma o container em algo mais parecido com uma máquina Linux de verdade, mas ainda compartilhando o kernel do host.

---

## 7. Detalhando o Ansible

### 7.1 `ansible/ansible.cfg`

```ini
[defaults]
inventory = inventory/hosts.ini
roles_path = roles
host_key_checking = False
retry_files_enabled = False
interpreter_python = auto_silent
stdout_callback = default
```

Define o inventário padrão e a pasta de roles. `host_key_checking = False` não tem efeito relevante aqui (não usamos SSH), mas é comum em labs.

### 7.2 `inventory/group_vars/all.yml`

Variáveis compartilhadas por todos os hosts:

```yaml
k8s_minor: "v1.38"
k8s_version: "1.38.0"
k8s_pkg_suffix: "1.1"
k8s_apt_repo: "https://pkgs.k8s.io/core:/stable:/{{ k8s_minor }}/deb/"
pod_network_cidr: "10.244.0.0/16"
flannel_manifest: "https://github.com/flannel-io/flannel/releases/download/v0.29.0/kube-flannel.yml"
registry_host: "172.30.0.2:5000"
registry_scheme: "https"
```

Assim, versões e URLs ficam em um lugar só.

### 7.3 Role `common` — preparar todos os nós

Arquivo `ansible/roles/common/tasks/main.yml`:

1. **`apt` instala pacotes**: `containerd`, `iptables`, `conntrack`, `socat`, `ethtool`, etc.
2. **`modprobe overlay` e `modprobe br_netfilter`**: módulos necessários para overlayfs (containers) e bridge netfilter (iptables em bridges).
3. **Persiste módulos** em `/etc/modules-load.d/k8s.conf` para carregar no boot.
4. **Persiste sysctls** em `/etc/sysctl.d/99-kubernetes.conf`:
   - `net.ipv4.ip_forward = 1`: permite encaminhar pacotes (necessário para rede de pods);
   - `net.bridge.bridge-nf-call-iptables = 1` e `ip6tables`: faz o iptables processar tráfego de bridge.
5. **Aplica sysctls** com `sysctl -p` (marcado como `changed_when: false` porque é comando de aplicação).
6. **Configura o containerd para o registry local HTTPS**:
   - cria `/etc/containerd/certs.d/{{ registry_host }}`;
   - copia `files/registry-ca.crt` (CA pública) para `ca.crt`;
   - renderiza `hosts.toml` com `server = "https://{{ registry_host }}"` e `ca` apontando para o `ca.crt`;
   - mudanças notificam handlers.
7. **Gera `/etc/containerd/config.toml`** com `containerd config default` + `sed`:
   - `SystemdCgroup = true`;
   - `sandbox_image = "registry.k8s.io/pause:3.10.2"`;
   - `bin_dir = "/opt/cni/bin"`;
   - `config_path = "/etc/containerd/certs.d"` na seção de registry do CRI.
   - Compara com o arquivo atual (`cmp -s`). Só sobrescreve se mudou, imprime `changed` e notifica handlers.
8. **Handlers**:
   - `Restart containerd`
   - `Restart kubelet`
   Executam apenas se o config do containerd, a CA ou o `hosts.toml` mudarem.
9. **Baixa a chave e adiciona o repositório apt do Kubernetes** em `/etc/apt/sources.list.d/kubernetes.list`.
10. **Atualiza cache** do apt somente se o repositório mudou.
11. **Instala versões exatas**: `kubelet=1.38.0-1.1`, `kubeadm=1.38.0-1.1`, `kubectl=1.38.0-1.1`.
12. **Coloca os pacotes em `hold`** para não serem atualizados sem querer.

Detalhe de idempotência: a geração do `config.toml` usa shell com comparação, porque `containerd config default` não é idempotente por si só; e os handlers só disparam quando há mudança real.

### 7.4 Role `control_plane` — criar o cluster

Arquivo `ansible/roles/control_plane/tasks/main.yml`:

1. **Template do kubeadm** para `/root/kubeadm-config.yaml` (modo `0600`).
2. **`kubeadm init`** com `--ignore-preflight-errors=Swap,SystemVerification` e `creates: /etc/kubernetes/admin.conf`. Se o arquivo já existe, a tarefa é pulada.
3. **Cria `/root/.kube`**.
4. **Copia `admin.conf`** para `/root/.kube/config` para que `kubectl` funcione dentro do control-plane.
5. **Ajusta o ConfigMap do kube-proxy**: lê o JSONPath `.data.config\.conf`, troca `maxPerCore` e `min` para `0`, aplica um patch no ConfigMap. Se mudou, registra e marca `changed`.
6. **Reinicia o DaemonSet do kube-proxy** somente se o ConfigMap mudou.
7. **Aplica o Flannel** com `kubectl apply -f {{ flannel_manifest }}`. A tarefa só é marcada como `changed` se a saída contiver `created` ou `configured`.
8. **Gera o comando de join** com `kubeadm token create --print-join-command` e salva em `worker_join_command` (fato para os próximos plays).

Template `roles/control_plane/templates/kubeadm-config.yaml.j2`:

```yaml
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
localAPIEndpoint:
  advertiseAddress: {{ node_ip }}
  bindPort: 6443
nodeRegistration:
  criSocket: unix:///run/containerd/containerd.sock
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: v{{ k8s_version }}
controlPlaneEndpoint: "{{ node_ip }}:6443"
networking:
  podSubnet: {{ pod_network_cidr }}
  serviceSubnet: 10.96.0.0/12
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
failSwapOn: false
```

- `InitConfiguration`: IP/porta da API e CRI socket do containerd.
- `ClusterConfiguration`: versão, endpoint, CIDRs de pods e services.
- `KubeletConfiguration`: cgroup driver systemd e swap permitido.

### 7.5 Role `worker` — entrar no cluster

`ansible/roles/worker/tasks/main.yml` executa o comando salvo pelo control-plane, adicionando:

- `--cri-socket unix:///run/containerd/containerd.sock`;
- `--ignore-preflight-errors=Swap,SystemVerification`;
- `creates: /etc/kubernetes/kubelet.conf`.

Só roda em workers ainda não integrados.

### 7.6 `playbooks/site.yml`

Orquestra a ordem:

```yaml
- hosts: k8s
  roles: [common]

- hosts: control_plane
  roles: [control_plane]

- hosts: workers
  roles: [worker]

- hosts: control_plane
  tasks: [wait Ready, get nodes, debug]
```

O play final usa `kubectl wait --for=condition=Ready node --all --timeout=300s` e mostra `kubectl get nodes -o wide`.

---

## 8. O que o kubeadm faz

Quando o Ansible executa `kubeadm init`, muita coisa acontece por baixo dos panos:

1. **Preflight checks**: verifica kernel, portas livres, swap, etc. (`Swap` e `SystemVerification` são ignorados aqui).
2. **Certificados**: gera CA, certificados de API server, etcd, kubelet client, etc. em `/etc/kubernetes/pki`.
3. **Kubeconfigs**: gera `admin.conf`, `kubelet.conf`, `controller-manager.conf`, `scheduler.conf`.
4. **Static pods**: escreve manifestos em `/etc/kubernetes/manifests` para `etcd`, `kube-apiserver`, `kube-controller-manager` e `kube-scheduler`. O kubelet local inicia esses pods.
5. **Bootstrap token**: cria token para workers se juntarem.
6. **Addons**: instala `kube-proxy` (DaemonSet) e `CoreDNS` (Deployment).
7. **Kubelet**: configura e inicia o serviço `kubelet`, que registra o nó na API.

Os pods do control plane são "static pods": o kubelet lê os arquivos da pasta e mantém os containers rodando, sem depender do scheduler. Eles aparecem no `kubectl get pods -n kube-system` com sufixo do nome do nó (ex.: `etcd-control-plane`).

O `kubeadm join` faz o caminho inverso no worker: configura kubelet, baixa certificados via token/CA do control plane e registra o nó.

---

## 9. Rede do laboratório

> Explicação detalhada interface por interface, com a saída real do `ip addr` do `worker-1`, rotas e fluxo de pacotes: [`rede-e-atribuicao-de-ips.md`](rede-e-atribuicao-de-ips.md).

Existem três "camadas" de rede:

1. **Rede Docker `172.30.0.0/24`**: conecta os containers que representam os nós. Cada nó tem um IP fixo (`.10`, `.21`, `.22`). É por ela que os nós se falam (API, etcd, tráfego dos pods via Flannel) e também onde o registry local fica em `172.30.0.2:5000` com HTTPS. O registry pertence a um projeto Docker Compose separado e é conectado à rede `k8s-lab` fora do OpenTofu.
2. **Rede de pods `10.244.0.0/16`**: gerenciada pelo Flannel. Cada pod ganha um IP nessa faixa (ex.: `10.244.1.2`). O Flannel cria rotas/VXLAN entre os nós para que pods em nós diferentes se comuniquem.
3. **Rede de Services `10.96.0.0/12`**: IPs virtuais estáveis (ClusterIP). O serviço `kubernetes` da API usa `10.96.0.1:443`; o CoreDNS usa `10.96.0.10:53`. O kube-proxy cria regras de iptables/nftables nos nós para encaminhar tráfego dos Services para os pods.

Fluxo de exemplo: um pod quer acessar `http://nginx` (um Service).

1. O CoreDNS resolve `nginx.default.svc.cluster.local` para o ClusterIP do Service.
2. O pacote vai para o ClusterIP.
3. As regras do kube-proxy no nó redirecionam para o IP de um pod do nó local ou remoto.
4. Se o pod estiver em outro nó, o Flannel encaminha pela rede Docker até o nó de destino.
5. O nó de destino entrega ao pod.

Existe uma dependência circular interessante: o Flannel precisa falar com a API do Kubernetes para descobrir a rede, e ele fala com a API pelo Service `kubernetes` (`10.96.0.1:443`), que depende das regras do kube-proxy. Por isso, se o kube-proxy não sobe, o Flannel falha com timeout e os pods ficam sem rede. Foi exatamente o que aconteceu antes de desativar os sysctls do kube-proxy.

---

## 10. Por que cada decisão técnica existe

Esta seção conta o "porquê" por trás das configurações incomuns. É útil para entender problemas que você pode encontrar ao adaptar o lab.

### 10.1 Containers em vez de VMs

VMs exigiriam libvirt/QEMU e mais recursos. Containers com systemd são mais leves e rápidos de subir. O custo é precisar de `privileged` e ajustes de kernel/cgroups.

### 10.2 `privileged = true`

Dentro do nó, o `kubelet` e o `containerd` precisam de permissões para:

- criar containers (namespaces, cgroups);
- manipular iptables/nftables;
- montar sistemas de arquivos;
- carregar módulos do kernel.

Um container comum não tem esses privilégios. `privileged` resolve no laboratório, mas não deve ser usado como receita de produção.

### 10.3 `cgroupns_mode = "private"`

Antes, usávamos `cgroupns_mode = "host"` com bind de `/sys/fs/cgroup`. Resultado: o `systemd` do container e o `containerd` criavam cgroups em caminhos vistos de forma diferente pelo `kubelet`. O kubelet não encontrava o cgroup do pod (`pcm.Exists(pod)` falso) e matava/recriava os pods em loop, com evento `SandboxChanged`.

Com namespace de cgroup privado, cada nó vê sua própria raiz `/sys/fs/cgroup` (como se fosse uma máquina), então `systemd`, `containerd` e `kubelet` concordam sobre os caminhos (`kubepods.slice/...`).

### 10.4 Volume Docker para `/var/lib/containerd`

O sistema de arquivos do container é fornecido pelo Docker com overlayfs. O `containerd`, por sua vez, também usa overlayfs para montar as camadas dos pods. Overlayfs dentro de overlayfs não funciona bem (erro ao montar rootfs). Colocando `/var/lib/containerd` em um volume Docker (que fica no ext4 do host), o containerd tem um filesystem "normal" para trabalhar.

### 10.5 `SystemdCgroup = true` e `cgroupDriver: systemd`

O Debian usa systemd para gerenciar cgroups. O kubelet e o containerd precisam usar o mesmo driver. Se um usa `systemd` e o outro `cgroupfs`, os pods podem não iniciar corretamente.

### 10.6 Swap ligado e `failSwapOn: false`

Em produção, o kubeadm exige swap desligado. Aqui o host tem swap (`/swap.img`) e não queremos desligar. Configuramos `failSwapOn: false` no kubelet e ignoramos o erro `Swap` no preflight do kubeadm. É uma decisão de laboratório: em produção, avalie se quer swap (com `MemorySwap` e features apropriadas) ou desligar.

### 10.7 Ignorar `SystemVerification`

O preflight `SystemVerification` do kubeadm tenta ler `/proc/config.gz` ou `/boot/config-*` para verificar se o kernel tem módulos/opções necessários. Dentro do container, o kernel é o do host e não há `/proc/config.gz`; então o preflight falha. Ignoramos esse check neste laboratório.

### 10.8 `bin_dir = "/opt/cni/bin"`

O manifesto do Flannel instala o binário `flannel` em `/opt/cni/bin`. O containerd do Debian procura plugins CNI em `/usr/lib/cni` por padrão. Sem ajustar `bin_dir`, o CNI falha com `failed to find plugin "flannel"`. Ajustamos para o mesmo diretório onde o Flannel instala.

### 10.9 `resolv.conf` real do host

O Docker, em redes criadas pelo usuário, coloca `nameserver 127.0.0.11` no `resolv.conf` dos containers. Esse endereço é o DNS embutido do Docker, que funciona no network namespace do container do nó. Mas os pods têm seus próprios network namespaces: dentro de um pod, `127.0.0.11` é apenas loopback do pod. Quando o CoreDNS tenta encaminhar consultas para `127.0.0.11`, ele acaba falando consigo mesmo (CoreDNS escuta em `0.0.0.0:53`), e o plugin `loop` detecta o loop e mata o CoreDNS.

A solução foi montar o `resolv.conf` real do host (`/run/systemd/resolve/resolv.conf`, ou `/etc/resolv.conf` como fallback) dentro dos nós. Assim, os pods herdam servidores DNS reais (ex.: `192.168.1.1`).

### 10.10 Desativar sysctls do kube-proxy

Por padrão, o kube-proxy tenta ajustar `nf_conntrack_max` e `nf_conntrack_buckets` com base no número de CPUs. Dentro do container, `/proc/sys/net/netfilter/nf_conntrack_max` não é gravável (`permission denied`), então o kube-proxy morre no startup.

Configurando `conntrack.maxPerCore: 0` e `conntrack.min: 0` no ConfigMap do kube-proxy, ele não tenta ajustar nada e sobe normalmente. Com o kube-proxy funcionando, o Service `kubernetes` passa a funcionar e o Flannel consegue falar com a API.

### 10.11 Ansible via `community.docker.docker`

Não precisamos instalar SSH nem chaves em containers. O plugin `community.docker.docker` usa a CLI do Docker no host para executar comandos dentro dos containers. Isso simplifica muito o lab; a desvantagem é exigir `docker` instalado na máquina que roda o Ansible.

### 10.12 Inventário gerado pelo OpenTofu

O inventário é um arquivo derivado da infraestrutura. Gerá-lo no `tofu apply` garante que IPs, nomes e grupos estão sempre alinhados ao que existe de verdade. Se `worker_count` mudar, o inventário é regenerado automaticamente.

### 10.13 Por que o patch do kube-proxy é feito com shell

O kubeadm não expõe uma opção de configuração para os campos de conntrack do kube-proxy no `ClusterConfiguration`. Então o Ansible:

1. lê o ConfigMap gerado pelo kubeadm;
2. substitui os valores no texto YAML embutido (`config.conf`);
3. aplica um patch JSON;
4. reinicia o DaemonSet se o patch alterou algo.

É um pequeno contorno, mas idempotente: na segunda execução o texto já está com zeros e nada muda.

---

## 11. Operando o laboratório

### 11.1 Verificar o estado

```bash
docker ps
docker exec k8s-lab-control-plane kubectl get nodes -o wide
docker exec k8s-lab-control-plane kubectl get pods -A -o wide
docker exec k8s-lab-control-plane kubectl get events -A --sort-by=.lastTimestamp | tail -30
```

Estado saudável esperado:

- 3 nós `Ready`;
- pods de sistema `Running`: `etcd`, `kube-apiserver`, `kube-controller-manager`, `kube-scheduler`, `kube-proxy` (3), `kube-flannel` (3), `coredns` (2);
- poucos/zero restarts.

### 11.2 Reexecutar o Ansible

```bash
cd ansible
ansible-playbook playbooks/site.yml
```

Deve terminar com `changed=0`. Isso mostra que tudo o que o playbook pede já está aplicado.

### 11.3 Rodar um teste rápido

```bash
docker exec k8s-lab-control-plane bash -lc '
kubectl create deployment nginx --image=nginx:stable-alpine --replicas=2
kubectl expose deployment nginx --port=80
kubectl rollout status deployment/nginx --timeout=120s
kubectl get pods -o wide -l app=nginx
kubectl run smoke --rm -i --restart=Never --image=busybox:1.36 -- \
  sh -c "nslookup nginx.default.svc.cluster.local; wget -qO- http://nginx | head -n 2"
kubectl delete service/nginx deployment/nginx
'
```

### 11.4 Adicionar um worker

```bash
cd infra
tofu apply -auto-approve -var="worker_count=3"
cd ../ansible
ansible-playbook playbooks/site.yml
```

O OpenTofu cria o container e volume do `worker-3` com IP `.23`, regenera o inventário; o Ansible prepara e faz o join apenas nele.

### 11.5 Remover um worker

Mudar `worker_count` para menos remove container e volume. Porém o objeto `Node` no Kubernetes continua existindo (vai aparecer como `NotReady`). Em laboratório, o mais simples é recriar tudo. Em um cluster real, você drenaria o nó (`kubectl drain`), removeria o nó (`kubectl delete node`) e só então apagaria a máquina.

### 11.6 Destruir

```bash
cd infra
tofu destroy -auto-approve
```

Isso remove containers, rede, volumes, imagem e o inventário gerado.

---

## 12. Diagnóstico para iniciantes

### 12.1 Onde olhar em cada camada

| Camada | Comando | Para quê |
|--------|---------|----------|
| Docker | `docker ps -a` | containers parados ou reiniciando |
| Docker | `docker logs k8s-lab-control-plane` | saída do systemd do nó |
| Systemd do nó | `docker exec k8s-lab-control-plane systemctl status kubelet containerd` | serviços internos |
| Systemd do nó | `docker exec k8s-lab-control-plane journalctl -u kubelet --no-pager | tail -100` | logs do kubelet |
| Containerd | `docker exec k8s-lab-control-plane journalctl -u containerd --no-pager | tail -100` | criação/parada de containers |
| CRI | `docker exec k8s-lab-control-plane ctr -n k8s.io tasks ls` | containers em execução ou parados |
| Kubernetes | `kubectl get nodes`, `kubectl get pods -A -o wide` | visão do cluster |
| Kubernetes | `kubectl describe pod -n <ns> <pod>` | eventos, volumes, agendamento |
| Kubernetes | `kubectl logs -n <ns> <pod>` | logs da aplicação |
| Kubernetes | `kubectl get events -A --sort-by=.lastTimestamp` | eventos recentes |

### 12.2 Sintomas comuns e causas

- **Container do nó sobe mas kubelet/containerd não**: veja `docker logs <nó>` e `systemctl status`; pode ser falta de privilégio, unidade systemd problemática ou config inválida.
- **Pods em loop com `SandboxChanged`**: verifique `cgroupns_mode` e mounts de cgroup; o kubelet precisa enxergar os cgroups criados pelo containerd.
- **Pods presos em `ContainerCreating` com erro de CNI**: confira se `/opt/cni/bin/flannel` existe e se `bin_dir` do containerd aponta para `/opt/cni/bin`.
- **`kube-proxy` em `CrashLoopBackOff` com `nf_conntrack_max: permission denied`**: o patch de conntrack não foi aplicado ou o pod não reiniciou para ler a config.
- **CoreDNS em `CrashLoopBackOff` com `plugin/loop`**: o DNS do nó está apontando para loopback (`127.0.0.11` ou `127.0.0.53`). Verifique `docker exec <nó> cat /etc/resolv.conf`.
- **Flannel em erro `subnet.env: no such file`**: geralmente o Flannel não consegue falar com a API porque o kube-proxy não está saudável.
- **`failed to mount rootfs ... invalid argument`**: provavelmente o volume de `/var/lib/containerd` não foi usado e o overlayfs ficou aninhado.
- **Erro de `config.gz`/kernel no preflight**: use `--ignore-preflight-errors=SystemVerification` (já incluído no playbook).
- **`No package matching 'containerd'`**: cache do apt desatualizado; o playbook usa `update_cache: true`.

### 12.3 Como ler logs sem se perder

- Comece pelo mais alto nível (Docker) e desça: Docker → systemd → kubelet/containerd → CRI → Kubernetes.
- Em `kubectl describe`, os **Events** no final do texto costumam explicar o motivo de um pod não iniciar.
- `journalctl -u kubelet` mostra por que o kubelet tomou decisões (por exemplo, por que recriou um pod).
- Erros de rede costumam aparecer simultaneamente em vários componentes (CoreDNS, Flannel, kube-proxy); busque a causa raiz, não só o sintoma.

---

## 13. Limitações e segurança

- **Não é produção**: containers privilegiados, control plane único, sem alta disponibilidade, swap ativo, certificados e kubeconfig armazenados dentro dos containers.
- **Acesso administrativo**: quem tem acesso ao Docker do host consegue entrar nos nós e obter o `admin.conf`. Restrinja o acesso ao host.
- **Portas**: a API não é publicada na máquina host; o acesso é via container ou rede Docker.
- **Estado no container**: `/etc/kubernetes`, `/var/lib/kubelet` parcial e etcd ficam no rootfs do container, não em volumes. Se o OpenTofu recriar um container (por exemplo, mudando uma propriedade dele), o estado do cluster daquele nó se perde. Volumes preservam apenas `/var/lib/containerd`.
- **DNS dependente do host**: o caminho `/run/systemd/resolve/resolv.conf` pode variar entre distribuições; se não existir, o código usa `/etc/resolv.conf`. Confira se ele aponta para um DNS real e não para `127.0.0.53`.
- **Rede e IPs fixos**: a subnet padrão `172.30.0.0/24` pode conflitar com redes da sua empresa/VPN; use `-var="subnet=..."` para trocar.
- **Limpeza**: `tofu destroy` apaga o laboratório inteiro. Não guarde dados importantes dentro dele.

---

## 14. Exercícios sugeridos

1. **Inspecionar o inventário gerado**: abra `ansible/inventory/hosts.ini` depois do `tofu apply` e explique cada linha.
2. **Ver o plano antes de aplicar**: rode `tofu plan` depois de mudar `worker_count` para 3 e observe o que seria criado.
3. **Explorar o cluster**: liste namespaces, pods, services e endpoints; veja os IPs dos pods e compare com `10.244.0.0/16`.
4. **Testar um Deployment**: suba nginx com 2 réplicas, escale para 4, observe o scheduler distribuir pods entre workers, depois reduza para 1.
5. **Testar Service e DNS**: crie um Service e acesse pelo nome completo, pelo nome curto e pelo ClusterIP.
6. **Simular falha de pod**: delete um pod de um Deployment e veja o controller recriá-lo.
7. **Ler eventos**: force um pod com imagem inexistente e veja os eventos e o status.
8. **Alterar uma variável do OpenTofu**: mude `network_name` ou `subnet` em um ambiente descartável e veja o efeito no plano.
9. **Entender o kubeconfig**: compare `admin.conf` com `/etc/kubernetes/kubelet.conf` no control-plane.
10. **Desligar e religar**: pare um worker com `docker stop k8s-lab-worker-1`, veja o nó ficar `NotReady` e depois volte com `docker start`.

---

## 15. Links para aprender mais

### Fundamentos de Linux, containers e redes

- Docker — documentação oficial: https://docs.docker.com/
- Docker — primeiros passos: https://docs.docker.com/get-started/
- Docker — redes: https://docs.docker.com/engine/network/
- Linux cgroups v2 (documentação do kernel): https://docs.kernel.org/admin-guide/cgroup-v2.html
- systemd — manual: https://www.freedesktop.org/software/systemd/man/latest/systemd.html
- Glossário CNCF (termos de cloud native): https://glossary.cncf.io/

### IaC, OpenTofu e HCL

- OpenTofu — documentação oficial: https://opentofu.org/docs/
- OpenTofu — introdução: https://opentofu.org/docs/intro/
- OpenTofu — linguagem HCL: https://opentofu.org/docs/language/
- OpenTofu — providers: https://opentofu.org/docs/language/providers/
- Provider Docker (`kreuzwerker/docker`): https://registry.terraform.io/providers/kreuzwerker/docker/latest/docs

### Ansible

- Ansible — documentação oficial: https://docs.ansible.com/ansible/latest/
- Ansible — primeiros passos: https://docs.ansible.com/ansible/latest/getting_started/index.html
- Ansible — playbooks: https://docs.ansible.com/ansible/latest/playbook_guide/index.html
- Ansible — roles: https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_reuse_roles.html
- Ansible — handlers: https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_handlers.html
- Connection plugin `community.docker.docker`: https://docs.ansible.com/ansible/latest/collections/community/docker/docker_connection.html
- Collection `community.docker`: https://docs.ansible.com/ansible/latest/collections/community/docker/index.html

### Kubernetes

- Kubernetes — documentação oficial: https://kubernetes.io/docs/
- Kubernetes — tutoriais: https://kubernetes.io/docs/tutorials/
- Kubernetes — conceitos: https://kubernetes.io/docs/concepts/
- Kubernetes — treinamento: https://kubernetes.io/training/
- Instalar kubeadm, kubelet e kubectl: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
- Criar cluster com kubeadm: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/create-cluster-kubeadm/
- Referência de configuração do kubeadm v1beta4: https://kubernetes.io/docs/reference/config-api/kubeadm-config.v1beta4/
- Referência de configuração do kubelet v1beta1: https://kubernetes.io/docs/reference/config-api/kubelet-config.v1beta1/
- Cgroups no Kubernetes: https://kubernetes.io/docs/concepts/architecture/cgroups/
- Pods: https://kubernetes.io/docs/concepts/workloads/pods/
- Deployments: https://kubernetes.io/docs/concepts/workloads/controllers/deployment/
- Services e virtual IPs (kube-proxy): https://kubernetes.io/docs/reference/networking/virtual-ips/
- Cheat sheet do kubectl: https://kubernetes.io/docs/reference/kubectl/cheatsheet/
- Diagnóstico de cluster: https://kubernetes.io/docs/tasks/debug/debug-cluster/

### Containerd, CNI, DNS e Flannel

- Containerd — documentação: https://containerd.io/docs/
- Containerd — configuração do CRI: https://github.com/containerd/containerd/blob/main/docs/cri/config.md
- Flannel — repositório e documentação: https://github.com/flannel-io/flannel
- CoreDNS — documentação: https://coredns.io/
- CoreDNS — plugin `loop`: https://coredns.io/plugins/loop/

### Alternativas para praticar

- kind (Kubernetes em Docker): https://kind.sigs.k8s.io/
- minikube: https://minikube.sigs.k8s.io/docs/
- k3s (Kubernetes leve): https://docs.k3s.io/

---

## 16. Glossário

- **Ansible**: ferramenta de automação de configuração sem agente.
- **Bind mount**: montar um caminho do host dentro de um container.
- **Cgroup**: mecanismo do Linux para agrupar processos e limitar recursos.
- **CNI**: Container Network Interface; especificação/plugins para configurar rede de containers.
- **Containerd**: runtime de containers usado pelo Kubernetes via CRI.
- **Control plane**: conjunto de componentes que gerenciam o cluster.
- **CoreDNS**: servidor DNS do Kubernetes.
- **Docker**: plataforma para criar e executar containers.
- **etcd**: banco de dados chave-valor do Kubernetes.
- **Flannel**: plugin de rede (CNI) usado para dar conectividade aos pods.
- **Handler**: tarefa do Ansible disparada por notificação de mudança.
- **IaC**: Infrastructure as Code.
- **Idempotência**: executar de novo produz o mesmo resultado sem mudanças extras.
- **Kubeadm**: ferramenta para inicializar e adicionar nós a um cluster.
- **kubectl**: CLI para interagir com a API do Kubernetes.
- **kubelet**: agente que executa e mantém pods em cada nó.
- **kube-proxy**: componente que implementa Services no espaço do kernel.
- **Namespace (Linux)**: isolamento de recursos do kernel (processos, rede etc.).
- **Namespace (Kubernetes)**: agrupamento lógico de objetos do cluster.
- **Node**: máquina (aqui, container) que faz parte do cluster.
- **OpenTofu**: fork open source do Terraform para IaC declarativa.
- **Pod**: menor unidade do Kubernetes; containers que compartilham rede/volumes.
- **Provider**: plugin do OpenTofu que gerencia uma API/sistema.
- **Role (Ansible)**: conjunto reutilizável de tarefas, variáveis e handlers.
- **Service**: abstração que expõe pods com IP e DNS estáveis.
- **State (OpenTofu)**: arquivo que liga o código aos recursos reais.
- **Static Pod**: pod gerenciado diretamente pelo kubelet a partir de um manifesto local.
- **Volume**: armazenamento persistente gerenciado pelo Docker.
