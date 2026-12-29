# Modo MAX — operação máxima sob demanda (postura, opt-in)

> Modo de sessão que usa a metodologia **no máximo**: lê todo o contexto, **recomenda** potência,
> aciona o **orquestrador-mestre** e **reduz a fricção do não-crítico** — **sem ir contra a espinha**.
> É **permissão-só, guardas mantidos**: nunca relaxa um guarda de segurança nem a verificação de
> qualidade. Acionado por **`/max`**; cessa em **`/max off`**. Sem engine — orquestração é `Agent`
> nativo ([`orchestration.md`](../rules/orchestration.md)); potência é a política de modelo ([`agent-routing.md`](../rules/agent-routing.md)/B9).

## Princípio

Num trabalho denso, ligar potência/contexto à mão e ser interrompido por prompts de ações **triviais**
custa fluxo. O MAX compõe o que já existe (orquestração + modelo/effort + inventários de contexto) num
**preset declarativo**: quando ligado, o agente opera no máximo **e** mantém **todas** as defesas. A
autonomia vem de *menos prompts no não-crítico + orquestração*, **não** de *desligar guardas*.

**O MAX não escreve `permissions`, settings nem hooks:** mexer neles é mexer nos guardas. A redução de fricção
vem do **modo de permissão `auto` da sessão** e desta postura; os guardas seguem interceptando o crítico
(`deny`>`ask`>`allow`).

## O MAX eleva × o MAX nunca toca

| Eleva (quando ligado) | Nunca toca |
|-----------------------|------------|
| **Contexto** — lê tudo (KB/memória/skills/MCPs/hooks); orçamento G8 silenciado | **Guardas** de segurança (main-push / secret / destructive / managed `deny`) |
| **Orquestração** — aciona `/orchestrate` p/ objetivo decomponível (paralelo co-dep/indep) | **Verificação de qualidade** (testes/lint/gates SDD; **fases** SDD) |
| **Potência** — **recomenda** modelo maior + `effort` alto | O **modelo** à força — segue `model: inherit` (B9); a troca é da sessão |
| **Fricção** — menos prompts no **não-crítico** (via modo `auto`) | settings / hooks / `permissions`; **`bypassPermissions`** |

## Classes não-críticas × sempre-crítico

| Não-crítico (não interromper) | Sempre crítico (respeita guarda/prompt) |
|-------------------------------|------------------------------------------|
| `Read`, `Grep`, `Glob`, `LS`, navegação | escrita/edição destrutiva; `git push`/`merge` |
| `Bash` read-only (`ls`, `cat`, `rg`, `git status`/`diff`/`log`, `gh … list`/`view`) | leitura de segredo (`.env`, `secrets/**`); `rm -rf`; `chmod -R`/`chown -R` |
| | CLIs de dados/cloud destrutivas (`DROP`/`TRUNCATE`, `aws s3 rm`, `terraform destroy`) |

> A lista é a referência da postura (e do aviso) — **não** é escrita em `permissions`. A decisão real de
> cada ação ainda passa pelo modo `auto` + os hooks, que **vencem** o auto-aprovar.

## Alavancagem (H7) — Workflow nativo + arsenal seguro

O MAX usa as **tecnologias nativas no máximo** sem virar motor. Três regras de operação:

### (a) Escolha de orquestrador — `/orchestrate` × **Workflow nativo**

| Sinal do objetivo | Use | Por quê |
|-------------------|-----|---------|
| Poucas tasks **sequenciais com gate** / encadeamento dependente | **`/orchestrate`** ([`orchestration.md`](../rules/orchestration.md), `Agent` síncrono) | gate determinístico + re-invocação com feedback; o líder coleta cada `result` |
| **Fan-out de N itens**, **pipeline** sobre uma work-list, ou **loop-until-dry/budget** | **emitir Workflow nativo** | paralelismo massivo + pipeline + `budget` + resume — ordens de grandeza mais potente |

Regra de bolso: **≥ ~5 itens independentes** ou **multi-estágio sobre lista** ou **escala incerta** →
**Workflow**; senão `/orchestrate`. O Workflow **não substitui** o `/orchestrate` — é o **degrau de cima**.

