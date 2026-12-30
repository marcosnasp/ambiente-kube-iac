# Implantar uma imagem Docker local no cluster (`hello-go:latest`)

Guia passo a passo para rodar no laboratório Kubernetes uma imagem que já existe no Docker do host, usando `hello-go:latest` como exemplo.

> Neste laboratório o **registry local HTTPS já está configurado** em `https://172.30.0.2:5000` e é o caminho usado pelo Deployment atual. Veja a seção 10. As seções 3 a 7 descrevem a alternativa de importar a imagem diretamente nos workers (útil sem registry ou offline).

## 1. O ponto mais importante

Existem **dois armazenamentos de imagens diferentes** neste laboratório:

- o **Docker do host**, onde fica `hello-go:latest` depois do `docker build`;
- o **containerd dentro de cada nó Kubernetes** (containers `k8s-lab-control-plane`, `k8s-lab-worker-1`, etc.), que é quem inicia os pods.

O Kubernetes **não enxerga** imagens do Docker do host. É preciso copiar/importar a imagem para dentro dos nós onde os pods podem rodar. Além disso, imagens com a tag `:latest` usam por padrão `imagePullPolicy: Always`, o que faria o Kubernetes tentar baixar do Docker Hub; no laboratório queremos usar a imagem local, então definimos `imagePullPolicy: Never`.

O control-plane tem a taint `node-role.kubernetes.io/control-plane:NoSchedule`, então os pods de aplicação vão para os workers (`k8s-lab-worker-1`, `k8s-lab-worker-2`, ...). Portanto, a imagem precisa ser importada em **todos os workers**.

## 2. Conferir a imagem no host

Opcionalmente, veja a porta que a imagem expõe:

```bash
docker image inspect hello-go:latest \
  --format 'ExposedPorts={{json .Config.ExposedPorts}} Entrypoint={{json .Config.Entrypoint}}'
```

Para a `hello-go:latest` deste laboratório o resultado é `8080/tcp` e entrypoint `/hello`. Se a sua imagem usar outra porta, ajuste `containerPort` e `targetPort` no manifesto do passo 4.

## 3. Levar a imagem para os workers

No host, sem criar arquivo temporário, envie o stream do `docker save` direto para o `ctr` de cada worker:

```bash
for node in k8s-lab-worker-1 k8s-lab-worker-2; do
  docker save hello-go:latest \
    | docker exec -i "$node" ctr -n k8s.io images import -
done
```

Se preferir usar arquivo, salve e copie para um caminho fora de `/tmp` (ex.: `/root/hello-go.tar`): o systemd dentro do nó monta um `tmpfs` em `/tmp` que esconde o arquivo copiado pelo `docker cp`. O caminho no `ctr` precisa existir dentro do container; se o `docker save` no host falhar, o loop continua e o `ctr` falha com `open ...: no such file or directory`.

Conferir se a imagem chegou:

```bash
for node in k8s-lab-worker-1 k8s-lab-worker-2; do
  echo "== $node"
  docker exec "$node" ctr -n k8s.io images ls -q | grep hello-go
done
```

Deve aparecer `docker.io/library/hello-go:latest` (o nome normalizado do containerd para `hello-go:latest`).

Se você adicionar novos workers depois, repita o import neles.

## 4. Criar o Deployment e o Service

Aplique direto no cluster, sem precisar salvar arquivo no host:

```bash
docker exec -i k8s-lab-control-plane kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: hello-go
spec:
  replicas: 2
  selector:
    matchLabels:
      app: hello-go
  template:
    metadata:
      labels:
        app: hello-go
    spec:
      containers:
        - name: hello-go
          image: hello-go:latest
          imagePullPolicy: Never
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: hello-go
spec:
  selector:
    app: hello-go
  ports:
    - port: 80
      targetPort: 8080
      protocol: TCP
EOF
```

O que cada parte faz:

- **Deployment**: mantém 2 pods rodando a imagem `hello-go:latest`.
- **`imagePullPolicy: Never`**: usa apenas a imagem que já está no containerd do nó; não tenta baixar da internet. Se faltar a imagem no nó, o pod fica em `ErrImageNeverPull`.
- **`labels` e `selector`**: ligam o Deployment aos pods. O Service usa `app: hello-go` para escolher para quais pods encaminhar tráfego; se errar, o Service fica sem endpoints.
- **`containerPort: 8080`**: porta em que o `/hello` escuta dentro do container.
- **Service**: escuta na porta **80** e encaminha para a porta **8080** dos pods. O nome `hello-go` vira o DNS interno `hello-go.default.svc.cluster.local`.

## 5. Acompanhar e testar

