# Agent-routing — avançado (carga SOB DEMANDA, fora do always-on)

> Lido pelo [`/max`](../commands/max.md) ao agir como hub e pelo
> [`/orchestrate`](../commands/orchestrate.md) ao montar o pacote de contexto. O núcleo (catálogo, seleção,
> política de modelo) está em [`../rules/agent-routing.md`](../rules/agent-routing.md).

### Consultar o grafo unificado (H9) — fonte de "o que conecta com quê"

Antes de **rotear / orquestrar / planejar**, **consulte o grafo unificado** em
[`../agents/graph.json`](../agents/graph.json) (gerado por `/sync-context`): ele mapeia
`agente ↔ skill ↔ KB ↔ domínio` num só lugar — escolha o **expert/skill/conhecimento certo** a partir
dele, em vez de improvisar. Use-o para responder, sem varrer arquivos: *quem encadeia com quem*
(`:CONNECTS_TO`), *que skill um domínio pressupõe* (`:PRESUPPOSES`), *que skill um agente usa*
(`:USES_SKILL`), *que conhecimento existe num domínio* (`:IN_DOMAIN`/`:KbEntry`).

| Disciplina de custo | Detalhe |
|---------------------|---------|
| **On-demand, não always-on** | leia o `graph.json` **quando** for rotear/planejar — **nunca** o despeje no contexto sempre-ativo (esta instrução é o ponteiro; o dado é sob demanda — footprint G8 controlado) |
| **Ponteiro, não motor** | é postura (igual `docs-first`/`cli-first` apontam fontes); o grafo é dado, não um engine de query |
| **`skills_used` (opcional)** | um agente pode declarar `skills_used: [skill-a, skill-b]` no frontmatter p/ ligar-se a skills **fora do seu domínio** (override do elo derivado). `agent-lint` avisa (warn) se a skill não existe — **não barra** |

> O grafo é **gerado** (não editar à mão); rode `/sync-context` após curar agentes/KB/skills. O hub do
> modo MAX consulta o mesmo grafo ao montar o pacote de uma task (ver [`max-mode.md`](max-mode.md)).

**Nada verifica sozinho se o `graph.json` está em dia:** rode `/sync-context` depois de curar. O `agent-lint` só
checa se `connects_to` aponta para agente existente.

### Contrato de hub (exclusivo) — conectado a todos, extensível

O hub MAX alcança **qualquer** agente do grafo por uma relação **dedicada `:ORCHESTRATES`** (hub→agente),
**distinta** das arestas peer `connects_to` (`:CONNECTS_TO`, que ligam experts entre si). Esse é o
**contrato de hub exclusivo**:

- **Adesão automática:** agente é orquestrável pelo hub **iff** for um nó válido do grafo (`role` +
  `connects_to`, já exigido pelo `agent-lint` da camada `tools/`) — nada mais a marcar.
- **Extensível sem editar lista:** novo agente (base ou de domínio via `/audit-agents`) vira nó → o hub
  o alcança **automaticamente**; sem lista hardcoded.
- **Verificação:** `Get-HubGraph`/`Test-HubReachability` (`tools/graph-export.ps1`) exigem **0 agente
  órfão** do hub.
- **Base pronta p/ neo4j (H4, adiado):** `:Hub`/`:ORCHESTRATES` saem no dump Cypher, que é
  **sob demanda** (`Invoke-GraphExport -Cypher`) — não vem versionado no projeto.

**Uso da KB pelo hub:** ao montar o **pacote de contexto** de uma task, o hub **consulta a KB do domínio**
e injeta as entradas relevantes (por default `operations`+`implementation`; reusa `Build-KbIndex`) — aterra
o subagente no conhecimento curado em vez de improvisar. Ver [`max-mode.md`](max-mode.md) (seção KB).


### Gatilho `ultracode` (opt-in de multiagente)

Quando o pedido do usuário inclui a palavra **`ultracode`**, é o mesmo opt-in explícito que o próprio
Claude Code reconhece para acionar a ferramenta `Workflow` — o hub deve tratá-lo como sinal para
**preferir `Workflow`** sobre `/orchestrate`/cadeia simples de `Agent` ao escolher o executor, mesmo em
objetivo pequeno que caberia num expert único. Definição do gatilho e como o hub reage em
[`max-mode.md`](max-mode.md) §(a) (fonte única — esta linha só aponta o reconhecimento no roteamento).

| Tipo de tarefa | Expert / cadeia |
|----------------|-----------------|
| "Onde fica X / como conecta" | `explorer` |
| Revisão de mudança pronta | `code-reviewer` → (se toca superfície sensível) `security-reviewer` |
| Mudança em superfície de segurança | `security-reviewer` (profundidade) + `code-reviewer` (amplitude) |
| Algo quebrou / teste falhando | `debugger` → `test-writer` (teste de regressão) |
| Falta cobertura de teste | `test-writer` → `validator` (conformidade aos AT) |
| "Isto cumpre o DEFINE?" (fim de build / pré-ship) | `validator` |
| Preparar commit/branch/PR | `git-workflow` |
| Documentar/registrar o que mudou ou como funciona (fora da KB) | `documenter` (proativo; ou `/document` em lote) |
| Validar runtime de um alvo externo / mapear um produto sem o fonte | `external-observer` (caixa-preta, read-only; ação **outward** = confirmar a cada uso). Distinto do `validator` (caixa-branca, build próprio vs AT) |
| Entender um artefato sem o fonte (binário, app Electron/ASAR, APK, .NET, firmware, HAR/pcap salvo) | `reverse-engineer` (estático primeiro; licença/autorização antes; executar o alvo = OK + isolamento) → `security-reviewer` (segredo/cripto embutidos) + `external-observer` (o mesmo produto rodando) |
| Criar/revisar/refinar interface (UI/frontend) | `designer` → aponta p/ a skill `impeccable` (`/supplements design`) quando instalada; sem ela, aplica a disciplina genérica direto |
| Instrumentar/revisar tracking (analytics, pixels, dataLayer, GTM, CAPI, UTM) | `tracker` (consent-first, dedup por `event_id`, PII hasheada) → `security-reviewer` (PII/segredos) + `external-observer` (validar disparo em runtime) |

