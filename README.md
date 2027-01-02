<p align="center">
  <img src="docs/assets/native-sdd-banner.png" alt="Native-SDD" width="680">
</p>

<h1 align="center">Native-SDD</h1>

<p align="center">
  <a href="docs/VISAO.md">Visão</a> ·
  <a href="docs/USO.md">Uso</a> ·
  <a href="docs/HARNESS-CONTRACT.md">Harness Contract</a> ·
  <a href="README.en.md"><strong>English</strong></a>
</p>

<p align="center">
  <img alt="PowerShell 7+" src="https://img.shields.io/badge/PowerShell-7%2B-5391FE?logo=powershell&logoColor=white">
  <img alt="Claude Code" src="https://img.shields.io/badge/Claude%20Code-ready-D97757">
  <img alt="Spec-Driven Development" src="https://img.shields.io/badge/workflow-Spec--Driven%20Development-2EA043">
  <img alt="Plataformas: Windows, Linux e macOS" src="https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-0078D6">
  <a href="https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml"><img alt="Smoke do produto (Windows e Linux)" src="https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="Licença MIT" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

<p align="center">
  <strong>Versão atual: v1.0.40</strong> ·
  <a href="https://github.com/Phenrique-DataDev/Native-sdd/releases/tag/v1.0.40">o que mudou nela</a> ·
  <a href="https://github.com/Phenrique-DataDev/Native-sdd/releases">todas as releases</a>
</p>

---

> Um **scaffold genérico e sem contexto de tarefa** que se **auto-otimiza** na inicialização
> (cura agentes + treina uma KB de domínio) para rodar **Spec-Driven Development (SDD)** com
> velocidade, consistência e qualidade — do **onboarding da máquina** à **execução do projeto**.
>
> *A generic, task-context-free scaffold that self-optimizes on init (curates agents + trains a
> domain KB) to run Spec-Driven Development with speed, consistency and quality.*

## Em 1 minuto / In one minute

- **O que você ganha:** um comando prepara a máquina, e cada projeto novo nasce com as fases do SDD
  (`/brainstorm` → `/define` → `/spec` → `/build` → `/sdd-ship`), o `/dev` para quando nada falta decidir, o
  `/check` e um pre-commit que bloqueia segredo antes do commit.