**Gatilho por palavra-chave — `ultracode` (opt-in explícito, além da heurística de escala).** O próprio
Claude Code trata a palavra **`ultracode`** no pedido do usuário (ou a sessão com ultracode ligado) como
**opt-in explícito** para orquestração multiagente via `Workflow` nativo — independente do objetivo bater
os sinais de escala da tabela acima. Ao ver `ultracode`:

- **Prefira `Workflow`** mesmo para objetivo pequeno que caberia em `/orchestrate`: o pedido explícito do
  usuário **substitui** a regra de bolso.
- A ausência da palavra **não** proíbe `Workflow`: a heurística de escala continua valendo. Esta seção é a
  **fonte única** da definição; [`orchestration.md`](../rules/orchestration.md) e
  [`agent-routing.md`](../rules/agent-routing.md) só apontam para cá.

Tarefa de codificação **regular** não precisa de painel de revisores, e Workflow **custa mais tokens**: a regra
de bolso acima já filtra. Os padrões de script (fan-out, pipeline, verificação adversarial, loop-until-dry)
estão na descrição da própria ferramenta `Workflow`.

**Quando o fan-out gera achados a verificar** (review amplo, auditoria), dois ajustes que o
*adversarial verify* da ferramenta não traz:

- **Verificação proporcional à severidade.** Achado grave ganha refutador próprio; os leves de uma
  mesma área vão juntos a um refutador em lote, com o mesmo prompt. Não tire a verificação dos leves:
  o refutador derruba achado que contraria decisão já registrada no projeto, e isso aparece em
  qualquer severidade.
- **O veredito reescreve a recomendação.** Se o verificador corrige o achado, peça também a
  recomendação reescrita a partir da versão corrigida, e use essa no resultado. A do autor segue o
  achado original e passa a contradizer o corrigido.

### (b) Fronteira de disparo do Workflow — **só não-mutador / não-outward**

Sob MAX, um Workflow **auto-emitido** (sem confirmar cada disparo) é restrito a fan-out **não-mutador e
não-outward**: **ler / analisar / gerar-em-scratch** (review amplo, auditoria, varredura, síntese de
pesquisa, mapeamento). Fica **no loop principal** (onde o humano atende o `ask`/confirma):

| Classe | Fica no loop principal (não vai p/ subagente de workflow) |
|--------|------------------------------------------------------------|
| Mutador que dispara `ask` | escrita/edição destrutiva, `rm -rf`, `chmod -R`, git destrutivo |
| Toca segredo | leitura de `.env`/`secrets` (secret-guard `ask`) |
| Outward-facing | `git push`/PR, publicar/release, **browser**, **deep-research** (web) |

> **Por construção:** sem ação `ask`/outward dentro do subagente, **não há** guarda interativo a disparar
> num fan-out paralelo/background (onde não haveria operador p/ atender). A segurança **não depende** de
> "o guarda dispara dentro do workflow" (fato não confirmado) — a fronteira a torna **inalcançável**.

### (c) Roteamento do arsenal — por **classe de risco**

| Gatilho | Ferramenta | Classe | Sob MAX |
|---------|------------|--------|---------|
| Doc de lib/framework/CLI versionável | **context7** (`resolve`→`query`) | bounded (nome de lib/tópico) | **auto-fire** |
| Buscar/ler local, mapear código | `Read`/`Grep`/`Glob`/`Bash` read-only | local | **auto-fire** |
| Diagrama/relatório/plano visual | **visual-explainer** (HTML local) | local (scratch/`docs`, não publica) | **auto-fire** |
| Trabalho de **disciplina** com suplemento no repertório (design · data · security · reporting · docs · ai · meta · gamedev) | **suplemento do tema** (`/supplements`, skills opt-in, `-ExtraPlugins -Themes`) | local | **auto-fire só na disciplina do tema** |
| Pesquisa web multi-fonte | **deep-research** | **outward** (query do contexto → exfiltração) | **confirmar** |
| Navegar/agir em página | **browser/chrome** | **outward** + efeito | **confirmar** |
| Publicar/compartilhar (share-page, push, PR, release) | — | **outward** | **confirmar** |

