# Guia de uso · da máquina ao SDD

> Como usar a metodologia de ponta a ponta: **preparar a máquina → config pessoal → criar
> o projeto → inicializar → executar com SDD**. Visão e princípios em
> [`VISAO.md`](VISAO.md); este guia é o passo-a-passo prático do que já está implementado.

## O fluxo em 1 minuto

```text
1. INSTALAR   onboarding/install.ps1      → máquina pronta (deps + ~/.claude pessoal)
2. CRIAR      onboarding/new-project.ps1  → projeto novo já com o scaffold SDD
3. SETUP      /setup                      → captura o contexto do projeto (stack, domínio)
4. CURADORIA  /curate                       → especializa agentes/KB ao domínio
5. EXECUTAR   SDD                         → /brainstorm → /define → /spec → /build → /sdd-ship
```

---

## 1. Preparar a máquina — `install.ps1` (Windows) · `install.sh` (Linux/macOS)

Deixa o PC pronto para dev/dados com Claude Code: instala dependências e monta o
`~/.claude` pessoal. **Windows, Linux e macOS** implementados. O runtime é o
**PowerShell 7+** em todo SO — no Linux e no macOS, o `install.sh` o instala (no macOS, deps via
Homebrew + tarball oficial do `pwsh`) e delega o miolo ao mesmo código testado do Windows. O macOS é
validado no CI no runner arm64 `macos-26` a cada mudança e no `macos-15` sob demanda, e em Intel num
Mac físico (macOS 26).

