# Rede e atribuição de IPs no laboratório Kubernetes

Explicação detalhada de como cada interface e endereço IP aparecem em um nó do laboratório, usando a saída do `ip addr` do `worker-1` como exemplo. Também mostra de onde vêm as faixas de rede, como os pods se comunicam entre nós e por que o host não acessa diretamente um ClusterIP.

> Documentos relacionados: [`provisionamento.md`](provisionamento.md), [`guia-completo-provisionamento.md`](guia-completo-provisionamento.md) e [`implantar-imagem-local-hello-go.md`](implantar-imagem-local-hello-go.md).

## 1. Resumo: quatro redes diferentes

| Rede | Faixa | Onde é definida | Para que serve |
|---|---|---|---|
| Loopback | `127.0.0.0/8` e `::1/128` | Kernel do Linux | Comunicação interna do próprio nó |
| Rede Docker dos nós | `172.30.0.0/24` | `infra/variables.tf` (`subnet`) e `infra/main.tf` (`cidrhost`) | IPs fixos dos containers-nó, registro local HTTPS (`.2`), túnel VXLAN, API e NodePort |
| Rede dos pods | `10.244.0.0/16` | `ansible/inventory/group_vars/all.yml` (`pod_network_cidr`), `kubeadm-config.yaml.j2` (`podSubnet`) e ConfigMap do Flannel | IPs dos pods, dividida em `/24` por nó |
| Rede dos Services | `10.96.0.0/12` | `ansible/roles/control_plane/templates/kubeadm-config.yaml.j2` (`serviceSubnet`) | ClusterIPs virtuais, como o Service `hello-go` |

Existe ainda o IPv6 link-local `fe80::/64`, gerado automaticamente pelo kernel em cada interface. Ele não é usado pela rede do Kubernetes neste laboratório.

### Endereços atuais do laboratório

| Componente | Rede dos nós | `podCIDR` / endereço de pods |
|---|---|---|
| control-plane | `172.30.0.10` | `10.244.0.0/24` |
| worker-1 | `172.30.0.21` | `10.244.1.0/24` |
| worker-2 | `172.30.0.22` | `10.244.2.0/24` |
| local-registry (HTTPS) | `172.30.0.2` | — |
| gateway Docker | `172.30.0.1` | — |

O IP `172.30.0.2` do `local-registry` é definido no projeto Docker Compose separado do registry (`docker-compose-repo/registry`), que conecta o container à rede `k8s-lab`; não é criado pelo OpenTofu.

Exemplos de IPs de pods vistos no laboratório:

- `hello-go` no worker-1: `10.244.1.2`
- `hello-go` no worker-2: `10.244.2.2`
- CoreDNS no control-plane: `10.244.0.2` e `10.244.0.3`

## 2. Saída do `ip addr` do worker-1

```text
1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 qdisc noqueue state UNKNOWN
    inet 127.0.0.1/8 scope host lo
    inet6 ::1/128 scope host
2: eth0@if47: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP
    link/ether 76:13:d3:86:c7:c9 brd ff:ff:ff:ff:ff:ff
    inet 172.30.0.21/24 brd 172.30.0.255 scope global eth0
3: flannel.1: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1450 qdisc noqueue state UNKNOWN
    link/ether 96:2c:77:03:c5:56 brd ff:ff:ff:ff:ff:ff
    inet 10.244.1.0/32 scope global flannel.1
    inet6 fe80::942c:77ff:fe03:c556/64 scope link proto kernel_ll
4: cni0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1450 qdisc noqueue state UP
    link/ether b6:ca:66:c2:01:5d brd ff:ff:ff:ff:ff:ff
    inet 10.244.1.1/24 brd 10.244.1.255 scope global cni0
    inet6 fe80::b4ca:66ff:fec2:15d/64 scope link proto kernel_ll
5: vethd4ebe6d7@if2: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1450 qdisc noqueue master cni0 state UP
    link/ether 6a:4a:6f:35:98:50 brd ff:ff:ff:ff:ff:ff link-netns cni-64daf26b-c768-5ac9-a538-e92408f724df
    inet6 fe80::684a:6fff:fe35:9850/64 scope link proto kernel_ll
```

Resumo:

| Interface | Endereço | Papel |
|---|---|---|
| `lo` | `127.0.0.1/8`, `::1/128` | Loopback do nó |
| `eth0@if47` | `172.30.0.21/24` | IP do nó na rede Docker `k8s-lab` |
| `flannel.1` | `10.244.1.0/32` | Túnel VXLAN para outros nós |
| `cni0` | `10.244.1.1/24` | Bridge e gateway dos pods locais |
| `vethd4ebe6d7@if2` | sem IPv4 | Cabo virtual de um pod até `cni0` |

