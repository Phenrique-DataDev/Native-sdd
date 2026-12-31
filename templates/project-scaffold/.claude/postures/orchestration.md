# Orquestração — protocolo completo do líder (sob demanda)

> **Carregado sob demanda**, não always-on. A rule [`../rules/orchestration.md`](../rules/orchestration.md)
> guarda o **gatilho** (quando orquestrar); este arquivo tem os invariantes e o
> protocolo de execução — ciclo, gate, checkpoint, paralelismo, schema do STATE e destino. Lido pelo
> [`/orchestrate`](../commands/orchestrate.md). Numa sessão que não orquestra: **0 token**.

## Princípio

Dado um **objetivo** ou um **plano aprovado**, o líder decompõe em tasks, dá contexto a subagentes,
**valida** cada resultado contra um gate e encadeia/paraleliza — registrando estado **resumível**.
O STATE e o DoD por task seguram o objetivo ao longo de muitas iterações: cada retomada relê o STATE em vez
de reconstruir o objetivo da memória. Acionado por **`/orchestrate <objetivo>`**.

**Só o líder delega.** O Claude Code permite que um subagente crie outros; aqui os agentes base não recebem
`Agent`, porque o gate e o STATE não enxergariam os subpassos. `connects_to` é dica de roteamento, não poder
de chamada. Pedido com a palavra `ultracode` vai para o **Workflow nativo**, não para este ciclo
([`max-mode.md`](../postures/max-mode.md) §(a)).

## Antes do ciclo: qual regime? (rode o predicado)

O ciclo abaixo é o regime **`completo`**, o caso caro: só se paga quando o material não cabe num contexto e
a ferramenta que o reduziria já foi tentada. Rode o predicado (`rules/orchestration.md` §Gatilho) e **diga o
`Mode` ao usuário** antes de decompor:

```powershell
. "$toolsRoot/orchestrate.ps1"
$mode = Get-OrchestrationMode -Disciplines @('code','data') -FitsSingleContext $false
"$($mode.Mode) — $($mode.Reason)"
```

`solo` → não orquestre. `completo` → o ciclo abaixo. `minimo` e seus sufixos (`+worktree`,
`+checkpoint`, ou os dois) → as seções a seguir.

### Modo mínimo — executor + 1 revisor fresh-context

**Antes de gastar o primeiro token: pergunte.** O `minimo` é **opt-in** e o preço é conhecido —
`AskUserQuestion` com o número na mão, não em texto corrido:

> *"O predicado deu `minimo`: há duas disciplinas e material para revisar. A revisão fresh-context
> com checklist custa **~2,4×** o solo (**~4×** se o revisor também corrigir) e, medida em seis
> rodadas, compra qualidade de forma consistente. Pago?"* → **`solo` (default)** · **revisor só
> reporta (~2,4×)** · **revisor + correção (~4×)**.

Sem resposta, o default é `solo`. Quem paga escolhe; o framework não impõe o custo em silêncio.

Sem STATE de N tasks, sem decomposição, sem gate por etapa. **Dois agentes:**

1. **Executor** — recebe o objetivo inteiro e entrega. É o braço solo.
2. **Revisor** — `code-reviewer`, contexto novo, **carrega
   [`../checklists/review-repertoire.md`](../checklists/review-repertoire.md)** e responde item por
   item **com execução**. Achou defeito → volta ao executor com a reprodução; **não** conserta ele
   mesmo.

Termina quando o revisor não tem `[FALHA]` com reprodução. **Se o segundo ciclo de revisão não
achar nada novo, pare** — não promova para o regime `completo` por sensação de incompletude.

> A revisão de contexto fresco é a parte que se paga; a decomposição em N tasks é a parte que cobra. Números
> no *registro das medições*, no fim deste arquivo.

### Modo mínimo + worktree — quando as tasks escrevem nos mesmos arquivos

Idêntico ao modo mínimo, com **uma** obrigação a mais: cada task concorrente roda em seu **próprio
worktree**, e o merge acontece no fim. É isolamento de sistema de arquivos — **não** é máquina de
estado, e por isso **não** puxa STATE, gate por task nem decomposição em N tasks.