```bash
# acompanhar o rollout
docker exec k8s-lab-control-plane kubectl rollout status deployment/hello-go --timeout=120s

# ver pods (node e IP)
docker exec k8s-lab-control-plane kubectl get pods -l app=hello-go -o wide

# ver o Service
docker exec k8s-lab-control-plane kubectl get service hello-go

# ver se o Service encontrou os pods
docker exec k8s-lab-control-plane kubectl get endpoints hello-go
```

Teste uma requisição de dentro do cluster:

```bash
docker exec k8s-lab-control-plane kubectl run test-hello --rm -i --restart=Never \
  --image=busybox:1.36 -- wget -qO- http://hello-go
```

Esse comando cria um pod temporário `test-hello`, resolve o nome `hello-go`, passa pelo Service e chega em um dos pods na porta 8080.

## 6. Acessar pelo host (opcional)

O Service é interno ao cluster. Para acessar do host, converta o Service em `NodePort`:

```bash
docker exec k8s-lab-control-plane kubectl patch service hello-go \
  -p '{"spec":{"type":"NodePort"}}'

docker exec k8s-lab-control-plane kubectl get service hello-go
```

A saída mostra algo como `80:31234/TCP`. Depois, do host:

```bash
curl http://172.30.0.21:31234
# ou
curl http://172.30.0.22:31234
```

O `NodePort` responde em qualquer nó do cluster; o kube-proxy encaminha para os pods.

## 7. Atualizar a imagem depois

Se reconstruir a imagem com a mesma tag `hello-go:latest`:

1. rode novamente o loop de import do passo 3 em todos os workers;
2. reinicie os pods para carregar a nova imagem:

```bash
docker exec k8s-lab-control-plane kubectl rollout restart deployment/hello-go
docker exec k8s-lab-control-plane kubectl rollout status deployment/hello-go --timeout=120s
```

Se o laboratório for destruído com `tofu destroy`, os volumes dos nós são apagados e a imagem precisa ser importada novamente depois de recriar o ambiente.

## 8. Remover

```bash
docker exec k8s-lab-control-plane kubectl delete deployment/hello-go service/hello-go
```

## 9. Problemas comuns

| Sintoma | Causa provável | O que verificar |
|---------|----------------|-----------------|
| `ErrImageNeverPull` ou `ImagePullBackOff` | imagem ausente no nó ou nome errado | `docker exec <nó> ctr -n k8s.io images ls -q \| grep hello-go` |
| `CrashLoopBackOff` | aplicação falhou ao iniciar ou escuta em outra porta | `docker exec k8s-lab-control-plane kubectl logs deployment/hello-go` e `kubectl describe pod -l app=hello-go` |
| Service sem resposta / sem endpoints | labels ou selector diferentes | `kubectl get endpoints hello-go` e `kubectl get pods --show-labels` |
| `docker image inspect` mostra outra porta | app não escuta 8080 | ajuste `containerPort` e `targetPort` no YAML |
| `docker: permission denied` ao acessar o socket | usuário sem acesso ao Docker | adicione o usuário ao grupo `docker` ou execute com permissão adequada (evite este lab em produção) |

## 10. Usar o registry local com HTTPS (cenário atual do laboratório)

O registry local roda no projeto Docker Compose separado `docker-compose-repo/registry`, com TLS e conectado à rede Docker `k8s-lab` no IP fixo `172.30.0.2`:

- endereço visto pelos nós: `https://172.30.0.2:5000`;
- endereço publicado no host: `https://localhost:5000` (bind em `127.0.0.1:5000`, não exposto na rede externa);
- UI: `http://127.0.0.1:8080`, com proxy HTTPS para o registry;
- storage: volume Docker `registry_registry_data`, preservado ao recriar o container.

Como os nós Kubernetes são containers, eles **não alcançam `localhost:5000`** do host. Por isso o Deployment usa o IP do registry na rede `k8s-lab`.

### 10.1 Trust TLS no host (para push/pull pelo Docker do host)

A CA pública do lab fica em `docker-compose-repo/registry/registry-certs/ca.crt` e precisa estar em `/etc/docker/certs.d/<host:porta>/ca.crt`:

```bash
REG=~/Documentos/dev/github/docker-compose-repo/registry
for host in localhost:5000 172.30.0.2:5000; do
  sudo mkdir -p "/etc/docker/certs.d/$host"
  sudo cp "$REG/registry-certs/ca.crt" "/etc/docker/certs.d/$host/ca.crt"
  sudo chmod 0644 "/etc/docker/certs.d/$host/ca.crt"
done
```

O Docker carrega essa CA sem precisar reiniciar o daemon. Teste:

