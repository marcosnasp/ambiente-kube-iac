# Documentação do laboratório Kubernetes

- [`provisionamento.md`](provisionamento.md) — referência técnica do provisionamento: arquitetura, fluxo OpenTofu + Ansible, decisões técnicas, operação, diagnóstico e limitações.
- [`guia-completo-provisionamento.md`](guia-completo-provisionamento.md) — guia longo para iniciantes: conceitos de IaC, OpenTofu, Docker, Ansible e Kubernetes explicados do zero, com exercícios e links de estudo.
- [`implantar-imagem-local-hello-go.md`](implantar-imagem-local-hello-go.md) — como executar no cluster uma imagem Docker local (`hello-go:latest`) neste ambiente provisionado: registry local com HTTPS/CA própria, Deployment, Service, teste, NodePort, atualização, remoção, importação direta nos workers e problemas comuns.
- [`rede-e-atribuicao-de-ips.md`](rede-e-atribuicao-de-ips.md) — explicação detalhada das interfaces e faixas de IP do laboratório usando o `worker-1` como exemplo: rede Docker, pods, Flannel/VXLAN, `cni0`, Services, rotas e testes.
