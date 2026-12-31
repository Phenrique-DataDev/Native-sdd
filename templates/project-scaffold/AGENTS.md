# AGENTS.md

Contrato operacional **canônico** para qualquer agente de IA neste repositório — Claude
Code, Codex, Cursor e afins. O [`CLAUDE.md`](CLAUDE.md) só carrega este arquivo: instrução nova entra aqui.

> Precedência: regras de **projeto** (este arquivo + `.claude/rules/`) vencem as
> configurações globais do agente em caso de conflito.

## Antes de qualquer tarefa

Verifique [`.claude/rules/project-context.md`](.claude/rules/project-context.md):

- `status: template` ou placeholders `<...>` → projeto **não inicializado**. **Não pare:** avise do
  **`/setup`** na primeira linha, entregue a tarefa pedida com a stack deduzida do repositório e
  repita o aviso ao final. Só `/audit-agents` e `/train-kb` exigem o `/setup` antes.
- `status: active` → use stack, domínio e convenções de lá como **fonte de verdade**.

## O que é este repositório

Projeto que usa **Spec-Driven Development (SDD)**: a feature passa pelas fases que faltam
decidir; o que já está decidido vai direto pelo **Dev Loop**.

## Workflow SDD (sempre aplicado)

Cada fase consome o artefato da anterior. O BRAINSTORM sai quando o pedido já traz os requisitos, e o DESIGN,
quando não há decisão de arquitetura. Detalhes em
[`.claude/rules/workflow-sdd.md`](.claude/rules/workflow-sdd.md).

Brainstorm → Define → Design → Build → Ship; os artefatos de cada fase estão no mapa de `workflow-sdd.md`.

> No **Claude Code**, cada fase tem um command: `/brainstorm`, `/define`, `/spec`, `/build` e `/sdd-ship`.
> Em outras ferramentas, execute a fase manualmente seguindo o template correspondente em
> `.claude/sdd/templates/` (no Codex, há export das skills: ver o `README.md`).

## Regras sempre aplicadas (`.claude/rules/`)

<!-- sync-context:start:rules -->
- [`workflow-sdd.md`](.claude/rules/workflow-sdd.md) — as fases SDD e quando entrar em cada uma
- [`cli-first.md`](.claude/rules/cli-first.md) — verificar CLIs antes de implementar na mão
- [`docs-first.md`](.claude/rules/docs-first.md) — doc atual (context7) antes da memória ao escrever na KB; condicional, carrega ao ler `.claude/kb/`
- [`tooling.md`](.claude/rules/tooling.md) — resolver a camada `tools/` (`$toolsRoot`) antes de dot-source
- [`agent-routing.md`](.claude/rules/agent-routing.md) — quando delegar + política de modelo
- [`orchestration.md`](.claude/rules/orchestration.md) — **predicado**: o trabalho pede regime `completo`? protocolo em `postures/`
- [`artifact-first.md`](.claude/rules/artifact-first.md) — **predicado**: ≥2 variantes caras de refazer? protocolo na skill `decision-preview`
- [`semantic-search.md`](.claude/rules/semantic-search.md) — **predicado**: pergunta é paráfrase sobre prosa? catálogo primeiro; disciplina em `postures/`
- [`kb-taxonomy.md`](.claude/rules/kb-taxonomy.md) — KB em 4 camadas; condicional, carrega ao ler `.claude/kb/`
- [`documentation.md`](.claude/rules/documentation.md) — o resíduo documentável vai para `docs/`, não para a KB
- [`project-context.md`](.claude/rules/project-context.md) — stack/convenções deste projeto (`/setup`)
- [`complementary-repos.md`](.claude/rules/complementary-repos.md) — **predicado**: o registro existe? disciplina em `postures/`
<!-- sync-context:end:rules -->

> Sumário regenerado por `/sync-context`, para os harnesses que não varrem `.claude/rules/`. No Claude
> Code as rules já estão no contexto (as de área, com `paths:`, entram depois de ler, gravar ou editar um arquivo da área).

## Posturas sob demanda — **não** carregadas automaticamente

O protocolo destas chega com o command quando ele é invocado; o que vale sempre é o **gatilho**:

| Postura | Command (fonte única) | Gatilho — o sinal que a aciona |
|---------|----------------------|--------------------------------|
| Dúvida adversarial *in-flight* | [`/doubt`](.claude/commands/doubt.md) | decisão **cara de reverter**: arquitetura, schema, contrato público, dependência |
| Simular antes de aplicar | [`/simulate`](.claude/commands/simulate.md) | mudança de **alto risco**/blast-radius incerto (exige simulador de domínio) |
| Laço bounded "até o verde" | [`/iterate`](.claude/commands/iterate.md) | meta **verificável por máquina** (lint, suíte, type-fix) |
| Promover lição recorrente à KB | [`/learn`](.claude/commands/learn.md) | o hook `curation-nudge` avisa: candidatas novas no `SHIPPED` |
| Consolidar/compactar a KB | [`/reflect`](.claude/commands/reflect.md) | o hook `curation-nudge` avisa: KB acima do budget |

## Fila de trabalho (`BACKLOG.md`)