> **Outward = confirmar a cada uso, mesmo sob MAX.** Só o **bounded/local** auto-dispara. O rótulo
> "não-crítico" do bootstrap **não** se estende a ação de escala/outward.

> **Repertório de suplementos (`/supplements`) é opt-in e por-disciplina.** Skills/plugins curados
> (`tools/supplements.psd1`) instalados user-scoped sob `-ExtraPlugins -Themes` (ou `/supplements <tema>`):
> `design` (impeccable/ui-ux-pro-max), `reporting` (visual-explainer), `data`, `security`, `docs`
> (gerador-de-manuais), `ai`, `meta`, `gamedev` (unity/unreal).
> **Auto-surgem pela `description` da skill** só quando a tarefa é **daquela disciplina** — num projeto sem a
> superfície (ex.: sem UI num projeto de dados) ficam **inertes**; não force tooling fora do domínio. Se não
> instalados, simplesmente não estão no arsenal. **Não instalar conector que peça credencial/MCP** sem confirmar
> (fora do repertório curado por design).

## Usar a KB (aterrar o trabalho no conhecimento curado)

Ao montar o **pacote de contexto** de uma task (do `/orchestrate` ou de um Workflow), **consulte a KB do
domínio** e injete as entradas relevantes — por default as camadas **`operations`** (runbooks) e
**`implementation`** (schemas/IDs/nomes concretos), que aterram execução; `business`/`tools` entram se a
task for desse tipo. Reusa `Build-KbIndex` ([`kb-taxonomy.md`](../rules/kb-taxonomy.md)/G4) — **sem nova varredura**. O bootstrap já
**lê** o índice; aqui o hub **usa** o conhecimento (o subagente recebe a KB do domínio, não improvisa).

## Consciência de peers (H10) — coordenar antes de orquestrar

Sob MAX o líder opera como **orquestrador-mestre** e tende a **fan-out** (Workflow/`/orchestrate`). Se houver
**outra sessão concorrente** no mesmo projeto — em especial **outro MAX** —, dois mestres podem **atropelar
um ao outro** (editar a mesma área, refazer trabalho). A postura (sem engine; o quadro é o `/peers`, H10):

| Momento | O que fazer |
|---------|-------------|
| **Ao ligar o MAX / antes de um fan-out** | **Consulte `/peers`** (`tools/peers.ps1` `Get-PeerInventory`): há outra sessão ativa? em que branch/área (summary)? |
| **Há peer ativo na mesma área** | **Não** dispare o fan-out às cegas: ajuste o escopo p/ não colidir, **avise** o peer (`/peers msg <id> "vou orquestrar X em auth/"`) e, se a sobreposição for real, **confirme com o operador** antes de seguir. |
| **Você é um MAX e há outro MAX** | Trate como **divisão de trabalho**: anuncie seu escopo no `summary` (`/peers summary "MAX: refactor auth"`) e leia o do outro — dois mestres coordenados, não competindo pelo mesmo alvo. |
| **Sem peers** | Siga normal (você está sozinho no projeto). |

> É **leitura on-demand** (igual ao grafo): consulte o `/peers` **quando** for orquestrar — não despeje o
> board no contexto always-on. O peer board é runtime/efêmero (`.claude/.cache/peers/`), **não** entra no
> `graph.json` (estrutura curada, lifecycle diferente). Coordenação é **postura**, não trava.

## Custo — freio é o `budget` nativo do Workflow, não uma quota do MAX

O único freio mecânico de custo é o **`budget` nativo do Workflow**, que **deriva da diretiva do usuário**
(ex.: "+500k") e o próprio Workflow aplica (hard ceiling). O MAX **respeita/propaga** esse budget ao emitir
um Workflow — **não declara nem inventa um número de orçamento**. Coerente com o [`kb-taxonomy.md`](../rules/kb-taxonomy.md) (orçamento
**advisory**, sem teto/quota arbitrário — G8 v2) e com o norte *token é servo da qualidade*: generoso, nunca
punitivo.

## Meta-tooling efêmero (H8) — scratch descartável, promoção só pelo ciclo SDD