## 3. Cada interface em detalhe

### 3.1 `lo` — loopback

```text
inet 127.0.0.1/8 scope host lo
inet6 ::1/128 scope host
```

- Interface virtual que não sai da máquina.
- `127.0.0.1/8` cobre toda a faixa `127.0.0.0` a `127.255.255.255`.
- `scope host` significa que o endereço só vale dentro do próprio nó.
- `::1/128` é o equivalente IPv6 do loopback.
- Não pertence à rede Docker, à rede de pods nem à rede de Services.

### 3.2 `eth0@if47` — interface externa do nó

```text
inet 172.30.0.21/24 brd 172.30.0.255 scope global eth0
```

- É a interface do container `k8s-lab-worker-1`.
- `eth0@if47` indica um par `veth`: a ponta `eth0` fica dentro do container-nó e a ponta `if47` fica no namespace do host Docker, ligada à bridge da rede `k8s-lab`.
- `172.30.0.0/24` é a subnet Docker do laboratório:
  - `172.30.0.0` é o endereço de rede;
  - `172.30.0.1` é o gateway (a bridge no host);
  - `172.30.0.255` é o broadcast;
  - `.10`, `.21` e `.22` são os IPs fixos dos nós; `.2` é o registry local HTTPS.
- O IP não vem de DHCP. O OpenTofu atribui estaticamente em `infra/main.tf`:

```hcl
{ "control-plane" = cidrhost(var.subnet, 10) },
{ for i in range(var.worker_count) : "worker-${i + 1}" => cidrhost(var.subnet, 21 + i) }
```

- Para `worker-1`: `cidrhost("172.30.0.0/24", 21)` = `172.30.0.21`.
- Para `worker-2`: `cidrhost("172.30.0.0/24", 22)` = `172.30.0.22`.
- Um worker novo (`worker-3`) receberia `172.30.0.23`.
- Esse é o `InternalIP` do nó no Kubernetes.
- Usos:
  - comunicação entre kubelet, API server e etcd;
  - underlay do túnel VXLAN do Flannel;
  - endereço onde o NodePort responde (`http://172.30.0.21:<NodePort>`);
  - acesso do host aos containers dos nós pela rede Docker.
- Rota padrão do worker-1:

```text
default via 172.30.0.1 dev eth0
```

Tráfego para fora de `172.30.0.0/24` sai pelo gateway `172.30.0.1`, que é o host Docker.

### 3.3 `flannel.1` — túnel VXLAN entre nós

```text
inet 10.244.1.0/32 scope global flannel.1
```

- Interface virtual criada pelo Flannel no modo VXLAN.
- Não é a gateway dos pods; é o ponto de encapsulamento/desencapsulamento entre nós.
- O IP `10.244.1.0/32` é o endereço de rede da subnet de pods do worker-1, usado como próximo salto nas rotas do túnel. É `/32` de propósito: identifica o túnel, não uma rede para pods.
- Detalhes do link:

```text
vxlan id 1 local 172.30.0.21 dev eth0 dstport 8472
```

  - `local 172.30.0.21`: usa o `eth0` do worker-1 como underlay.
  - `dstport 8472`: porta UDP do VXLAN do Flannel.
  - `vxlan id 1`: VNI do túnel.
- Rotas do worker-1:

```text
10.244.1.0/24 dev cni0 proto kernel scope link src 10.244.1.1
10.244.0.0/24 via 10.244.0.0 dev flannel.1 proto 77 onlink
10.244.2.0/24 via 10.244.2.0 dev flannel.1 proto 77 onlink
```

  - `10.244.1.0/24` é a subnet local do worker-1; sai pela `cni0`.
  - `10.244.0.0/24` (pods do control-plane) e `10.244.2.0/24` (pods do worker-2) saem pelo `flannel.1`.
- O Flannel mantém vizinhos permanentes para os outros nós:

```text
10.244.0.0 lladdr fa:49:e4:aa:31:fe PERMANENT
10.244.2.0 lladdr 56:9f:e9:8f:17:b8 PERMANENT
```

- E a tabela FDB do VXLAN mapeia cada MAC para o IP do nó de destino:

```text
fa:49:e4:aa:31:fe dst 172.30.0.10 self permanent
56:9f:e9:8f:17:b8 dst 172.30.0.22 self permanent
```

Ou seja: o pacote é encapsulado em UDP/VXLAN e enviado pelo `eth0` usando os IPs `172.30.0.x`.

### 3.4 `cni0` — bridge dos pods locais

```text
inet 10.244.1.1/24 scope global cni0
```