Como o líder opera: crie o worktree por task antes de despachar (`git worktree add`), passe o
caminho no pacote de contexto do subagente, e faça o merge você mesmo ao coletar — **um por vez**,
lendo o resultado de cada um. O worktree só tem o que está **commitado**: crie-o a partir da branch atual
(`git worktree add <dir> -b <task> HEAD`), instale as dependências nele e copie os ignorados de que a task
precisa (o `.worktreeinclude` só vale para o worktree que o Claude Code cria). Se dois agentes tocaram a mesma região, o conflito é seu para
resolver: ele é a razão de existir do isolamento, não um imprevisto.

> **Antes de pedir worktree, pergunte se o sequencial não resolve.** Rodada 4, 8 tarefas independentes nos
> mesmos dois arquivos:
>
> | Braço | Checks | Tokens |
> |---|---|---|
> | Sequencial | 26/26 | **42.836** |
> | Paralelo, sem isolamento | 26/26 | 307.311 |
> | Paralelo, isolado + merge | 26/26 | 299.795 |
>
> Paralelizar comprou tempo (66 s → 29 s) por **7× os tokens**, sem STATE nem gate em nenhum braço. Limite:
> n=1, e o conflito testado foi *append* em arquivo pequeno.

### Modo mínimo + checkpoint — quando o trabalho sai da máquina

Idêntico ao modo mínimo, com **uma** obrigação a mais: **pare e pergunte ao humano antes de cada
ação outward** — push, PR, merge, deploy, envio, publicação, qualquer escrita fora deste disco.

A parada é a coisa toda. Ela não precisa de STATE, de task `type: checkpoint`, nem de gate: precisa
que você **não execute** o passo até haver resposta. Duas formas, nesta ordem:

1. **Decisão que é do dono, não sua** (licença, nome público, preço, texto que sai assinado):
   `AskUserQuestion` com as opções reais e o custo de cada uma. Não escolha por default.
2. **Autorização para a ação em si** (abrir o PR, mergear, publicar): peça em texto, com o que
   exatamente vai acontecer e o que já foi verificado. Aprovação de um passo **não** vale para o
   seguinte — autorizar o PR não autoriza o merge.

Entre a parada e a resposta, **faça tudo o que não depende dela**. Bloquear a entrega inteira
esperando uma decisão é o outro modo de errar aqui.

> O STATE volta a ser a resposta certa quando **o próprio ciclo** não cabe numa sessão: aí a aprovação precisa
> sobreviver à retomada, e `type: checkpoint` é como ela sobrevive.

## Ciclo do líder

1. **Decompor** — quebrar o objetivo em tasks com **DoD** (Definition of Done), `deps` e **modelo**
   sugerido. Gravar o **STATE** em `.claude/sdd/orchestration/STATE_<slug>.yaml` (schema abaixo).
2. **Para cada task PRONTA** (deps todas `passed` — ver Paralelismo):
   1. **Contexto** — montar o *pacote*: o **artefato da fase** (regra `workflow-sdd`: passe o
      artefato anterior) + arquivos relevantes + o **DoD** como critério + o **modelo** sugerido.
   2. **Invocar** — `Agent` com `subagent_type`, `prompt` = pacote, `model`. Roda em
      **segundo plano** por padrão: o resultado chega pela notificação da task. Só siga para o passo 3
      quando ela chegar. Para plano grande/independente, usar o **handoff externo** (ver Destino).
   3. **Persistir** — gravar o texto que voltou em
      `.claude/sdd/orchestration/out/<task-id>.md`, **bruto e inteiro**, e apontar o caminho no
      campo `output:` da task no STATE. Isto vem **antes** de julgar, resumir ou extrair qualquer
      coisa — ver §*O dado mais caro é o que não sobrevive*.
   4. **Validar** — montar o `Result` (testes/lint/conformidade [+ `code-reviewer`]) e rodar o
      **gate** (ver abaixo). Passou → marcar a task `passed` no STATE. Falhou → **re-invocar com
      feedback** (ver abaixo).
   5. **Encadear/paralelizar** — disparar as tasks prontas (ver Paralelismo) e seguir.
3. **Estado** — a cada task, atualizar o STATE. Retomar lê o STATE e continua de onde parou
   (idempotente: tasks `passed` não são refeitas).