- **O mínimo para começar:** instalar, criar o projeto com `nsp <pasta>` (perfil `mvp`, o padrão),
  abrir o Claude Code nele e rodar `/setup`. Os passos estão no [Início rápido](#início-rápido--quickstart).
- **O resto é opcional e só entra se você pedir:** o perfil `full` (orquestração, `/max`),
  os suplementos por tema e o herdr.
- **Antes de instalar, dá para ver o que muda:** `-Check` só relata, e `-DryRun` lista cada ação
  sem executar; nenhum dos dois altera a sua configuração. Ver [Instalar](#1--instalar--deixa-a-máquina-pronta-deps--claude-pessoal).
- **Ferramentas:** nativo no Claude Code; medido ao vivo no Codex (GPT), no Copilot e no Antigravity
  (Gemini), com o guard de comando destrutivo nos três (no Antigravity ele não pergunta quando as
  permissões estão puladas). Cursor e OpenCode têm só o guard como hook, sem rodada ao vivo. Ver
  [Ferramentas suportadas](#nativo-no-claude-code-medido-nas-demais--native-in-claude-code-measured-in-the-rest).
- **Não é para você se:** você quer só um `CLAUDE.md` e meia dúzia de comandos, ou precisa de suporte
  medido numa ferramenta que ainda não foi verificada. Veja também a
  [comparação com Spec Kit e OpenSpec](docs/VISAO.md#alternativas-spec-kit-e-openspec).

## Para quem é / Who it's for

| Se você constrói… | O que o scaffold te dá |
|---|---|
| **Um jogo** (Unity, Godot, Unreal) | O `/adapt` reconhece a engine pelo marcador do projeto, e a oferta de CI diz por que recusa Unity e Unreal. O `/supplements gamedev` instala os plugins oficiais da Unity e da Epic Games. O DEFINE tem a seção **Julgamento humano** para o que nenhum número decide (game feel, dificuldade), com quem julga e o que conta como aprovado. A `visual-check` tira screenshot de uma janela Godot num tamanho que ela prova antes. |
| **Algo em cima de um LLM** | Declarar o componente LLM no DEFINE transforma o AT dele numa **taxa sobre N casos fixos**, com baseline e juiz, em vez de uma rodada de sorte. O DESIGN registra que passo o código decide e qual o modelo decide. O `security-reviewer` trata saída do modelo, documento recuperado e resultado de tool como entrada não confiável (OWASP Top 10 for LLM Applications). O `/supplements ai` traz Agent SDK, MCP server e plugins. |
| **Pipeline de dados** | O `/adapt` detecta projeto Python e dbt. O `/supplements data` traz o data-agent-kit, as boas práticas de ClickHouse e as skills de DuckDB. |
| **Uma interface web** | O agente `designer` em três modos (refinar uma tela, seguir uma fonte do Figma, criar do zero), a `visual-check`, que fotografa a página em larguras comprovadas antes de alguém dizer "pronto", e a trilha de redesign do `/dev`, que mostra antes e depois para aprovação antes de mexer no código. |
| **Num código que já existe** | O `/adapt` detecta a stack e a higiene (testes, CI, docs), absorve o `.claude/` que já existir sem sobrescrever e passa ao `/curate`. |

*English version of this page, including who it's for: [README.en.md](README.en.md).*

---

## O que é / What it is

Um framework para rodar **SDD com Claude Code**, que qualquer pessoa clona e usa nos próprios
projetos. Ele junta quatro coisas:

- **Onboarding:** um comando prepara a máquina (CLIs, Claude Code, `~/.claude/`).
- **Scaffold:** todo projeto novo nasce com o `.claude/` das fases do SDD.
- **Curadoria:** dentro do projeto, ele gera os agentes do domínio, treina a KB e mantém os índices.
- **Verificação:** nada é "pronto" sem lint e teste reais, e o teste tem de reprovar sem o fix. O
  [smoke](https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml) cria um projeto `mvp` e um `full` em Windows e
  Linux a cada release.

> **Visão completa** em [`docs/VISAO.md`](docs/VISAO.md) · **Guia de uso ponta a ponta** em
> [`docs/USO.md`](docs/USO.md) · **O que já foi medido**, cada número com o comando que o mediu, em
> [`docs/MEDICOES.md`](docs/MEDICOES.md) · **Comparado com o Spec Kit e o OpenSpec** em
> [`docs/VISAO.md`](docs/VISAO.md#alternativas-spec-kit-e-openspec).

## SDD em 30 segundos / SDD in a nutshell

**Spec-Driven Development (SDD)** é desenvolver guiado por **especificação**: em vez de pular
direto ao código, a feature passa pelas fases que ainda faltam decidir, e cada fase produz um
**artefato** que alimenta a próxima — as decisões ficam explícitas e verificáveis *antes* de
virar código. O caminho depende do que falta decidir, não do tamanho:

| Falta decidir | Caminho |
|---------------|---------|
| Nada: as regras estão no pedido ou no projeto | `/dev` |
| Requisito, regra ou critério de aceite | `/define` → `/build` → `/sdd-ship` |
| Também a arquitetura | `/define` → `/spec` → `/build` → `/sdd-ship` |
| O que construir | `/brainstorm` antes do `/define` |

| Fase | Comando | O que significa |
|------|---------|-----------------|
| **0 · Brainstorm** | `/brainstorm` | Explorar a ideia e reduzir incerteza **antes** de fixar requisitos |
| **1 · Define** | `/define` | Capturar **requisitos** e critérios de aceite — o *quê* e quando está "pronto" |
| **2 · Design** | `/spec` | Definir **arquitetura** e a spec técnica — o *como* construir |
| **3 · Build** | `/build` | **Implementar** com verificação real (lint/testes) + relatório de build |
| **4 · Ship** | `/sdd-ship` | **Encerrar**: arquivar a feature e registrar as lições aprendidas |

> Você pede a feature e as fases rodam em sequência, sem parar entre elas. O agente só para por decisão sua: lacuna
> que muda o resultado, algo que já existe e basta, escolha cara de reverter ou o merge na `main`.

## Início rápido / Quickstart

```mermaid
flowchart LR
    A["1 · Instalar"] --> B["2 · Criar projeto"] --> C["3 · Setup"] --> D["4 · Curadoria"] --> E["5 · Ciclo SDD"]
```

### 1 · Instalar — deixa a máquina pronta (deps + `~/.claude` pessoal)

O bootstrap instala a **última release com tag**, não o que estiver na `main`: ele resolve a tag,
mostra qual baixou (`release: vX.Y.Z`) e falha com mensagem clara se não conseguir. As versões e o
que mudou em cada uma estão em [Releases](https://github.com/Phenrique-DataDev/Native-sdd/releases).
Para instalar a `main`, peça explicitamente (`-Ref main` / `--ref main`; a sintaxe completa está no
[`docs/USO.md`](docs/USO.md)). Dá para ler o script antes de rodar:
[`bootstrap.ps1`](onboarding/bootstrap.ps1) · [`bootstrap.sh`](onboarding/bootstrap.sh).

*The bootstrap installs the **latest tagged release**, not `main` (opt in with `-Ref main` /
`--ref main`). See [Releases](https://github.com/Phenrique-DataDev/Native-sdd/releases) for
versions and notes.*

**Antes de instalar, veja o que muda.** O instalador mexe no `~/.claude` e no profile do shell, e dá
para conferir isso antes:

| Quero… | Windows | Linux e macOS |
|---|---|---|
| só ver o que falta, sem escrever nada | `iex "& { $(irm <url do bootstrap.ps1>) } -Check"` | `curl -fsSL <url do bootstrap.sh> \| bash -s -- --check` |
| ver cada ação, sem executar | `... } -DryRun"` | `... \| bash -s -- --dry-run` |
| não mexer na minha configuração do `~/.claude` | `... } -ProjectOnly"` | `... \| bash -s -- --project-only` |

Nos três casos, o bootstrap ainda guarda o código baixado em `~/.claude/.native-sdd-src`, que é o
cache de onde o instalador roda. A configuração (`settings.json`, rules, commands) e o profile do
shell não mudam com `-Check` nem com `-DryRun`. Na instalação normal, o instalador faz backup antes de
sobrescrever (`<arquivo>.bak-<data>`, ao lado do original). O `-ProjectOnly` instala só as CLIs e o
atalho `nsp`: os guards que moram no `~/.claude` ficam de fora, e o projeto fica só com o pre-commit
anti-segredo (a saída avisa).

*Before installing: `-Check` only reports, `-DryRun` lists each action, and `-ProjectOnly` leaves
your `~/.claude` configuration alone. The bootstrap still caches the downloaded source in
`~/.claude/.native-sdd-src`. A normal install backs up what it overwrites (`.bak-<date>`).*

```powershell
# Windows — sem clonar, num PowerShell
irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.ps1 | iex
```

> Em automação ou CI, embrulhe num processo próprio
> (`pwsh -NoProfile -Command "irm … | iex"`): aí o processo sai com o código do instalador, 0 ou 1.

```bash
# Linux e macOS — sem clonar (precisa de bash + curl + tar; o script avisa se algo faltar)
curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.sh | bash
```

> **No macOS com Apple Silicon** as dependências vêm pelo **Homebrew** (instalado se faltar) e o
> PowerShell pelo tarball oficial da Microsoft — por isso o instalador pede a **senha de administrador
> uma vez**. **No Mac Intel** nada disso é preciso: o Homebrew não publica mais pacotes prontos para
> Intel, então cada ferramenta vem do binário oficial do projeto, com o SHA-256 conferido, para
> `~/.local`. Nos dois, no fim, **abra um Terminal novo**: é ele que carrega o `pwsh` e o atalho `nsp`.
> O que foi validado em cada um está em [Requisitos](#requisitos--requirements).

<details>
<summary>Prefere clonar o repo primeiro?</summary>

```powershell
git clone https://github.com/Phenrique-DataDev/Native-sdd.git
cd Native-sdd
onboarding/install.ps1        # Windows
bash ./onboarding/install.sh  # Linux e macOS
```
</details>

Flags (`-Check`/`--check`), limitações conhecidas e detalhes: [`docs/USO.md`](docs/USO.md#1-preparar-a-máquina--installps1-windows--installsh-linuxmacos).

### 2 · Criar — copia o scaffold genérico (atalho global instalado no perfil do seu shell)

```powershell
nsp <nome-do-seu-projeto> -Open
```

> **`<nome-do-seu-projeto>` é você quem escolhe** — troque pelo nome real (ex.: `radar-vendas`). Ele
> vira a **pasta** criada e o **nome do projeto**. Aceita caminho (`C:\dev\radar-vendas`,
> `~/dev/radar-vendas`) e `.` para equipar a pasta atual. Rodando `nsp` **sem nome**, ele **pergunta**.
> No Windows, `nsp` é o alias de `New-SddProject`; no Linux e no macOS só existe `nsp`.

> Projeto **já existente** (brownfield)? Rode `/adapt` — detecta a stack e a higiene
> (testes/CI/docs), **absorve** `.claude/` já aplicado (preserva o que existe, nunca sobrescreve)
> e delega ao `/curate`.

### O que o projeto novo recebe — perfil `mvp` por padrão

Sem flag, `nsp` cria o projeto no perfil **`mvp`**: as rules do núcleo (`workflow-sdd`,
`project-context`, `cli-first`, `tooling` e `complementary-repos`, mais as condicionais `docs-first`
e `kb-taxonomy`, que só carregam ao ler a KB), as fases do SDD, o `/dev`, a curadoria e os hooks
git anti-segredo. Ficam de fora o `/orchestrate` e o `/max`, que servem para sessões
longas com vários agentes. Pela estimativa de 2026-12-31, o `mvp` carrega ~11,3k
tokens de contexto fixo por sessão, contra ~15,6k do `full`.

```powershell
nsp <nome> -Profile full                # projeto novo com tudo
nsp <caminho> -Update -Profile full     # liga o resto num projeto que já existe
```

Por que o `mvp` é o default, e quando o `full` compensa: [`docs/USO.md`](docs/USO.md) e
[`docs/MEDICOES.md`](docs/MEDICOES.md).

### Atualizar o framework

Atualizar são **duas camadas independentes**, e é normal confundi-las — a maioria dos "o update não
funcionou" é ter feito só a primeira:

| | O que atualiza | Comando | Como conferir |
|---|---|---|---|
| **1 · Máquina** | `~/.claude` pessoal + o atalho `nsp` | o mesmo `bootstrap` da instalação (acima) | `~/.claude/.native-sdd-version` |
| **2 · Cada projeto** | os arquivos `.claude/` **daquele** projeto | `nsp <caminho> -Update` | `<projeto>/.claude/.scaffold-version` |

O scaffold é **copiado, não linkado** — por isso a camada 2 existe, e você a repete em cada projeto
que quiser atualizar. Rode a 1 primeiro (é ela que traz o `nsp` novo), **reabra o terminal**, e só
então a 2.

```powershell
nsp <caminho-do-projeto> -Update -DryRun   # mostra o plano, sem escrever nada
nsp <caminho-do-projeto> -Update           # aplica
```

O update **preserva o que você customizou**. Cada arquivo é classificado contra o
`.claude/.scaffold-manifest` (o hash do que foi **entregue** na criação): `intacto` → atualiza ·
`novo` → cria · **`conflito`** (você editou **e** o template mudou) → **não toca, e lista**, com o comando
que mostra o que mudou no template; o aviso só volta se o template mudar de novo. Arquivos **seus**, fora do
template, nunca são tocados. `-Force` sobrescreve o customizado (com backup).

> O baseline fica no projeto, então o upgrade funciona sem git e sem a pasta do framework. Projeto anterior a ele é
> **adotado** na primeira execução, sem sobrescrever o que diferir. Detalhes: [`docs/USO.md`](docs/USO.md).

<details>
<summary><b>O update não funcionou</b></summary>

Compare os dois marcadores com a versão esperada:

```powershell
Get-Content "$env:USERPROFILE\.claude\.native-sdd-version"      # camada 1 (máquina)
Get-Content "<caminho-do-projeto>\.claude\.scaffold-version"    # camada 2 (projeto)
```

Se a **camada 1** não avançou, rode o instalador do cache, com log. O `-Force` refaz mesmo que a versão pareça igual:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass `
  -File "$env:USERPROFILE\.claude\.native-sdd-src\onboarding\install.ps1" -Force `
  *>&1 | Tee-Object "$env:TEMP\sdd-install.log"
```

Se a **camada 2** não avançou, leia o plano do `-DryRun`: ele diz, arquivo por arquivo, o que seria tocado e o que é
`conflito`. Erro de *parse* ou caracteres corrompidos no log indica versão anterior à `0.9.1`: atualize a camada 1 primeiro.

</details>

### 3-4 · Setup + Curadoria — dentro do projeto, no Claude Code

```
/setup        # preenche o contexto do projeto (stack, domínio, convenções)
/curate         # especializa: cura agentes + treina a KB + sincroniza os índices
```

`/curate` roda `/audit-agents`, `/train-kb` e `/sync-context` e fecha com uma nota de clareza do objetivo (piso 12/15), um
resumo para você confirmar e a pergunta sobre repositório existente a aproveitar (`/adapt` absorve, `/complementary-repos`
só consulta). Depois, o hook `curation-nudge` avisa uma vez quando a curadoria fica desatualizada, sem alterar nada.

### 5 · Executar — o ciclo SDD

```
/brainstorm → /define → /spec → /build → /sdd-ship
```

O `/brainstorm` sai quando o pedido já traz os requisitos, e o `/spec`, quando não há decisão de arquitetura.

## Dia a dia / Daily loop

Instalar, criar, `/setup` e `/curate` são **uma vez por projeto**. No uso recorrente, comece por **`/status`**: ele só lê e
mostra git, fase SDD em andamento, `inbox/`, saúde da KB e o próximo passo recomendado.

| O `/status` mostrou… | Próximo passo |
|----------------------|---------------|
| Projeto não inicializado | `/setup` → `/curate` |
| Curadoria incompleta ou desatualizada | o comando indicado (`/curate`, `/sync-context`, `/reflect`, `/learn`…) |
| Feature SDD aberta | próxima fase (`/define` → `/spec`, se houver arquitetura a decidir → `/build` → `/sdd-ship`) |
| Item novo no `inbox/` | `/brainstorm` ou `/define`, ou `/dev` se nada falta decidir |
| Tudo em dia | `/brainstorm` para feature nova, ou `/dev` |

## Modo MAX / Max mode

*(Perfil `full`.)* Para um bloco de trabalho denso ou autônomo, **`/max`** liga um modo em que o agente lê todo o contexto do
projeto, recomenda modelo e raciocínio maiores (sem trocar à força), delega a experts via `/orchestrate` e pergunta menos no
que não é crítico. `/max off` desliga, `/max status` mostra o estado, e ele expira sozinho.

**Os guardas continuam ativos.** O MAX não toca hooks nem settings, não usa `bypassPermissions` e não afrouxa lint, teste ou
gate. Ao ligar, um aviso mostra o que foi reduzido e o que segue protegido.

## O que tem dentro / What's Inside

```
onboarding/     Instalador da máquina e criação de projetos (Windows, Linux e macOS)
templates/      O que é copiado: project-scaffold (o .claude/ por projeto), global-claude (~/.claude),
                managed-policy (opt-in) e supplements (skills opt-in)
tools/          Lints, runner de verificação (check.ps1) e a lógica dos commands, em PowerShell
methodology/    A metodologia escrita: onboarding, execução e padrões
docs/           Visão, guia de uso, medições e contrato de hooks
```

O repositório de desenvolvimento tem ainda `features/` (backlog e validação), `.claude/`, os testes e o `CHANGELOG.md`, que
não vêm no template.

## Conceitos-chave / Key Concepts

O coração do framework é o `.claude/` que cada projeto recebe:

| Peça | O que é | Onde |
|------|---------|------|
| **Commands** | Slash commands auto-contidos — uma fase/ação por comando | `.claude/commands/` |
| **Rules** | Contexto **sempre ativo** (workflow SDD, CLI-first, e a orquestração no `full`); a `docs-first` e a taxonomia da KB são **condicionais** (`paths:`) e só carregam quando a sessão lê algo em `.claude/kb/`. Regra que o usuário declara para uma parte do projeto vira **rule de área** (`postures/path-rules.md`) | `.claude/rules/` |
| **Agents** | **12 experts de papel** universais (ver [Agentes](#agentes--agents)); os de **domínio** surgem na curadoria | `.claude/agents/` |
| **KB** | **4 camadas**, começa vazia: `business` (regra de negócio) · `tools` (tecnologia geral, via context7) · `implementation` (o que construímos) · `operations` (runbooks) | `.claude/kb/` |
| **Docs** | Documentação humano×LLM **fora da KB** (doc de código/ADR, runbook, registros); produzida pelo `documenter` / `/document` | `docs/` |
| **Skills** | Capacidades sob demanda — **internas** (`decision-preview`, `grill-me`, `handoff`, `page-to-markdown`, `visual-check`) ou **de terceiro** via `/supplements` (opt-in) | `.claude/skills/` |
| **Hooks** | `curation-nudge` (staleness) · `supplement-hint` (lembra o `/supplements`) · `complementary-repo-guard` (repo de referência read-only). Os guards de segurança (`secret-guard`, `destructive-guard`) moram no `~/.claude` e o projeto os herda; os hooks git anti-segredo (`pre-commit`, `pre-merge-commit`) ficam em `.githooks/` | `.claude/hooks/` |
| **AGENTS.md** | Contrato **canônico** para qualquer agente (Claude/Codex/…); `CLAUDE.md` só o carrega | raiz do projeto |

## Agentes / Agents

O scaffold traz **12 subagents de papel/disciplina** — **universais** (agnósticos de stack), não de
tecnologia. Cada um tem um escopo distinto e é invocado pela ferramenta `Agent` (sozinho ou em cadeia)
quando a tarefa se beneficia de **contexto próprio**.

| Subagent | `role` | Para quê |
|----------|--------|----------|
| `explorer` | search | Localizar código / entender arquitetura antes de implementar |
| `code-reviewer` | review | Revisão **ampla** de diff/PR (bugs, segurança, aderência, simplicidade) |
| `test-writer` | testing | Escrever/completar testes cobrindo os Acceptance Tests |
| `git-workflow` | vcs | Higiene de repo: conventional commits, branches, PRs, `.gitignore` |
| `security-reviewer` | security | **Profundidade** em segurança: segredos, injeção, authn/authz, deps |
| `debugger` | debug | A partir de falha/stacktrace: isolar **causa-raiz** e propor o fix mínimo |
| `validator` | validation | Verificar **conformidade do resultado** à spec/AT (roda e observa) |
| `documenter` | documentation | Documentar/registrar em `docs/` (humano×LLM, **fora da KB**), nunca-destrutivo |
| `external-observer` | observation | Observar um **alvo externo/opaco** e confrontá-lo com referência ou inferir sua lógica — read-only |
| `reverse-engineer` | reverse-engineering | Entender um **artefato local sem fonte** (binário, ASAR, APK, .NET, captura salva) — estático primeiro, saída clean-room |
| `designer` | design | Criar/revisar/refinar **UI/frontend** — shape→craft→audit (a11y, anti-slop, motion) |
| `tracker` | tracking | Instrumentar/revisar **tráfego e traqueamento** — consent-first, dedup, PII hasheada |

Cada agente declara `role` e `connects_to` no frontmatter — um **grafo** de quem costuma encadear com
quem, materializado em [`AGENT_MAP.md`](templates/project-scaffold/.claude/agents/AGENT_MAP.md). O líder
escolhe o expert (ou a cadeia) pelo tipo de tarefa (no `full`, com a rule [`agent-routing.md`](templates/project-scaffold/.claude/rules/agent-routing.md)).
Todos usam `model: inherit` (escala para `opus` por-invocação, sem hardcode). Agentes de **stack/domínio**
não vêm no scaffold — são gerados sob demanda pela curadoria (`/audit-agents`) a partir do projeto real.

## Comandos / Commands

Todos auto-contidos, em `.claude/commands/`. A `description` de cada um diz quando usar.

| Comando | Papel |
|---------|-------|
| `/setup` | Preenche o contexto do projeto (`project-context.md`) |
| `/curate` | **Especializa o scaffold**: orquestra `/audit-agents` → `/train-kb` → `/sync-context` com uma aprovação no começo, e fecha com **nota de clareza do objetivo + resumo p/ confirmar** e a checagem de reaproveitar repo/pasta existente |
| `/adapt` | Adota projeto **existente** (brownfield): detecta stack + higiene, **absorve** `.claude/` já aplicado e delega ao `/curate` |
| `/audit-agents` | Cura agentes de domínio nas lacunas do projeto |
| `/train-kb` | Povoa a KB por **ondas** (camada `tools/` puxa doc atual via context7) |
| `/sync-context` | Regenera índices/ponteiros (`AGENT_MAP`, `kb/_index.yaml`) com o estado curado; também abre o projeto num mapa interativo |
| `/update-skills` | Inventaria e atualiza skills (global + projeto), preservando as custom |
| `/skill-gap` | Detecta brecha de skill nas ondas da KB e gera o esqueleto faltante |
| `/supplements` | **Repertório curado** de skills/plugins por disciplina: lista por tema e instala (opt-in, user-scoped) |
| `/brainstorm` → `/define` → `/spec` → `/build` → `/sdd-ship` | As **fases** do SDD |
| `/dev` | Dev Loop — direto ao código, quando nada falta decidir |
| `/review-diff` | Revisa PR ou diff |
| `/doubt` | Dúvida adversarial *in-flight* antes de firmar uma decisão (revisor fresh-context) |
| `/orchestrate` | *(perfil `full`)* Protocolo líder→subagentes p/ um objetivo/plano aprovado (gate por task) |
| `/iterate` | **Laço bounded "até o verde"**: martela uma meta verificável em sandbox (`worktree`), merge é humano |
| `/reflect` | Consolida/compacta a KB quando cresce (MERGE/COMPRESS/PRUNE), preservando regras+casos |
| `/learn` | Promove uma **lição recorrente** do acervo de `SHIPPED` a uma entrada de KB `operations` |
| `/document` | Documenta/registra em `docs/` (humano×LLM, fora da KB), nunca-destrutivo |
| `/simulate` | Simula uma mudança/fix **antes de aplicar** (isolado, nunca-destrutivo) |
| `/status` | **Início de sessão** — painel read-only (git, fase SDD, inbox, memória, staleness) + ▶ próximo passo |
| `/check` | Valida a **conformidade** dos artefatos curados (`.claude/`) — veredito read-only |
| `/guards-check` | **Health-check do runtime** dos guards de segurança — prova que os hooks ainda disparam |
| `/max` | *(perfil `full`)* **Modo de operação máxima** sob demanda — permissão-só, guardas mantidos; `/max off` desliga |
| `/complementary-repos` | **Repositórios complementares de referência** — consulta read-only, nunca vendoriza |

## Princípios / Philosophy

Os cinco princípios (genérico, auto-otimizado na inicialização, SDD como espinha, Claude-first portável e qualidade
verificável) estão na [Visão](docs/VISAO.md#princípios). O da segurança fica aqui:

**Segurança em camadas, sem barrar.** A rede é de hooks, não de prompt: git **pre-commit** e **pre-merge-commit** bloqueiam
segredo no commit; o **secret-guard** confirma commit, push e leitura de `.env`; o **destructive-guard** confirma `rm -rf` e git
destrutivo; a **managed policy** (opt-in) nega o que é inviolável. O `defaultMode: auto` reduz prompts sem desligar os hooks.

## Desenvolvimento / Development

> Vale para o repositório de **desenvolvimento**: a cópia distribuída não traz `tools/tests/`,
> `onboarding/tests/` nem o `ci.yml`, e o `check.ps1` não passa inteiro nela.

Antes de abrir um PR, rode a mesma verificação do CI:

```powershell
pwsh tools/check.ps1              # lints + Pester; numa branch de trabalho, só as suítes que o diff alcança
pwsh tools/check.ps1 -SkipPester  # só os lints
pwsh tools/check.ps1 -Full        # tudo
```

Depois do `install.ps1`, o atalho **`sddcheck`** roda o mesmo runner de qualquer pasta e repassa as flags. Para o caminho
POSIX: `pwsh tools/e2e-linux.ps1` sobe um container com a suíte em Linux, e `bash onboarding/tests/e2e-macos-local.sh` roda o
e2e num Mac, num HOME descartável.

## Nativo no Claude Code, medido nas demais / Native in Claude Code, measured in the rest

O suporte é por **ferramenta**, a CLI que roda o modelo, e não por modelo. Todas leem o mesmo
contrato, o `AGENTS.md` do projeto. O que muda é quanto do resto (skills, hooks, papéis de agente)
chega a cada uma.

| Ferramenta | Modelos | Nível | O que chega | Como foi verificado |
|---|---|---|---|---|
| **Claude Code** | Claude | nativo | tudo: commands, skills, hooks, subagents, rules com `paths:` | o CI a cada release e o [smoke](https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml) deste repositório |
| **Codex CLI** | GPT | medido ao vivo | `AGENTS.md`, skills e papéis de agente exportados, e o guard de comando destrutivo como hook | e2e 3/3 com `gpt-5.6-terra`, com o guard bloqueando de verdade ([`MEDICOES.md`](docs/MEDICOES.md#o-scaffold-fora-do-claude-code-codex)) |
| **Hermes Agent** | vários | medido ao vivo | `AGENTS.md` e as rules num `.hermes.md`; as skills exigem configurar `skills.external_dirs` | A/B com `gpt-5.6-terra`: 0/2 sem o `.hermes.md`, 2/2 com ele |
| **Cursor**, **OpenCode** | vários | só fixtures | o guard de comando destrutivo como hook (opt-in) | testes com payloads tirados da documentação de cada um, sem rodada ao vivo |
| **GitHub Copilot CLI** | GPT e outros | medido ao vivo | `AGENTS.md`, `CLAUDE.md`, as rules e todas as skills e commands, direto de `.claude/`, sem export. Os hooks do projeto rodam pelo campo `powershell` no Windows. O instalador grava o guard em `~/.copilot/hooks/` quando acha o `copilot` | contrato e skills passaram com `gpt-5.6-luna`; o guard pediu confirmação com a razão, mesmo com `--allow-all-tools`, e a pasta ficou intacta (Windows, 2026-10-18) |
| **Antigravity CLI** (sucessor do Gemini CLI) | Gemini e outros | medido ao vivo | `AGENTS.md` e todas as skills depois do `Export-CodexHarness`. O instalador grava o guard no `~/.gemini/config/hooks.json` quando acha o `agy` | contrato e skills passaram com `gemini-3.8-flash-high`; o guard responde `force_ask` com a razão, mas com `dangerouslySkipPermissions` ou no `agy -p` o agy aprova sozinho e o comando roda (medido). Com permissões normais, não medido |

Para o Codex e o Hermes, rode no projeto `Export-CodexHarness -ProjectRoot .` (de
`tools/harness-export.ps1`). Ele gera o `.agents/skills/`, o `.codex/hooks.json` e o `.hermes.md`.
É opt-in, e é preciso reexportar quando os commands, as skills ou as rules mudarem. O instalador só
instala o Claude Code: as outras CLIs ficam por sua conta. Se o `copilot` ou o `agy` já estiver no
PATH, ele grava o guard para cada um (passo A2k; `-Check`/`-DryRun` mostram o que seria gravado).

## Requisitos / Requirements

- **Windows, Linux e macOS 15+** — implementação real e validada em CI (macOS no runner arm64
  `macos-26` quando muda o que ele valida, e no `macos-15` e no `macos-26-intel` sob demanda). O Mac Intel foi validado num aparelho físico
  (macOS 26, 2026-12-24); o runner Intel do CI ainda não rodou. A instalação do Homebrew do zero não é exercida em nenhum. O runtime
  do framework é o **PowerShell 7+** em todo SO (instalado pelo próprio onboarding).
- **Claude Code** (CLI/desktop). O onboarding instala as CLIs esperadas (`git`, `gh`, `node`,
  `python`, `uv`, `jq`, `yq`, `ripgrep`): no **Windows** via `install.ps1` (winget); no **Linux**
  via `install.sh` (apt/dnf/pacman); no **macOS** via `install.sh` (Homebrew + tarball oficial do `pwsh`;
  no Intel, binários oficiais em `~/.local`).
- **context7 MCP** — opcional, registrado em escopo de usuário. O próprio servidor diz ao modelo quando consultá-lo; o framework
  só acrescenta a proveniência (`source`, `lib_id`, `checked_at`) ao escrever a camada `tools/` da KB.
- **herdr** — opcional (`install.ps1 -WithHerdr`): multiplexador de agentes no terminal, binário de terceiro. A versão é pinada
  em [`onboarding/herdr/herdr.psd1`](onboarding/herdr/herdr.psd1), e o instalador aborta se o SHA-256 não conferir.

## Apoie o projeto / Support this project

O projeto é mantido de forma **independente**. Se ele te poupou tempo, considere apoiar:
**qualquer valor** ajuda a manter o desenvolvimento.

*Maintained independently. If it saved you time, consider supporting it — any amount helps.*

**PIX (Brasil)** — chave aleatória / random key:

```
b784c378-b3e4-4617-8dbb-ca6c5b722a8f
```

## Licença / License

[MIT](LICENSE): você pode usar, modificar e redistribuir, inclusive em uso comercial, desde que o
aviso de copyright vá junto.

*MIT-licensed: use, modify and redistribute, commercially included, as long as the copyright notice
is kept.*

## Autor / Author

Feito por **Pedro Henrique Lopes** — Engenheiro de Dados · Analytics Engineer · IA aplicada.

- **LinkedIn** — [pedro-henrique-lopes-datadev](https://www.linkedin.com/in/pedro-henrique-lopes-datadev/)
- **GitHub** — [@Phenrique-DataDev](https://github.com/Phenrique-DataDev)

> *Built by Pedro Henrique Lopes — data engineer · analytics engineer · applied AI.*

## Idioma / Language

Documentação **bilíngue**: estrutura e narrativa em **português**, termos e nomes de artefato em
**inglês** (padrão das ferramentas e eventual compartilhamento público).