**Mac Intel:** o Homebrew parou de publicar pacotes prontos para Intel em setembro de 2026 e deixa de
rodar nele a partir de setembro de 2027 ([Support Tiers](https://docs.brew.sh/Support-Tiers)). Por isso
o instalador baixa o binário oficial de cada projeto, confere o SHA-256 publicado e o liga em
`~/.local/bin`, sem Homebrew e sem senha. Só `git` e `python3` vêm da Apple (Command Line Tools). O que
já estiver no PATH, por `mise`, `asdf` ou Homebrew, é mantido. No Apple Silicon, `NO_BREW=1` escolhe
esse mesmo caminho, útil numa conta sem senha de administrador. Para atualizar o que o
instalador pôs ali: `bash ./onboarding/install.sh --upgrade-clis` (com `--check`, só mostra o que mudaria).

Um PC Windows recém-formatado costuma ter só o **Windows PowerShell 5.1** com `ExecutionPolicy`
restrita. O instalador é compatível com 5.1 e **instala o PowerShell 7** entre as deps:

```powershell
# Windows
powershell -ExecutionPolicy Bypass -NoProfile -File .\onboarding\install.ps1
```

```bash
# Linux e macOS (o SO e o gerenciador são detectados)
bash ./onboarding/install.sh            # --check / --dry-run / --skip-clis também valem
```

| Comando | O que faz |
|---------|-----------|
| `.\onboarding\install.ps1` | Instalação completa (deps + Claude Code + `~/.claude`) |
| `.\onboarding\install.ps1 -Check` | Só relata o que falta (não altera nada) |
| `.\onboarding\install.ps1 -DryRun` | Simula: mostra as ações sem executar |
| `.\onboarding\install.ps1 -SkipClis` | Só configura `~/.claude` (sem instalar CLIs) |
| `.\onboarding\install.ps1 -ProjectOnly` | CLIs + atalho `nsp`, **sem tocar** no `~/.claude` (para quem já tem um montado). Os guards `secret-guard`/`destructive-guard` ficam de fora; o projeto fica só com o pre-commit anti-segredo. No Linux/macOS: `--project-only` |
| `.\onboarding\install.ps1 -SetDefaultShell` | **Opt-in:** torna o PowerShell 7 o shell **padrão** do Windows Terminal e dos panes do herdr |
| `.\onboarding\install.ps1 -Help` | Ajuda |

> **`-SetDefaultShell`:** sem ela, o Windows Terminal segue abrindo o PowerShell 5.1, que não é o runtime suportado (o
> `new-project` detecta e se relança em pwsh). A flag troca o `defaultProfile` no `settings.json` do terminal, com backup, e o
> `default_shell` do herdr, se instalado. Shell que você já escolheu é mantido, e falha vira aviso. A associação de arquivos
> `.ps1` não muda, por segurança.

### Bootstrap remoto — instalar sem clonar (1 comando)

Alternativa ao fluxo clonado acima (**não** o substitui — é camada nova em cima):
`bootstrap.ps1`/`bootstrap.sh` baixam o pacote da **última release** (tag) do espelho público
(sem exigir `git`/`gh`), conferem o SHA-256 contra o que a API do GitHub publica para ele, extraem num diretório temporário e
delegam ao `install.ps1`/`install.sh` — mesmo estado final, mesma idempotência versionada
(rodar 2× não duplica nada). A tag sai da API do GitHub (`releases/latest`) e o script imprime qual
baixou (`[INFO   ] release: vX.Y.Z`); um push na `main` não muda o que você instala.

```powershell
# Windows (PowerShell 5.1+) — sem flags
irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.ps1 | iex

# com flags do install.ps1: baixa o texto, embrulha num scriptblock e aplica os parâmetros
iex "& { $(irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.ps1) } -Check"

# branch main em vez da última release (opt-in explícito; combina com os outros flags)
iex "& { $(irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.ps1) } -Ref main"
```

```bash
# Linux e macOS — sem flags
curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.sh | bash

# com flags do install.sh: `bash -s --` repassa os args ao script vindo do pipe
curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.sh | bash -s -- --check

# branch main em vez da última release (opt-in explícito)
curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.40/onboarding/bootstrap.sh | bash -s -- --ref main
```

> **O que é conferido:** a URL do script é fixada na tag da release, então um push na `main` não muda o que você executa. O texto do
> script não tem hash; o pacote que ele baixa tem, e SHA-256 divergente aborta. Com `-Ref`/`--ref`, a branch vem sem hash. O
> SHA-256 vem do mesmo GitHub que serve o pacote: pega download corrompido ou trocado no caminho, não um repositório
> comprometido. Se preferir, abra o script pela URL e leia antes.
>
> **Se a API do GitHub falhar** (limite de 60 consultas por hora por IP, rede), o bootstrap para com erro e sugere o
> `-Ref main`; nunca troca a release pela `main` sozinho.

**Pré-requisito real:** `winget` (App Installer). Se faltar, o script aponta
`https://aka.ms/getwinget`.

**Deps instaladas (via winget):** PowerShell 7, git, gh, Python 3.12, uv, Node LTS,
ripgrep, jq, yq + Claude Code (o VS Code não entra: instale o editor que preferir). É **idempotente** (pula o que já existe) e faz
**backup** antes de sobrescrever em `~/.claude`.

Detalhes e garantias: [`../onboarding/README.md`](../onboarding/README.md).

---

## 2. Config pessoal — `~/.claude`

O instalador espelha [`templates/global-claude/`](../templates/global-claude/) para
`~/.claude/` (vale para **todos** os projetos):

| Arquivo | O que é |
|---------|---------|
| `~/.claude/CLAUDE.md` | Template pessoal: context7, comunicação, git e autonomia, regras invioláveis. *Identidade* vem em comentário HTML para você preencher |
| `~/.claude/statusline.ps1` · `statusline.sh` | HUD do Claude Code (modelo, contexto, git, tempo, tokens, rate limit, custo); o `.sh` roda quando não há `pwsh` |
| `~/.claude/statusline.theme.example` | Exemplo comentado p/ personalizar as cores da statusline |
| `~/.claude/hooks/` | Guards `PreToolUse` do Bash (`bash-guards` → secret-guard + destructive-guard, pares `.ps1`/`.sh`), as libs de padrões e os adapters de Cursor/Codex/OpenCode |
| `~/.claude/settings.json` | Liga a `statusLine`, o hook `PreToolUse` do Bash, `env.SDD_WORKFLOW_HOME`, `enableWorkflows` e `permissions.defaultMode: "auto"` — instalado por **merge** (não apaga sua config) |

> **`.json` = merge:** arquivos JSON são mesclados na config existente (com backup); os
> demais espelham 1:1. Para adicionar um artefato ao baseline (hook, skill, mcp), basta
> colocá-lo na posição-espelho dentro de `templates/global-claude/` — é captado sozinho.

**Personalizar a statusline.** Vem com 3 temas embutidos (`dracula` default, `onedark`,
`catppuccin`). Pra trocar ou ajustar cores/thresholds, copie o exemplo:

```powershell
Copy-Item ~/.claude/statusline.theme.example ~/.claude/statusline.theme
```

Edite o arquivo copiado — os comentários dentro dele mostram como escolher um tema
(`theme = onedark`), sobrescrever cores por role (`primary = R,G,B`) e ajustar os
limiares coloridos (`th_low`/`th_mid`/`th_high`).

### Hierarquia de contexto (como se combinam)

```text
~/.claude/CLAUDE.md (global) → <projeto>/CLAUDE.md (+ AGENTS.md, .claude/rules/) → <projeto>/CLAUDE.local.md
```

Os `CLAUDE.md` **não se sobrepõem**: o Claude Code **concatena** todos, do escopo mais amplo ao
mais específico, e não há precedência automática entre eles. Quem resolve um conflito é o texto: o
`AGENTS.md` do projeto, que o `CLAUDE.md` carrega, **declara** que vence o global, que é o que a doc oficial recomenda. Já a
**managed policy** deste framework é um `managed-settings.json` (permissões), aplicado pelo harness:
o que ela nega fica negado, diga o texto o que disser. Tratamento completo (loading × precedência,
exemplos de conflito) em
[`methodology/01-onboarding`](../methodology/01-onboarding/README.md#hierarquia-de-loading-precedência).

---

## 3. Criar o projeto — `new-project.ps1`

Cria um projeto novo já equipado — ou equipa um diretório existente. Espelha
[`templates/project-scaffold/`](../templates/project-scaffold/) para o destino
(`AGENTS.md`/`CLAUDE.md` na raiz, resto em `.claude/`), com a mesma idempotência, backup e
merge de `.json` do instalador.

```powershell
# Cria e equipa um projeto
.\onboarding\new-project.ps1 -Path C:\dev\meu-projeto

# No diretório atual, inicializa o git e já abre o VS Code
.\onboarding\new-project.ps1 -Path . -Git -Open

# Só verificar / simular
.\onboarding\new-project.ps1 -Path C:\dev\x -Check
.\onboarding\new-project.ps1 -Path C:\dev\x -DryRun

# Projeto que vai viver anos sob SDD: o scaffold completo (opt-in)
.\onboarding\new-project.ps1 -Path C:\dev\x -Profile full

# Repositório de um time que não usa o Native-SDD: nada aparece no git
.\onboarding\new-project.ps1 -Path C:\dev\do-time -Personal
```

> **Projeto que já existe: nada do time é trocado.** Arquivo que já está lá fica como está, e o script lista quais são.
> O `.claude/settings.json` é mesclado, com backup: permissões, ganchos e valores do time continuam, na instalação e em
> todo `-Update`. Se o projeto já tem `CLAUDE.md` ou `AGENTS.md`, nenhum dos dois é criado nem alterado: o contrato do
> Native-SDD vai para `.claude/rules/native-sdd.md`, que o Claude Code carrega junto, e diz que as regras do projeto
> vencem em conflito. Depois, rode `/adapt`.
>
> **`-Personal`: só na sua máquina.** O que o scaffold cria entra no `.git/info/exclude` do seu clone, os ganchos do
> Claude Code ficam em `.claude/settings.local.json` e o `git status` continua limpo. O `-Update` respeita o modo.
> No fim, ele confere o `git status` e avisa se algo apareceu (um `.gitignore` do time com `!/.claude/`, por exemplo).
> Limites: worktree ou clone novo não leva os arquivos, e o git não guarda histórico deles. A exclusão vale para todos
> os worktrees do clone, e o git não avisa ao trocar arquivo ignorado: se um colega versionar um `BACKLOG.md`, o
> `git pull` substitui o seu. Para passar do modo pessoal ao do time, instale num clone novo, sem `-Personal`. Num diretório do time que
> já existe (como `.claude/agents/`), só os arquivos do scaffold são excluídos; o que o fluxo criar ali depois aparece.

> **`-Profile mvp` (default) · `full`.** O `mvp` entrega as rules do **núcleo** (`workflow-sdd`,
> `project-context`, `cli-first`, `tooling`), o predicado do `/complementary-repos` e as 2 rules de área
> (`docs-first`, `kb-taxonomy`, que têm `paths:` e custam 0 de always-on); dos hooks, o `curation-nudge`,
> o `supplement-hint` e o `complementary-repo-guard`. Não entrega `/orchestrate`, `/max` nem as
> posturas da orquestração. O `full` entrega tudo: **~15,6k tokens** de always-on do produto contra
> **~11,3k** do `mvp` (sem contar o seu `~/.claude`), estimados em 2026-12-31:
> economia de **~4,3k tokens** por sessão, quase toda das rules que o `mvp` não leva (~8k chars).
>
> **Por que o `mvp` é o default.** Em 9 tarefas pareadas o `full` custou **+32,9%** com a mesma obediência às regras do núcleo, e
> **+40% por subagente** em fan-out ([medições](MEDICOES.md)). O imposto é fixo: por projeção, cai para ~16% num contexto de 120k
> tokens e ~3,5% em 600k. Em sessão grande sem fan-out, escolha pelo que quer usar, não pelo custo.
>
> **O que o `mvp` NÃO corta, de propósito:** o **pre-commit anti-segredo** (`.githooks/`) continua —
> é a única peça de segurança do scaffold, e MVP é justo onde se commita segredo com pressa. O perfil
> é **gravado** em `.claude/.scaffold-version` e o `-Update` o **herda**: um `nsp <path> -Update` num
> projeto mvp não traz de volta o que foi cortado. Para migrar depois: `nsp <path> -Update -Profile full`.

> **Pre-commit anti-segredo precisa de um repo git.** Com `-Git`, o script já aponta
> `core.hooksPath` para `.githooks/` (o pre-commit que bloqueia segredos no commit). **Sem
> `-Git`**, o projeto nasce sem repo e esse hook fica **inativo** — o script agora **avisa** e,
> depois que você rodar `git init`, basta ativar com:
> `git config core.hooksPath .githooks` (ou recriar/equipar com `-Git`).
>
> **Projeto que já usa Husky, Lefthook, pre-commit ou ganchos próprios:** o script não troca o
> `core.hooksPath`, porque isso desligaria os ganchos do projeto. Ele avisa, e a varredura só passa a
> valer quando o pre-commit existente chamar `sh .githooks/pre-commit`. No Husky, é uma linha em
> `.husky/pre-commit`; no Lefthook, um job `run: sh .githooks/pre-commit`.

> **Git LFS: commite os hooks que ele grava em `.githooks/`.** Com o `core.hooksPath` apontando
> para `.githooks/`, o `git lfs track`/`git lfs install` grava ali `pre-push`, `post-checkout`,
> `post-commit` e `post-merge`, como arquivos novos. Commite os quatro junto com o
> `.gitattributes`. Medido com um remoto local (2026-10-25): num clone sem o `pre-push`, o push
> sai com rc=0, o arquivo grande não vai, e o clone seguinte falha com
> `smudge filter lfs failed` (`remote missing object`). Com o hook, o arquivo chega inteiro.

> **Atalho global:** o instalador registra o `nsp` no perfil do seu shell: no Windows, o
> `$PROFILE` do PowerShell 7 (alias de `New-SddProject`); no Linux e no macOS, o rc do bash, do zsh e do fish. Depois de reabrir o terminal, basta
> `nsp C:\dev\meu-projeto -Git -Open` de qualquer lugar — sem digitar o caminho do script.
> O flag `-Open` abre o VS Code no projeto ao terminar (se o `code` estiver no PATH); cada projeto gerado grava
> `.claude/.scaffold-version` (**versão** do template + commit do framework) — é o baseline que
> permite responder "meu projeto está quantas versões atrás?" e o que `-Update` usa para comparar.

O que chega no projeto (contagens de 2026-12-29; `+ full` é o que só o perfil `full` acrescenta):

```text
AGENTS.md            contrato canônico p/ qualquer agente (Claude, Codex…)
CLAUDE.md            só carrega o AGENTS.md no Claude Code
.claude/
├── rules/           mvp (7): workflow-sdd · project-context · cli-first · tooling · complementary-repos
│                    · docs-first e kb-taxonomy (condicionais, `paths:`)
│                    + full (5): agent-routing · orchestration · documentation · artifact-first · semantic-search
├── commands/        mvp 26 (fases SDD, curadoria, verificação, modos) · + full: /orchestrate /max
├── agents/          12 experts de papel (explorer, code-reviewer, test-writer…) + AGENT_MAP.md
├── skills/          5 internas: decision-preview · page-to-markdown · grill-me · handoff · visual-check
├── postures/        protocolos lidos sob demanda (mvp 6 · full 10)
├── hooks/           curation-nudge · complementary-repo-guard · supplement-hint
├── kb/              base de conhecimento (4 camadas, começa vazia)
└── sdd/             templates das fases + features/ reports/ archive/
```

---

## 4. Inicializar o projeto — `/setup`

Abra o Claude Code na pasta do projeto e rode:

```text
/setup
```

O wizard preenche [`.claude/rules/project-context.md`](../templates/project-scaffold/.claude/rules/project-context.md)
com **stack, domínio e convenções**. Enquanto esse arquivo estiver com `status: template`,
o projeto é tratado como **não inicializado**: os agentes fazem a tarefa com a stack que deduzem do
repositório e avisam do `/setup`; só `/audit-agents` e `/train-kb` o exigem antes. Depois de preenchido (`status: active`), ele vira a **fonte de verdade**
do contexto.

> **Depois do `/setup`, rode `/curate`:** ele gera os agentes de domínio (`/audit-agents`), treina a KB (`/train-kb`) e sincroniza
> os índices (`/sync-context`), com uma aprovação no começo (`--step` para etapa a etapa). Interrompido, retoma de onde parou.

---

## 5. Executar com SDD

A feature passa pelas fases que faltam decidir; cada uma consome o artefato da anterior. O Brainstorm sai quando o
pedido já traz os requisitos, e o Design, quando não há decisão de arquitetura. Bug, upgrade, performance e refactor
usam o **Dev Loop** (`/dev`). Pedido com as regras já escritas pode ir em texto comum: o agente procura as lacunas, roda
a verificação, confere os combinados e diz o que decidiu, com ou sem o command.

> **Dá para abrir sessão nova entre as fases** (`/clear`): cada command recebe o caminho do documento da fase
> anterior, que leva o que a próxima precisa. O que ficou só na conversa se perde. Vale sobretudo no Haiku 5.5,
> que cobra 5 vezes mais por chamada com mais de 100 mil tokens de contexto. **Estimado**, sem execução que o
> confirme: de 35% a 55% menos no custo do ciclo, abrindo sessão nova no `/build` e no `/sdd-ship`. Em modelo de
> preço único, a mesma conta dá quase zero.

| Fase | Command | Artefato gerado |
|------|---------|-----------------|
| 0. Brainstorm | `/brainstorm` | `.claude/sdd/features/BRAINSTORM_<FEATURE>.md` |
| 1. Define | `/define` | `.claude/sdd/features/DEFINE_<FEATURE>.md` (gate: nenhuma lacuna que mude valor, permissão ou dado sem resposta), ou *não fazer*, anotado no `BACKLOG.md`, quando o que já existe basta |
| 2. Design, se houver arquitetura a decidir | `/spec` | `.claude/sdd/features/DESIGN_<FEATURE>.md` |
| 3. Build | `/build` | código + `.claude/sdd/reports/BUILD_REPORT_<FEATURE>.md` |
| 4. Ship | `/sdd-ship` | `.claude/sdd/archive/<FEATURE>/SHIPPED_<DATE>.md` |

Atalhos fora do ciclo completo:

| Command | Quando |
|---------|--------|
| `/dev` | Nada falta decidir: ajuste, script, protótipo ou funcionalidade com as regras já escritas |
| `/review-diff` | Revisar um PR (`/review-diff <n>`) ou o diff atual da branch |

> **As fases SDD pedem sessão interativa.** Os artefatos moram em `.claude/`, que o Claude Code trata como
> caminho sensível: em `claude -p "/define ..."` o conteúdo sai, mas a escrita é negada (o `/setup` também).
> `/dev` completa, porque escreve código normal. `acceptEdits`, `dontAsk` e allowlist no `settings.json` não
> resolvem (medido em 2026-09-19); só `--dangerously-skip-permissions` grava, e ela desliga as
> confirmações de tudo, então a decisão de usá-la em lote ou CI é sua. O `/orchestrate`, quando a escrita é
> negada, usa `.sdd-orchestration/` na raiz e avisa.

### Subagents

Para trabalho focado e independente, as fases delegam a subagents (`Agent`). O scaffold traz
**12 experts de papel** nos dois perfis; os mais usados no ciclo:

- `@explorer` — localizar código / entender arquitetura antes de implementar (read-only)
- `@test-writer` — gerar/completar testes cobrindo os Acceptance Tests do DEFINE
- `@code-reviewer` — revisar diff/PR (bugs, segurança, aderência, simplicidade)

Os outros nove (`security-reviewer`, `validator`, `debugger`, `git-workflow`, `documenter`,
`external-observer`, `reverse-engineer`, `designer`, `tracker`) e as fronteiras entre eles estão
na `description` de cada agente; quando delegar, em `.claude/rules/agent-routing.md` (perfil `full`).

Agentes **de domínio** não vêm no scaffold — surgem na curadoria (`/audit-agents`). O mapa
de relações fica em `.claude/agents/AGENT_MAP.md`.

### KB (base de conhecimento)

Conhecimento reutilizável em 4 camadas, em `.claude/kb/`:
`business/` (regra de negócio) · `tools/` (tecnologia em geral) · `implementation/` (o que
nós construímos) · `operations/` (runbooks). Disciplina em
[`kb-taxonomy.md`](../templates/project-scaffold/.claude/rules/kb-taxonomy.md). Começa
vazia e se enche na curadoria.