- Bridge Linux criada pelo CNI/Flannel no nó.
- Conecta os pods locais e funciona como gateway padrão deles.
- `10.244.1.1` é o gateway dos pods do worker-1.
- A subnet `10.244.1.0/24` é o `podCIDR` alocado ao worker-1.
- Um pod novo recebe um IP livre dentro desse `/24`, por exemplo `10.244.1.2`.
- Dentro do pod, a configuração fica parecida com:
  - IP `10.244.1.2/24`
  - gateway `10.244.1.1`
  - interface `eth0`
- Pods no mesmo nó falam entre si pela bridge `cni0`.
- Pods em nós diferentes saem por `cni0` → rotas do host → `flannel.1`.

### 3.5 `vethd4ebe6d7@if2` — cabo virtual de um pod

```text
vethd4ebe6d7@if2
master cni0
link-netns cni-64daf26b-c768-5ac9-a538-e92408f724df
```

- `veth` é um par de interfaces virtuais: uma ponta no nó e outra dentro do pod.
- `vethd4ebe6d7` é a ponta no worker-1; `@if2` é a ponta dentro do network namespace do pod.
- `master cni0` indica que a ponta do nó está plugada na bridge `cni0`.
- `link-netns cni-...` aponta para o namespace de rede do pod.
- A ponta no nó não tem IPv4; quem tem IP é a `eth0` dentro do pod.
- No worker-1 só existe um veth porque somente o pod `hello-go` usa a rede CNI. `kube-flannel-ds` e `kube-proxy` usam `hostNetwork: true` e por isso aparecem com o IP do nó (`172.30.0.21`).

## 4. De onde vem cada atribuição

1. **OpenTofu** cria a rede Docker `k8s-lab` com subnet `172.30.0.0/24` e gateway `.1`.
2. **OpenTofu** cria os containers-nó com IPs fixos `172.30.0.10`, `.21`, `.22`.
3. O **Docker** cria um par `veth` para cada container e o conecta à bridge da rede `k8s-lab`; dentro do container ele aparece como `eth0`.
4. O **kubeadm** configura:
   - `podSubnet: 10.244.0.0/16`
   - `serviceSubnet: 10.96.0.0/12`
5. O **kube-controller-manager** aloca um `/24` de pods para cada nó registrado:
   - control-plane `10.244.0.0/24`
   - worker-1 `10.244.1.0/24`
   - worker-2 `10.244.2.0/24`
6. O **Flannel** lê `Network: 10.244.0.0/16` do ConfigMap `kube-flannel-cfg` e cria em cada nó:
   - `flannel.1` com o IP de rede do `podCIDR` local (`10.244.1.0/32` no worker-1);
   - a bridge `cni0` com o primeiro IP utilizável do `podCIDR` (`10.244.1.1/24`);
   - rotas para os outros `podCIDR`s via `flannel.1`;
   - vizinhos permanentes e entradas FDB para os outros nós.
7. Quando um **pod** é criado, o kubelet chama o CNI:
   - cria um par `veth`;
   - conecta uma ponta à `cni0`;
   - atribui ao pod um IP livre do `/24` do nó;
   - configura o gateway do pod como o IP da `cni0`.
8. Quando um **Service** é criado, o API server escolhe um ClusterIP da faixa `10.96.0.0/12`.
9. O **kube-proxy** instala regras de iptables/nftables em cada nó para traduzir o ClusterIP para IPs de pods. Se o Service for `NodePort`, ele também cria regras na porta alta em todos os nós.

## 5. Como o tráfego circula

### 5.1 Pod para pod no mesmo nó

Exemplo: pod `10.244.1.2` para pod `10.244.1.3`, ambos no worker-1.

1. O pod de origem envia para o gateway `10.244.1.1` (`cni0`).
2. A bridge `cni0` aprende o MAC de destino pelo veth do pod de destino.
3. O pacote vai direto pelo veth do pod de destino, sem passar pelo Flannel.

### 5.2 Pod para pod em nós diferentes

Exemplo: `10.244.1.2` (worker-1) para `10.244.2.2` (worker-2).

1. O pod de origem envia para o gateway `10.244.1.1` (`cni0`).
2. O worker-1 consulta a rota: `10.244.2.0/24` → `flannel.1`, próximo salto `10.244.2.0`.
3. O kernel usa o MAC permanente do `flannel.1` do worker-2 e a entrada FDB que aponta para `172.30.0.22`.
4. O VXLAN encapsula o quadro original em UDP de destino `172.30.0.22:8472` e envia pelo `eth0`.
5. O worker-2 recebe o UDP `8472`, desencapsula e entrega ao `cni0` local.
6. A bridge `cni0` entrega ao veth do pod de destino.