## O dado mais caro é o que não sobrevive

**O texto final de um subagente não está no transcript.** Ele chega pela notificação da task e some com a
sessão. Grave a saída **no instante em que ela chega**, antes de julgar: se o gate reprovar e você
re-invocar, o original já foi embora. **Quem grava é sempre o líder**, porque é ele que tem o texto na mão.

> **Backstop, não gate.** `Get-OrchestrationStatus` devolve `MissingOutputs` (tasks `agent` já `passed` com
> `output` vazio) e o painel avisa, sem reprovar.

## Pacote de contexto (como "dar contexto")

| Item | Conteúdo |
|------|----------|
| Artefato | o documento da fase anterior (BRAINSTORM/DEFINE/DESIGN…) — `workflow-sdd` |
| Arquivos | caminhos concretos que a task toca |
| Critério | o **DoD** da task (o que o gate vai cobrar) |
| **Método** | **como atacar**: campo `method` do STATE (ver abaixo) |
| Modelo | o modelo sugerido — **alias de família** (`opus` para trabalho denso), nunca a versão; ver `rules/agent-routing.md` §*Política de modelo* |

### A forma da fatia — o que é uma task bem cortada

Antes de *como atacar*, **onde cortar**. Uma task bem cortada é um **tracer bullet**: um caminho
**estreito e completo** por todas as camadas que a feature toca (schema → serviço → interface →
teste), não uma fatia horizontal de uma camada só.

| Propriedade | Teste rápido |
|---|---|
| **Vertical** | atravessa todas as camadas envolvidas, ainda que por um caso só |
| **Verificável sozinha** | dá para demonstrar/rodar a task isolada, sem esperar as irmãs |
| **Cabe num contexto fresco** | um agente que só recebe o pacote de contexto consegue fechá-la |
| **Prefactor primeiro** | o preparo que torna a mudança fácil é task **própria**, e vem antes — *make the change easy, then make the easy change* |

Fatia horizontal (*"primeiro todos os schemas, depois todos os endpoints"*) parece organizada e
esconde o risco no fim: nada é verificável até a última camada fechar, e o gate não tem o que cobrar
nas anteriores.

#### A exceção: *wide refactor* não vira tracer bullet

**Predicado observável:** a mudança é **mecânica e única** (renomear uma coluna, retipar um símbolo
compartilhado) e o **blast-radius** atravessa a codebase — uma edição quebra milhares de call-sites de
uma vez. Aí **nenhuma** fatia vertical fecha verde, e insistir na regra acima produz uma sequência de
tasks que reprovam todas.

Sequência **expand → migrate → contract**, cada etapa uma task com `deps` explícito:

| Etapa | O que faz | `deps` |
|---|---|---|
| **expand** | acrescenta a forma nova **ao lado** da velha — nada quebra | — |
| **migrate** | converte os call-sites em **lotes dimensionados pelo blast-radius** (por pacote, por diretório); cada lote é uma task, e o CI fica verde entre lotes porque a forma velha ainda existe | `[expand]` |
| **contract** | remove a forma velha quando não sobra chamador | `[migrate-1, migrate-2, …]` |

**Quando nem os lotes fecham verde sozinhos:** mantenha a sequência, mas deixe-os compartilhar um
**branch de integração** que todos bloqueiam, e ponha uma task final de *integrar e verificar* — o
verde é prometido **ali**, e isso fica escrito no `dod`, não subentendido.