```bash
docker pull 172.30.0.2:5000/hello-go:latest
docker push localhost:5000/hello-go:latest
```

### 10.2 Trust TLS no containerd dos nós (feito pelo Ansible)

O papel `common` distribui a **CA pública** (versionada em `ansible/roles/common/files/registry-ca.crt`) e gera a configuração em cada nó:

```text
/etc/containerd/certs.d/172.30.0.2:5000/
├── ca.crt
└── hosts.toml
```

`hosts.toml`:

```toml
server = "https://172.30.0.2:5000"

[host."https://172.30.0.2:5000"]
  capabilities = ["pull", "resolve"]
  ca = "/etc/containerd/certs.d/172.30.0.2:5000/ca.crt"
```

E `/etc/containerd/config.toml` fica com:

```toml
[plugins."io.containerd.grpc.v1.cri".registry]
  config_path = "/etc/containerd/certs.d"
```

As variáveis ficam em `ansible/inventory/group_vars/all.yml`:

```yaml
registry_host: "172.30.0.2:5000"
registry_scheme: "https"
```

Alterações em `ca.crt`, `hosts.toml` ou `config.toml` notificam os handlers `Restart containerd` e `Restart kubelet`. Rode o playbook a partir de `ansible/`:

```bash
ansible-playbook playbooks/site.yml
```

Teste o pull pelo `ctr` em um worker:

```bash
docker exec k8s-lab-worker-1 ctr -n k8s.io images pull \
  --hosts-dir /etc/containerd/certs.d \
  172.30.0.2:5000/hello-go:latest
```

### 10.3 Publicar a imagem no registry

```bash
docker tag hello-go:latest localhost:5000/hello-go:latest
docker push localhost:5000/hello-go:latest
curl -s --cacert ~/Documentos/dev/github/docker-compose-repo/registry/registry-certs/ca.crt \
  https://localhost:5000/v2/_catalog
```

Resultado esperado: `{"repositories":["hello-go"]}`.

### 10.4 Usar no Deployment

```yaml
image: 172.30.0.2:5000/hello-go:latest
imagePullPolicy: IfNotPresent
```

Para aplicar em um Deployment existente:

```bash
docker exec k8s-lab-control-plane kubectl patch deployment hello-go --type=strategic \
  -p '{"spec":{"template":{"spec":{"containers":[{"name":"hello-go","image":"172.30.0.2:5000/hello-go:latest","imagePullPolicy":"IfNotPresent"}]}}}}'

docker exec k8s-lab-control-plane kubectl rollout status deployment/hello-go --timeout=180s
docker exec k8s-lab-control-plane kubectl get pods -l app=hello-go -o wide
```

O kubelet pede ao containerd para puxar `https://172.30.0.2:5000/v2/hello-go/...`; o containerd valida o certificado do registry contra a CA configurada em `certs.d`.

> Com `imagePullPolicy: IfNotPresent`, um nó que já tem `:latest` em cache não baixa a imagem de novo. Para atualizar, prefira uma tag imutável (ex.: `hello-go:v2`) ou use `imagePullPolicy: Always` se for reutilizar `:latest`.

### 10.5 Problemas comuns no registry HTTPS

| Sintoma | Causa provável | O que verificar |
|---------|----------------|-----------------|
| `x509: certificate signed by unknown authority` | CA ausente no host ou no nó | `ls /etc/docker/certs.d/*/ca.crt` no host e `/etc/containerd/certs.d/172.30.0.2:5000/ca.crt` nos nós |
| `connection refused` / timeout do worker para `172.30.0.2:5000` | registry fora da rede `k8s-lab` ou parado | `docker network inspect k8s-lab`, `docker ps` e `docker logs local-registry` |
| `ErrImagePull` / `ImagePullBackOff` | imagem não publicada, nome errado ou `config_path` não aplicado | `kubectl describe pod -l app=hello-go` e `docker exec <nó> cat /etc/containerd/config.toml` |
| Pull funciona no `ctr` mas não no pod | `imagePullPolicy: Never` ou nome da imagem sem o registry | conferir a imagem e a policy no Deployment |
| `401 Unauthorized` | registry com autenticação (não é o caso atual) | configurar credenciais no containerd/Docker |

> **Segurança:** as chaves privadas (`ca.key` e `server.key`) ficam somente em `docker-compose-repo/registry` no host, com permissão `600`, e nunca devem ser copiadas para este repositório nem para os nós. Apenas a CA pública (`ca.crt`) é distribuída. Em produção, use CA confiável, HTTPS com validação normal (`skip_verify` desligado) e autenticação para push/pull.