### 5.3 Pod para Service (`ClusterIP`)

O Service `hello-go` tem ClusterIP `10.102.227.114` na porta 80, apontando para pods na porta 8080.

1. O pod ou nó envia para `10.102.227.114:80`.
2. As regras do kube-proxy fazem DNAT para `10.244.1.2:8080` ou `10.244.2.2:8080`.
3. Se o pod escolhido estiver em outro nó, o Flannel encaminha via VXLAN como no item 5.2.
4. O pod de destino responde; o kube-proxy desfaz a tradução na conexão de retorno.

O ClusterIP é virtual: não aparece em nenhuma interface de `ip addr`.

### 5.4 Host para NodePort

1. O host acessa `http://172.30.0.21:<NodePort>`.
2. O tráfego chega ao `eth0` do worker-1 pela rede Docker `k8s-lab`.
3. As regras do kube-proxy na porta NodePort fazem DNAT para o pod escolhido na porta 8080.
4. Se o pod escolhido estiver no worker-2, o Flannel encaminha via VXLAN.

Por isso o host alcança NodePort em `172.30.0.21`/`172.30.0.22`, mas não alcança diretamente o ClusterIP `10.102.227.114`: o host não participa da rede de Services nem tem rota para `10.96.0.0/12` ou `10.244.0.0/16`.

## 6. MTU, IPv6 e MACs

- `eth0` usa MTU `1500`, o padrão da rede Docker.
- `flannel.1`, `cni0` e os `veth` usam MTU `1450`: o VXLAN adiciona 50 bytes de cabeçalho (Ethernet + IPv4 + UDP + VXLAN), então reduzir o MTU evita fragmentação.
- Os endereços `inet6 fe80::.../64` são link-local gerados pelo kernel em cada interface. Não são usados pelo Kubernetes nem pelo Flannel neste laboratório.
- Os endereços `link/ether` são MACs das interfaces virtuais. Eles mudam quando o container/interface é recriado.

## 7. Como inspecionar e testar

Dentro do worker-1:

```bash
docker exec k8s-lab-worker-1 ip -br addr
docker exec k8s-lab-worker-1 ip route
docker exec k8s-lab-worker-1 ip -d link show flannel.1
docker exec k8s-lab-worker-1 ip neigh show dev flannel.1
docker exec k8s-lab-worker-1 bridge fdb show dev flannel.1
```

No control-plane:

```bash
# IP e podCIDR de cada nó
docker exec k8s-lab-control-plane kubectl get nodes \
  -o custom-columns=NAME:.metadata.name,IP:.status.addresses[?\(@.type==\"InternalIP\"\)].address,POD_CIDR:.spec.podCIDR

# pods e seus IPs
docker exec k8s-lab-control-plane kubectl get pods -A -o wide

# Service e ClusterIP
docker exec k8s-lab-control-plane kubectl get service hello-go

# Endpoints (IPs de pods atrás do Service)
docker exec k8s-lab-control-plane kubectl get endpointslice -l kubernetes.io/service-name=hello-go
```

Testar o Service de dentro do worker-1 sem `curl` (o nó tem `python3`):

```bash
docker exec k8s-lab-worker-1 python3 -c \
  "import urllib.request; print(urllib.request.urlopen('http://10.102.227.114').read().decode())"
```

Para expor o `hello-go` ao host via NodePort e testar com `curl` do host, veja o passo 6 de [`implantar-imagem-local-hello-go.md`](implantar-imagem-local-hello-go.md).

## 8. Erros comuns de leitura

- **`flannel.1` com `10.244.1.0/32`**: normal. É o identificador do túnel, não o gateway dos pods. O gateway dos pods é `cni0` (`10.244.1.1`).
- **`veth` sem IPv4**: normal. O IP fica dentro do pod, não na ponta do host.
- **ClusterIP não aparece no `ip addr`**: normal. É um IP virtual traduzido pelo kube-proxy.
- **Host não pinga/curl no ClusterIP**: normal. Use NodePort, `kubectl port-forward` ou acesse de dentro do cluster.
- **Host consegue acessar `172.30.0.21` mas não `10.244.1.2`**: esperado. O host está na rede Docker `172.30.0.0/24`, não na rede de pods.
- **MACs e IPs de pods mudam após recriar pods ou o laboratório**: normal. O IP do nó é estável enquanto o laboratório não for recriado; IPs de pods são alocados dinamicamente.
- **Subnets por nó podem mudar em um cluster recriado**: o kube-controller-manager aloca os `/24` na ordem em que os nós se registram; sempre confira o `podCIDR` atual com o comando da seção 7 em vez de assumir o mapa.