> **Procedência:** método adaptado da skill `to-tickets` de
> [`mattpocock/skills`](https://github.com/mattpocock/skills) (MIT). A skill em si não entrou: decomposição e
> bloqueios já são o Passo 2 e o STATE deste protocolo.

### Método — o campo que faltava, e por que ele não é a topologia

**Topologia é quantos agentes; método é como cada um ataca.** Nas medições deste framework, o método
acompanhou o achado de defeito (`n=2`, evidência fraca) e o número de agentes não (`n=9` rodadas).

**O que prescrever, quando a task é achar defeito:**

- **Oráculo executável diferencial** — escreva um segundo motor que responda à mesma pergunta e
  deixe a divergência apontar. Foi o único método que achou algo.
- **Invariante + fuzz** — declare o que vale para toda entrada válida; o framework gera os casos.
- **Round-trip** — `decode(encode(x)) == x`, idempotência, comutatividade.

*"Revise com atenção"* não é método: todo braço que auditou **por leitura** deu zero.

> **Caçar defeito é trabalho de executor.** O `code-reviewer` é read-only e não constrói um segundo motor: o
> oráculo entra como task própria (`test-writer`, `debugger`) e a revisão julga o resultado dele.

## Gate de validação

Só avança se o gate passa (espelha `Test-CurationReadiness` do `/curate`).

- **Determinístico** (`Test-TaskGate`, `tools/orchestrate.ps1`): critérios como **dados** — default
  `TestsGreen`, `LintClean`, `ArtifactConforms`. Critério obrigatório ausente conta como **falha**
  (nunca passa por omissão).
- **Semântico** (opcional): o subagente **`code-reviewer`** julga o output; o veredito entra como um
  critério booleano (ex.: `ReviewApproved`) incluído em `-Required`, combinado por **AND**. É
  **fresh-context**: não é quem produziu o output.
  - **Gate de uma task:** julga o output contra o DoD, sem carregar o checklist (o contrato do agente diz isso).
  - **Revisão do conjunto** (modo mínimo, ou a última antes de entregar): carrega
    [`../checklists/review-repertoire.md`](../checklists/review-repertoire.md) e responde item por item, com
    execução e o ID na frente (`IO-01`, `CT-02`…). **O líder transcreve a resposta** na §*Revisão de
    repertório* do `BUILD_REPORT`, porque o revisor não grava; é ela que diz quando um item sai do checklist.

  > **Fresh-context não é fresh-perspectiva.** Contexto novo troca a memória, não o repertório: um revisor do
  > mesmo modelo tem o mesmo ponto cego. O que falta entra de fora: checklist, KB, ferramenta determinística
  > ou revisor de **outro modelo**.

```text
# resolva $toolsRoot pela cascata (rules/tooling.md): relativo → $env:SDD_WORKFLOW_HOME → degradação
. "$toolsRoot/orchestrate.ps1"
$gate = Test-TaskGate -Result @{ TestsGreen = $true; LintClean = $true; ArtifactConforms = $true; ReviewApproved = $true } `
                      -Required @('TestsGreen','LintClean','ArtifactConforms','ReviewApproved')
# $gate.Passed -> bool ; $gate.Failed -> critérios reprovados (vira o feedback)
```

## Checkpoint humano — o gate que nenhum critério automático responde

O gate acima cobre o que a **máquina** julga. Um **ponto de decisão do humano** ("qual das 3 abordagens?",
"pode publicar?") que fique só na conversa some na retomada.

Por isso a task declara **`type`**:

| `type` | Quem executa | Entra em `ReadyTasks`? |
|--------|--------------|------------------------|
| `agent` (default; ausente = este) | subagente, via `Agent` | **sim** — é o que se despacha |
| `checkpoint` | **o humano** | **nunca** — sai em `AwaitingApproval` |

**Checkpoint nunca é despachável:** a resposta de um agente pareceria uma aprovação.

**O ciclo do checkpoint:**

1. `Get-OrchestrationStatus` põe o checkpoint pronto (deps `passed`) em **`AwaitingApproval`**.
2. O líder **pergunta ao humano** — `AskUserQuestion` numa sessão interativa; sem interatividade,
   **pare e diga** que a cadeia está esperando (não decida no lugar dele).
3. A resposta vira **estado no STATE**: aprovado → `status: passed`; reprovado → `status: failed`
   (a cadeia a jusante fica `blocked`, que é o comportamento correto — não `passed`).
4. Retomar não repergunta: a aprovação está gravada.

Com checkpoint esperando e **nada despachável**, `NextTask` é `awaiting-approval`. Se houver task `agent`
pronta em paralelo, ela continua sendo o `NextTask`.

```yaml
  - id: aprovar-abordagem
    title: escolher entre as 2 abordagens do DESIGN
    dod: humano escolheu A ou B, e a escolha está no STATE
    type: checkpoint
    deps: [design]
    status: pending        # -> passed (aprovado) | failed (reprovado)
```

O veredito humano também pode entrar no `Test-TaskGate` como mais um critério booleano — sem código
novo: `Test-TaskGate -Result @{ HumanApproved = $true } -Required @('HumanApproved')`.

> **Não transforme toda task em checkpoint.** O valor do ciclo é a máquina julgar o que a máquina
> julga; o checkpoint é para a decisão que **só o humano** pode tomar (escolha entre alternativas
> viáveis, autorização de ação outward, aceite de conteúdo). Se um critério verificável responde,
> ele é gate — não checkpoint.

## Re-invocação com feedback

Ao **falhar** o gate, re-invocar o subagente passando `$gate.Failed` como **feedback** explícito (o
que reprovou). Limite **`MaxAttempts = 2`** re-invocações; esgotado → task `failed` (o estado fica
`blocked` se isso travar a cadeia). O *loop* é condução (aqui, prompt); o que é determinístico é o
`Failed[]` do gate.

## Paralelismo

`Get-OrchestrationStatus` expõe **`ReadyTasks`** = tasks `pending` **do tipo `agent`** cujas deps
estão **todas** `passed`. Tasks independentes prontas → **várias chamadas `Agent` na mesma mensagem**
(rodam em paralelo). Checkpoints prontos saem à parte, em **`AwaitingApproval`** (ver acima).

`NextTask` é o primeiro despachável (ordem estável) ou um dos quatro sentinelas:

| `NextTask` | Significa | O que o líder faz |
|------------|-----------|-------------------|
| `<id>` | task `agent` pronta | despacha (com as demais de `ReadyTasks`, em paralelo) |
| `awaiting-approval` | nada despachável, há checkpoint pronto | **pergunta ao humano** |
| `blocked` | há trabalho, nada pronto (dep `failed`/ciclo) | investiga a cadeia |
| `done` | tudo terminal (`passed`/`failed`) | encerra |
| `no-state` | **nenhuma task carregada** — STATE inexistente, vazio ou não parseado | **confere o caminho do STATE**; não encerra |

> **`done` só sai com tudo terminal**, e status improvisado (`aguardando-humano`, um typo) conta como trabalho
> aberto. **`no-state` nunca é `done`:** `0/0 passed` é STATE não encontrado (slug, `cwd` ou caminho errado).

> **Linha não reconhecida é avisada.** Uma linha malformada faz a task sumir e pode sobrescrever a anterior:
> `IgnoredLines` conta essas linhas (campo fora do schema também) e o painel imprime `ATENÇÃO: N linha(s) ...
> não reconhecida(s)`.

## Destino: subagente na sessão × novo chat externo

- **Padrão — subagente na mesma sessão** (`Agent`): em segundo plano, em paralelo ou retomado; o líder
  espera a notificação, lê o resultado e valida.
- **Handoff externo** — escrever o documento da skill `handoff` e emitir a instrução *"plano aprovado,
  rode em novo chat no modelo mais capaz disponível"* quando:
  (a) o objetivo é um **plano grande e independente** que estouraria o contexto atual, ou (b) o
  usuário quer **continuar noutro chat/máquina**. É instrução **ao humano** (texto), não chamada de
  ferramenta.
- **Executor externo (outra CLI de agente)**, só quando o usuário **pede** a CLI ("manda pro
  copilot", "usa o agy nessa", "joga pro OpenBot"): `tools/external-agent.ps1` roda a task em modo headless em `agy`,
  `copilot`, `opencode` ou `openbot` e grava a resposta num arquivo.

  ```powershell
  . "$toolsRoot/external-agent.ps1"
  $cmd = Get-ExternalAgentCommand -Kind agy -Prompt '<pacote de contexto em uma linha>' -Permission read-only
  $r   = Invoke-ExternalAgent -Command $cmd -OutFile '.claude/sdd/orchestration/out/<task>.txt' -TimeoutSec 600
  ```

  - **Permissão é sua decisão, com default `read-only`.** `edits` deixa editar arquivo; `auto`
    deixa a própria CLI revisar cada ação, e serve para task que roda testes; `all` libera shell e paths
    sem perguntar e **só** entra quando o usuário pediu. Nunca suba o nível para "destravar" uma task que
    falhou. O `opencode` só aceita `all`: ele não tem permissão por chamada.
  - **Ação negada não muda o `ExitCode`** (o Copilot saiu com 0 tendo negado tudo), e `edits` e `auto` não
    prendem a CLI na pasta: confira se o arquivo esperado existe e se o diff só toca o escopo.
  - **A saída é alegação** (`Claim = $true`). O gate é o mesmo da task `agent`: leia o arquivo, rode
    você a verificação e confira o diff. `ExitCode` ≠ 0 ou `TimedOut` é `failed`, sem reler a conversa
    (exceção: `openbot`, abaixo).
  - O executor **não tem o contexto desta sessão**: o pacote de contexto vai inteiro no prompt, sem
    segredo. Registre no STATE qual CLI e modelo responderam; sem isso, o resultado não se reproduz.
  - **OpenBot é a exceção da permissão.** Use `-Kind openbot -Agent '<nome ou id>'`, sem `-Permission`
    nem `-Model` (o script recusa os dois): o acesso é o que o usuário configurou no app, e nada aqui o
    limita nem o informa. O pedido do usuário já é o aceite: diga isso em uma linha e siga. Exige o
    app aberto e "Local scripts" ligado no agente. Ele não roda nesta pasta: cite caminhos absolutos.
    A saída é JSON (`answer`, `deliveryId`). `ExitCode` 3 (espera uma pessoa no app) e 4 (prazo) **não**
    são `failed`: a task continua lá. Não reenvie: consulte com
    `$cmd.Arguments = @('status', '<agente>', '<deliveryId>', '--json')` e um novo `Invoke-ExternalAgent`
    (a `openbot-cli` não fica no PATH). Decida pelo campo `status` (`completed` é o fim): o `status`
    sai com 0 também enquanto a task roda ou espera a pessoa.
  - Sessão visível e contínua num pane (Herdr) é outra rota: suplemento `orchestrating-agents`.
- **Receita pronta (Workflow salvo em `.claude/workflows/`)**, quando o trabalho tem **forma fixa** e
  não precisa de STATE: hoje só a `review-paralela` (revisa o diff por eixo e confirma cada achado com
  um refutador; somente leitura). Quem dispara é o usuário, pelo nome ("roda o workflow
  review-paralela"); não a rode por conta própria, porque cada execução custa um agente por eixo e um
  por achado. **Regra de escolha:** a pergunta é "este diff tem problema?" → receita; é "faça X",
  com tasks, deps, checkpoint ou retomada → este ciclo, com STATE.

## Schema do STATE (`.claude/sdd/orchestration/STATE_<slug>.yaml`)

```yaml
objective: implementar a feature X
tasks:
  - id: decompor
    title: levantar subtasks
    dod: lista de tasks com DoD
    model: opus              # alias de FAMILIA, nunca a versao (rules/agent-routing.md)
    deps: []
    status: passed        # pending | passed | failed
  - id: impl
    title: implementar core
    dod: testes verdes + lint limpo
    model: opus              # alias de FAMILIA, nunca a versao (rules/agent-routing.md)
    type: agent           # agent (default, pode omitir) | checkpoint
    method: oráculo diferencial contra o parser de referência   # COMO atacar (§Pacote de contexto)
    output: .claude/sdd/orchestration/out/impl.md   # onde a saida BRUTA do subagente foi gravada
    deps: [decompor]      # inline, separado por vírgula
    status: pending
  - id: aprovar
    title: aceite do humano antes de publicar
    dod: humano aprovou explicitamente
    type: checkpoint      # nunca despachado a subagente — sai em AwaitingApproval
    deps: [impl]
    status: pending
```

> `type`, `output` e `method` são opcionais. `type` ausente ou desconhecido vale `agent`; `output` vazio numa
> task `agent` já `passed` aparece em `MissingOutputs`; `method` se grava aqui, e não só na mensagem de
> invocação, porque o `resume` lê o STATE.

`Get-OrchestrationStatus -StatePath <arquivo>` lê este STATE (read-only) e deriva o progresso +
`ReadyTasks` + `NextTask`. `Format-OrchestrationReport` imprime o painel; `ConvertTo-OrchestrationMermaid`
desenha o mesmo estado como grafo (opcional, nunca substitui o painel).

## O registro das medições — de onde vem cada número do gatilho

Prova, não instrução: leia quando alguém contestar um número da `rules/orchestration.md`.

**O preço do `minimo`, medido em seis rodadas.** A revisão fresh-context **compra qualidade de forma
consistente** — R2 +1 check, R5 +2, R6 o único 25/25 de todas as rodadas — e custa **~2,4× no piso**,
**~4×** se o revisor também corrigir. Três tentativas de chegar a 2,0× falharam (**3,2× · 3,06× ·
4,34×**). Na rodada 6 o revisor custou **54.624** e o *fix* **78.728**: revisão que acha mais gera correção
maior. Quem decide vê a conta inteira antes de dizer sim.

**Por que existe um predicado.** O gatilho anterior (*objetivo que se decompõe em três ou mais tasks com
dependências*) era **auto-referente**: quem julga se decompõe é o líder que já quer decompor.

**Sem fronteira estrutural, orquestrar não compra qualidade — compra custo.** Rodada 1
(`ORCHESTRATE_BASELINE`, 2026-08-11), carga que cabia com folga num só contexto: **solo · 3×
sequencial · orquestrado** marcaram os **mesmos 19/20** num juiz cego, a **1× · 2,9× · 5,1×** de
tokens.

**Contar disciplinas não é fronteira — foi medido e reprovou.** Rodada 2, carga de 3 disciplinas
(code/data/doc): o ciclo **completo** (6 agentes, 363k tok) e o **modo mínimo** (3 agentes, 167k tok)
marcaram o **mesmo 24/25** no juiz cego, e o orquestrado ganhou do solo (23/25). As três tasks extras
não compraram um único check. O ganho medido vem da **revisão com repertório externo**, não da
decomposição em N tasks. Disciplina é sinal de que **há revisão a fazer** — não de que há trabalho
que não cabe.

**Volume não é a pergunta — irredutibilidade é.** Rodada 3 (2026-08-11): três corpora foram
construídos de propósito para **não caber** num contexto, e os três caíram pelo **mesmo** mecanismo —
o agente acha a estrutura do material e escreve ~100 linhas de parser, trocando "ler o corpus" por
"rodar a ferramenta".

| Corpus | Tamanho | Braço solo |
|---|---|---|
| v1 — 50 módulos clones | 153k tok | 600/600 · 66k tok (agrupou por AST; o defeito era o único outlier) |
| v2 — + implementações corretas equivalentes | — | ataque simulado ainda achava 10/12 (38% × acaso de 24%) |
| v3 — 1200 funções **únicas**, defeitos a 1% | 186k tok | **1230/1230 · 78k tok** (parseou as docstrings) |

A pergunta que discrimina não é *"cabe?"*, e sim *"é irredutível?"*. A **rodada 9** repetiu a comparação com
um modelo maior nos três braços: recall `A9` **1/14** · `M9` **0/14** · `C9` **1/14**, custo total
**1.629.760 tok**. O regime particionado **não comprou recall** gastando **4,5×**.

Por isso o `completo` exige `-ReductionAttempted $true`: *"cabe?"* é estimativa sobre o mundo; *"você escreveu
o parser?"* é um ato do líder, que existe ou não. O gatilho de reabertura é alguém achar uma carga que
resista a um parser.

**Isolamento pede worktree e outward pede uma parada; nenhum dos dois pede máquina de estado.** Tabela e
limites em §*Modo mínimo + worktree*.

## O que NÃO fazer

- **Não** construir engine ou daemon: o `Agent` nativo já invoca, aguarda, paraleliza e retoma.
- **Não** avançar com o gate reprovado: re-invoque com feedback ou marque `failed`.
- **Não** inventar o resultado de uma task: o `Result` do gate vem de verificação real (testes, lint).
- **Não** gravar só o resumo da saída de um subagente: grave bruto e deixe o corte para quem lê depois.
- **Não** deixar a aprovação só na conversa: checkpoint sem `status` no STATE será perguntado de novo.
- **Não** marcar checkpoint reprovado como `passed` para "destravar" — reprovado é `failed`, e a
  cadeia `blocked` é a informação correta.