O que está identificado e ainda não foi feito vive em [`BACKLOG.md`](BACKLOG.md), na raiz. O critério
de entrada (dor observada · causa conferida no código · pronto verificável) e as regras de fechamento
estão no topo dele: leia antes de abrir ou fechar um item. **Não invente item para preencher o
backlog**: vazio é o resultado, não um problema.

## Documentação do projeto (`docs/`)

Documentação humano×LLM que **não entra na KB** (doc de código, ADR, runbook, registros de
acontecimentos, notas) vive em **`docs/`** — índice em [`docs/_index.md`](docs/_index.md) (gerado por
`/sync-context`). Quem escreve é o subagent `documenter` ou o `/document`; a disciplina está neles.
Distinta da KB (`.claude/kb/`, curada/agente-facing) e do `inbox/` (insumo que chega).

### Achar o que já foi decidido ou feito

Pergunta como "onde decidimos X?" ou "qual trabalho fez Y?": a primeira ação é `Read` de
`.claude/sdd/archive/_index.md` e `docs/_index.md`, **não `Grep`**: a pergunta raramente usa as palavras do
texto. Escolha a linha de mesmo significado e abra o arquivo antes de citar. Nenhuma serve?
`.claude/postures/semantic-search.md`.

## Domínios da KB

<!-- sync-context:start:kb -->
_(vazio — povoado por `/train-kb` e indexado por `/sync-context`; ver `.claude/kb/_index.yaml`)_
<!-- sync-context:end:kb -->

## Subagents

Use subagents quando uma tarefa for **independente e focada** o suficiente para se
beneficiar de contexto próprio (investigação, testes, exploração). Quando não há subagent
dedicado, a lógica da fase é **auto-contida**. Relatório que indica outro agente: chame-o com o que o
primeiro achou, ou diga ao usuário que falta esse passo.

- Catálogo genérico de **experts de papel** em [`.claude/agents/`](.claude/agents/); mapa de relações (gerado) em
  [`.claude/agents/AGENT_MAP.md`](.claude/agents/AGENT_MAP.md).
- Agentes **de domínio** não vêm no scaffold — surgem na curadoria (`/audit-agents`).

## Específico do Claude Code

- **Dispare os commands você mesmo**, com `Skill(skill: "define")`; não peça ao usuário que digite. **Exceções**,
  que só ele roda e você sugere: `/supplements` (instala skills e plugins por tema), `/update-skills` (atualiza
  as skills instaladas), `/simulate`, `/reflect` e `/learn`.
- Antes de um command que escreve, arquiva ou custa (`/build`, `/sdd-ship`, `/train-kb`, `/iterate`), diga o
  que vai rodar e por quê. Os read-only (`/status`, `/check`, `/doubt`) vão direto. Disparar não é pular fase.
- Skill do usuário com o mesmo nome vence o command. Se o conteúdo devolvido não for o deste projeto, leia
  `.claude/commands/<nome>.md` e siga esse arquivo.
- `@nome-do-agente` na mensagem: invoque esse subagente com o resto dela como tarefa.

## Convenções

- **Conventional Commits** (`feat:`, `fix:`, `chore:`, `docs:`…), mensagens em **pt-BR por default**.
  pt-BR é o default do scaffold, **não uma imposição** — se o seu time trabalha em outro idioma,
  troque **esta linha**: é ela que o [`git-workflow`](.claude/agents/git-workflow.md) consulta antes
  de escrever a mensagem, e não há campo de idioma em nenhum outro lugar do projeto.
- **Descreva a operação, não a metáfora.** Em arquivo, artefato, commit e prompt de subagente, use o
  verbo do que de fato acontece: "inspecionar o binário e listar os endpoints", "reproduzir a falha e
  coletar os logs", "ler o firmware do aparelho próprio". Evite metáfora bélica ou vaga ("atacar o
  app", "detonar", "quebrar"): ela não diz o que será feito, e quem lê (pessoa ou modelo) completa com
  o pior caso. Precisão não é disfarce: se a operação é contornar uma proteção, escreva isso; a
  autorização vem do `## Escopo e autorização` em `project-context.md`.
- **Enuncie propósito e autorização junto da capacidade.** Uma capacidade descrita sozinha não diz com
  que propósito nem sob que autorização; escreva-a já com o enquadramento que ela tem (artefato próprio
  ou autorizado, análise estática primeiro, saída clean-room). Vale sobretudo para `description` de
  agente e de skill, título e `name`, lidos fora da seção que os justifica. Sem trocar o termo técnico
  por eufemismo.
- `main` protegida: trabalho em branch de feature; merge só com confirmação explícita.
- **Não inventar dados** (usar só o que se pode verificar); **não versionar segredos**.
- **Git LFS:** os hooks do git ficam em `.githooks/` (`core.hooksPath`), e é lá que o `git lfs` grava
  `pre-push`, `post-checkout`, `post-commit` e `post-merge`. Commite os quatro junto com o
  `.gitattributes`: num clone sem o `pre-push`, o push sai sem o arquivo grande e sem erro, e o
  clone seguinte falha ao baixá-lo.
- **Qualidade verificável:** nada é "pronto" sem verificação real (lint, testes, critérios
  de aceite).