Sob MAX, o líder pode **gerar um utilitário efêmero** (script/harness de uso único) para acelerar a
task — desde que **descartável** e **gitignored**. É alavancagem barata; **não** é uma máquina nova nem
um atalho para criar ferramenta permanente. **Núcleo mínimo, sem engine:** é uma **convenção/guarda**,
não um pipeline de promoção.

| Regra | Detalhe |
|-------|---------|
| **Onde** | `.claude/.cache/scratch/` (gitignored via `.claude/.gitignore`) — efêmero, nunca versionado |
| **Vida** | use e descarte; scratch é lixo de trabalho, **não acumula** (anti-proliferação) |
| **Promoção a `tools/`** | só pelo **ciclo SDD normal** (`/dev` ou fase de build) — com **Pester + lint + PR**. **Sem `/promote` atalho**, sem tool não-testada entrando em `tools/` |
| **Nunca-destrutivo** | o efêmero **lê/calcula/gera-em-scratch**; ação mutadora/outward segue a fronteira (b)/(c) |

## Hub do grafo — orquestrador-mestre, ápice permanente; MAX **ativa todas as conexões**

O **`:Hub`** (nó `max`) é o **orquestrador-mestre** e o **ápice permanente** do grafo: está **sempre** no
`graph.json`, ligado a **todos** os agentes pela relação dedicada **`:ORCHESTRATES`** (distinta do peer
`connects_to`). Qualquer agente que seja **nó válido** (`role`+`connects_to`, exigidos pelo `agent-lint`)
**auto-adere** — adicionar um agente (base ou de domínio via `/audit-agents`) faz o hub alcançá-lo **sem
editar lista**. **Ligar o MAX = operar como esse hub no máximo:** o líder amplifica o orquestrador-mestre
que já está no grafo e **ativa todas as conexões** — delega a qualquer expert via `:ORCHESTRATES`
(`/orchestrate`) e aciona o arsenal por gatilho. Detalhe em [`agent-routing.md`](../rules/agent-routing.md); o
`Invoke-GraphExport -Cypher` exporta o hub p/ o neo4j sob demanda, se o volume justificar
(servidor H4 adiado) — o dump não é artefato versionado.

**Consumir o grafo unificado (H9):** ao montar o **pacote de contexto** de uma task, o hub **consulta o
grafo unificado** (`.claude/agents/graph.json`, gerado por `/sync-context`) — não só `agente↔agente`, mas
**`:USES_SKILL`** (que skill cada agente usa), **`:PRESUPPOSES`** (que skill um domínio exige) e
**`:KbEntry`/`:IN_DOMAIN`** (que conhecimento existe no domínio). Assim o subagente recebe **o expert + a
skill + a KB certos** do domínio, aterrado no grafo, não improvisado. **On-demand** (lido ao montar o
pacote, não despejado no always-on; ver [`agent-routing.md`](../rules/agent-routing.md) §Consultar o grafo).

## O que NÃO fazer

- **Não** usar `bypassPermissions`/`--dangerously-skip-permissions` (pula hooks; pode estar `disable`d).
- **Não** editar `hooks`/settings/`permissions`, nem relaxar **nenhum** guarda (main-push, secret, destructive,
  managed).
- **Não** pular gate de qualidade ou **fase SDD**: o MAX acelera, não baixa a régua.
- **Não** trocar o **modelo à força** — potência é **recomendação** (B9 `inherit`).
- **Não** tratar o flag como permanente: ele tem TTL e, quando o harness expõe o `session_id`, vale só para a
  sessão que o ligou (sem o id, o TTL é a única trava).
- **Não** auto-emitir Workflow **mutador/outward** em background (fronteira (b)), nem disparar skill
  **outward** sem confirmar (roteamento (c)).
- **Não** inventar quota de orçamento: o freio é o `budget` nativo do Workflow, que vem do usuário.
- **Não** promover script efêmero a `tools/` por atalho, nem versionar ou acumular scratch.
- **Não** disparar fan-out às cegas havendo **peer ativo na mesma área** — consulte `/peers`, coordene/avise (H10).
- **Não** pôr o peer board no `graph.json` nem no contexto always-on — é runtime/efêmero, lido on-demand.
