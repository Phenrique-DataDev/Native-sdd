# Harness Contract — contrato de I/O dos hooks (multi-harness)

> Define a **forma canônica** de evento que os *scripts compartilhados* (hooks) consomem e produzem: o dialeto
> nativo do Claude Code. Um **adapter** traduz o JSON de outro harness ↔ esta forma **sem reescrever a lógica**.
> Estende até os hooks o contrato de agentes do [`AGENTS.md`](../templates/project-scaffold/AGENTS.md).
>
> **O que existe:** adapters de Cursor, Codex, OpenCode e Antigravity em
> `templates/global-claude/hooks/adapters/`, cobrindo o `destructive-guard`. São opt-in: ficam no disco como
> referência e não são ligados pelo instalador. As colunas por-harness vêm da doc oficial de cada um
> (§Procedência); o que foi medido ao vivo está dito em cada seção.
>
> **Codex: copiar o `hooks.json`/`config.toml` não ativa o hook.** Hook não gerenciado nasce `Untrusted` e **não
> roda, em silêncio**, com o comando executando normalmente. Veja §Instalação no Codex.
>
> **O workflow não passa por hook.** O Codex não tem slash command definido por usuário; o ponto de extensão é
> **skill** (`.agents/skills/<nome>/SKILL.md`). O `tools/harness-export.ps1` gera uma skill por command, a partir
> de `.claude/commands/`; elas não são commitadas no scaffold, para não virar cópia a sincronizar.

## Exportar o workflow para o Codex — `tools/harness-export.ps1`

```powershell
. "$env:SDD_WORKFLOW_HOME/tools/harness-export.ps1"
Export-CodexHarness -ProjectRoot . -DryRun            # mostra o plano
Export-CodexHarness -ProjectRoot .                    # escreve .agents/skills/, .codex/hooks.json e .hermes.md
Export-CodexHarness -ProjectRoot . -InstallAgentRole  # + instala os agentes no CODEX_HOME
```

**Opt-in, e não é chamado por command nenhum** — só interessa a quem dirige o projeto por outro
harness. Reexporte depois de mexer nos commands: a fonte única é o `.claude/commands/`.

| Trava | Por quê |
|---|---|
| **SKILL.md sem BOM** | O parser do Codex faz `content.strip_prefix("---\n")`. **Medido:** com BOM, o frontmatter não é lido e **a skill some da sessão**. É o oposto da convenção deste repo (BOM sempre) — por isso está escrito no código e travado por teste |
| **Bloco de degradação** | Command que usa `Agent`/`Workflow`/`Artifact` gera uma skill com aviso do que **não** existe no Codex, mandando executar o passo em vez de delegar. Melhor degradar declarando do que entregar instrução que o harness não cumpre |
| **Caminho absoluto no `hooks.json`** | O Codex não tem `${CLAUDE_PROJECT_DIR}`. Moveu o projeto, reexporte |
| **`hooks.json` sem BOM** | **Medido em 2026-12-31 (codex-cli 0.180.0):** com BOM, `failed to parse hooks config: expected value at line 1 column 1`, e **nenhum** hook do arquivo roda. O export gravava com BOM até essa data: projeto exportado antes precisa reexportar e aprovar os hooks |
| **Guard com `-OnMatch deny`** | **Medido em 2026-12-31 (0.180.0):** `ask` no `PreToolUse` dá `unsupported permissionDecision:ask`, o hook sai como falho e **a edição é feita**. Com `deny`, ela é bloqueada e o motivo chega ao modelo |
| **Só `description` e `hooks` no topo do `hooks.json`** | **Medido em 2026-10-10 (codex-cli 0.146.0):** qualquer outra chave de topo (o arquivo levava três `_comment*`) dá `unknown field`, e o Codex **recusa o arquivo inteiro**, deixando todo hook exportado inerte e sem aviso. As notas vão no `description`, e há teste travando isso |

**O que o export NÃO entrega, e por quê (não é esquecimento):**

- **Os hooks que o Claude Code roda a cada mensagem** (`UserPromptSubmit`: `curation-nudge`, `peer-heartbeat`,
  `supplement-hint`). O payload foi medido e serve (`prompt`, `session_id`, `cwd`), mas a linha exportada não tem o
  gate que evita subir o `pwsh` à toa. `curation-nudge` e `peer-heartbeat`, quando o projeto os tem, vão no `SessionStart`.
- **O `complementary-repo-guard` num projeto sem repositório registrado.** Ele não teria o que proteger e subiria
  um `pwsh` a cada chamada. Registrou o primeiro repositório: reexporte e aprove no `/hooks`.
- **As `.claude/rules/` no Codex.** Lá elas seguem só pelo sumário de 1 linha no `AGENTS.md`. No
  Hermes vão inteiras no `.hermes.md` (seção abaixo). O Codex não foi medido com elas embutidas.

## Hermes Agent — `.hermes.md` (gerado pelo mesmo export)

O Hermes Agent (Nous Research) lê o `AGENTS.md` e as skills de `.agents/skills/`, então o export do
Codex já serve a ele. Faltavam as rules. **Medido no Hermes 0.19.0 (`agent/prompt_builder.py`):**

| Fato medido | Consequência no gerador |
|---|---|
| Carrega **um** arquivo de contexto de projeto, first match wins: `.hermes.md` > `AGENTS.md` > `CLAUDE.md` | O `.hermes.md` leva o `AGENTS.md` **inteiro** mais o corpo de cada rule always-on, porque ele substitui o `AGENTS.md` em vez de se somar a ele |
| As rules só chegam ao modelo se ele abrir o link do sumário. A/B com um fato que só existe na `documentation.md`: sem o `.hermes.md`, 0/2 (um `NAO_SEI` e uma resposta **inventada**); com ele, 2/2 | Rule com `paths:` fica de fora (é de área). Ordem: a do sumário do `AGENTS.md`, porque o corte do Hermes poupa o início. Links relativos a `.claude/rules/` são reescritos para a raiz |
| Teto `max(20.000, janela × 4 × 0,06)` chars; acima dele o Hermes **corta o meio** (70% do início, 20% do fim) | O scaffold `full` dá ~38k chars: inteiro em janela de ≥ ~159k tokens (o `gpt-5.6-terra` tem 272k). O export avisa e diz o `context_file_max_chars` que resolve |
| O scanner de injeção bloqueia o arquivo **inteiro** se casar padrão | Medido: o `.hermes.md` do `full` entra sem bloqueio (tier de contexto 39.184 B = arquivo + cabeçalho) |
| A 0.19.0 não descobre `.agents/skills/` sozinha (`get_all_skills_dirs` só lê `~/.hermes/skills` e `skills.external_dirs`) | Não dá para resolver do projeto: o export imprime o caminho para pôr em `skills.external_dirs` |

**Não verificado:** hooks (nada é gerado para o Hermes), outros modelos e projeto `mvp` ao vivo.

## Agent roles — `-InstallAgentRole` (opt-in, escreve FORA do projeto)

O formato atual do Codex é **TOML**, e o namespace dos roles é **global**.

`Export-CodexHarness -InstallAgentRole` (ou `Export-CodexAgentRole` direto) gera um
`<CODEX_HOME>/agents/<slug-do-projeto>/<agente>.toml` por agente. **Medido no codex-cli 0.146.0:**

| Fato medido | Como | Consequência no gerador |
|---|---|---|
| **Descoberta é global, não por projeto** | `.toml` com campo inválido em `$CODEX_HOME/agents/` → `warning: Ignoring malformed agent role definition` nomeando o arquivo; o **mesmo** arquivo em `<projeto>/.agents/` ou `<projeto>/.codex/agents/` → **silêncio**, inclusive com repo git e `trust_level = "trusted"` | Escreve no `CODEX_HOME`. Gerar dentro do projeto entregaria arquivo **inerte** — o defeito dos `.example` de hook, de novo |
| **Colisão de `name` é silenciosa** | dois roles com `name = "code-reviewer"` em subpastas distintas → o Codex expõe **um só**, sem aviso | `name` sai **prefixado** com o slug do projeto. Sem isso, o 2º projeto scaffolded apagaria os agentes do 1º — e o nosso `explorer` colidiria com o **built-in** `explorer` do próprio Codex |
| **O prefixo só protege se o slug preservar o nome** | só com o filtro `[^a-z0-9]+`, `Ação/` e `Aço/` gerariam **ambos** `a-o-`, e um projeto sobrescreveria o outro em silêncio | O slug **translitera** antes de filtrar (decomposição Unicode, sem code page). Nome que não folda para ASCII (CJK, cirílico) recebe sufixo do SHA-256 do nome original: ilegível, porém **único** — no namespace global, unicidade é o que não pode faltar |
| **`deny_unknown_fields`** | um campo desconhecido descarta o **role inteiro** | Só `name`, `description`, `sandbox_mode`, `developer_instructions` são emitidos (travado em teste) |
| **`sandbox_mode` ∈ `read-only`/`workspace-write`/`danger-full-access`** | a lista veio da mensagem de erro do Codex ao recusar valor inválido | Agente sem `Edit`/`Write` vira `read-only`; **`tools:` ausente vira `workspace-write`**, porque rebaixar quem escreve o faria falhar em silêncio. No Windows, `workspace-write` só grava com `windows.sandbox` configurado ([abaixo](#sandbox-no-windows)) |
| **Não há equivalente do `tools:`** | `tools = "Read, Grep"` → `invalid type: string [...] expected struct ToolsToml`; o `[tools]` do Codex liga/desliga ferramenta **nativa** (shell, apply_patch, view_image, plan) | O allowlist vira **texto** nas instruções do role, com a degradação declarada |

**Opt-in de propósito:** é o único export que escreve fora do projeto. Sem a flag, `RoleCount = 0`
e nada é criado no `CODEX_HOME`.

**E2E ao vivo (2026-08-05):** os 11 roles do scaffold instalados, listados pelo Codex como
`sdd-e2e-<agente>` sem nenhum warning, e o `sdd-e2e-validator` **usado numa sessão** devolveu a
função escrita no corpo do agente — as `developer_instructions` chegam ao modelo.

**NÃO medido:** se `tools = { ... }` (a struct) dentro de um role surte efeito — campo desconhecido
ali passa em silêncio, então a sonda de erro não decide.

## Sandbox no Windows

**Medido em 2026-12-31 (codex-cli 0.180.0, Windows 11 build 26300).** Sem `windows.sandbox` no
`config.toml`, o `workspace-write` se comporta como `read-only`, sem erro que diga isso. Para um agente
que escreve funcionar, ponha no `~/.codex/config.toml`:

```toml
[windows]
sandbox = "mxc"
```

| `windows.sandbox` | `read-only` | `workspace-write` |
|---|---|---|
| ausente | lê; não grava; sem rede | **igual a `read-only`** |
| `mxc` | lê; não grava; sem rede | grava na pasta do projeto e no `%TEMP%`; negado no resto; sem rede |
| `unelevated` | lê; não grava; sem rede | travou: quatro comandos sem resposta em 25 s |
| `elevated` | não medido | não medido: o setup pede administrador |

- **Como:** `codex sandbox -- <comando>`, que não usa modelo nem cota, com o disco conferido depois. O
  caso `mxc` foi repetido no `codex exec`: edição e shell gravaram dentro, e o shell foi negado fora.
- **`codex exec` sem a chave** pede aprovação para cada ação e a recusa sozinho, com `exit 0`. O código
  de saída não mostra que nada foi feito.
- **`%TEMP%` é gravável por padrão.** Para fechar: `sandbox_workspace_write.exclude_tmpdir_env_var = true`.
- **Rede:** `sandbox_workspace_write.network_access = true` abriu, medido com `curl.exe`.
- **O MXC depende do Windows.** A [doc do Codex](https://developers.openai.com/codex/windows) pede Windows 11
  24H2 (26100.9278) ou 25H2 (26200.9278) e manda usar `elevated` onde ele não existe.

## Instalação no Codex — o passo de confiança (não é opcional)

O Codex gateia hook por **confiança**, não só por configuração
(`codex-rs/hooks/src/engine/discovery.rs`: `hook_trust_status` → `Managed`/`Trusted`/`Modified`/
`Untrusted`; só `Managed` e `Trusted` são ativados, salvo bypass explícito). Depois de copiar o
exemplo, faça **uma** das duas:

| Via | Como | Quando |
|---|---|---|
| **Confiar (recomendada)** | abrir o Codex e rodar **`/hooks`**, revisar e confiar | uso interativo normal |
| **Bypass** | `codex exec --dangerously-bypass-hook-trust …` | automação que já auditou a origem do hook |

> **A confiança é por hash do `command`.** Mudou a linha de comando (path do adapter, flag), o
> status vira `Modified` e o hook **para de rodar** até ser reconfiado — mesma falha silenciosa.
> Confira sempre com `/hooks`.

## Edição de arquivo no Codex — payload medido

**Medido em 2026-12-31 (codex-cli 0.180.0)**, com hook aprovado pelo `/hooks`, em cinco edições. `PreToolUse` e
`PostToolUse` disparam com matcher `Write|Edit` ou `apply_patch`, e chegam assim (sessão e turno omitidos):

```json
{ "hook_event_name": "PreToolUse", "tool_name": "apply_patch", "cwd": "C:\\proj",
  "tool_input": { "command": "*** Begin Patch\n*** Update File: a.txt\n*** Move to: pasta/b.txt\n@@\n ola\n*** End Patch" } }
```

- Uma chamada pode tocar vários arquivos: cada um tem o seu `*** Add File:`, `*** Update File:` ou `*** Delete File:`.
- O caminho sai como o modelo escreveu, relativo ao `cwd` ou absoluto.
- O `PostToolUse` acrescenta `tool_response`, em texto.

## Por que este documento existe

A lógica de decisão dos hooks já é **pura e agnóstica** de harness (`Test-IsGitPush`,
`Get-PushDecision`, `Get-StalenessSignals`, `Format-Nudge`…). O **único** acoplamento ao Claude Code
está na **borda de I/O**: o *shape* do JSON lido do `stdin` e o *shape* do JSON escrito no `stdout`.
Este documento fixa essa borda.

```
        ┌──────────────┐     stdin JSON nativo      ┌───────────────┐
        │   Harness    │ ─────────────────────────▶ │    ADAPTER    │
        │ (CC/Cursor/…)│ ◀───────────────────────── │  traduz borda │
        └──────────────┘     stdout JSON nativo      └───────┬───────┘
                                                             │ contrato canônico (este doc)
                                                             ▼
                                              ┌───────────────────────────┐
                                              │  script compartilhado      │
                                              │  (destructive-guard /      │
                                              │   curation-nudge) — lógica │
                                              │  PURA, agnóstica           │
                                              └───────────────────────────┘
```

O Claude Code fala o contrato canônico nativamente e liga direto no script, sem adapter. Para outro
harness, o adapter mapeia `harness ↔ canônico` nas duas pontas.

---

## Scripts compartilhados cobertos

| Script | Evento(s) | Lê do payload | Escreve | Observação |
|--------|-----------|---------------|---------|---------|
| `templates/global-claude/hooks/secret-guard.{ps1,sh}` | `PreToolUse` (matcher `Bash`) | `tool_name`, `tool_input.command`, `cwd` (opcional; sem ele, a pasta do processo) | `permissionDecision` (`ask`) ou **silêncio** | par `.sh` |
| `templates/global-claude/hooks/destructive-guard.{ps1,sh}` | `PreToolUse` (matcher `Bash`) | `tool_name`, `tool_input.command` | `permissionDecision` (`ask`) ou **silêncio** | par `.sh` |
| `templates/project-scaffold/.claude/hooks/curation-nudge.ps1` (`.sh` degradado) | `SessionStart` (`startup\|clear\|compact\|fork`), `UserPromptSubmit` | `hook_event_name`, `cwd`, `tool_input.file_path` | `additionalContext` ou **silêncio** | `.sh` = degradação consciente |

> Os guards têm um **par `.sh`** (espelho fiel da lógica pura), e uma **dispatch-line** escolhe `pwsh`
> (→`.ps1`) ou `bash` (→`.sh`). O `curation-nudge.sh` é **degradação consciente**: não porta os sinais, que
> dependem da camada `tools/`.

---

## Contrato de ENTRADA (stdin → script)

Campos canônicos consumidos pelos scripts (união real dos dois hooks). Acesso defensivo: campo
ausente ⇒ tratado como nulo (`Get-PropOrNull`) e o script cai no seu fail-safe.

| Campo canônico | Tipo | Usado por | Significado |
|----------------|------|-----------|-------------|
| `hook_event_name` | string | curation-nudge | Evento: `SessionStart` \| `UserPromptSubmit` (`PostToolUse` só por compatibilidade) |
| `tool_name` | string | destructive-guard | Ferramenta interceptada: `Bash` \| `Write` \| `Edit` \| … |
| `tool_input.command` | string | destructive-guard | Linha de comando (quando `tool_name = Bash`) |
| `tool_input.file_path` | string | curation-nudge | Caminho do arquivo escrito/editado (`Write`/`Edit`) |
| `cwd` | string | curation-nudge | Raiz do projeto/working dir do harness |

Exemplo canônico (`PreToolUse`/Bash):

```json
{ "hook_event_name": "PreToolUse", "tool_name": "Bash",
  "tool_input": { "command": "git push origin main" }, "cwd": "/repo" }
```

Exemplo canônico (`UserPromptSubmit`):

```json
{ "hook_event_name": "UserPromptSubmit", "prompt": "rode os testes", "cwd": "/repo" }
```

---

## Contrato de SAÍDA (script → harness)

Três formas de saída, todas via `stdout` + exit 0:

| Forma | JSON | Quem usa |
|-------|------|----------|
| **Decisão de permissão** | `{ "hookSpecificOutput": { "hookEventName": "PreToolUse", "permissionDecision": "allow\|ask\|deny", "permissionDecisionReason": "<txt>" }, "systemMessage": "<txt>" }` | destructive-guard |
| **Contexto informativo** | `{ "hookSpecificOutput": { "hookEventName": "<evt>", "additionalContext": "<txt>" } }` | curation-nudge |
| **Silêncio / passthrough** | *(sem stdout)* — `exit 0` | ambos (fail-safe, nada a dizer) |

**Invariante de fail-safe (deve ser preservado por qualquer adapter):**
- destructive-guard: erro/indeterminação **antes** de confirmar que o comando é destrutivo → silêncio;
  **depois** → nunca `allow` por engano (degrada para `ask`).
- curation-nudge: qualquer erro/fora-de-escopo/cooldown → silêncio total (read-only, não-bloqueante).

---

## Mapa por-harness (verificado via doc oficial — 2026-07-06)

Para cada harness-alvo, o adapter precisa de duas traduções. Preenchido a partir da doc oficial de
cada harness (ver §Procedência); nada aqui foi inventado — onde a doc não deixa claro, a célula diz
**"a verificar"** em vez de assumir.

### Entrada — `campo nativo do harness → campo canônico`

| Campo canônico | Claude Code (nativo) | Cursor | Codex | OpenCode |
|----------------|----------------------|--------|-------|----------|
| `hook_event_name` | `hook_event_name` | `hook_event_name` (campo comum a todo hook) + o **nome do evento em si** já seleciona a rota (`beforeShellExecution`/`preToolUse`/…) | `hook_event_name` (**idêntico** ao canônico) | **não existe como campo** — a rota é o **nome do hook registrado** (`tool.execute.before`/`tool.execute.after`); estrutural, não um valor de campo |
| `tool_name` | `tool_name` | `preToolUse.tool_name` (`Shell`/`Read`/`Write`/`Task`…); em `beforeShellExecution` não há campo — o próprio evento já é "é um Shell" | `tool_name` (evento `PreToolUse`/`PostToolUse`; nome citado na doc, não detalhado por tool) | `input.tool` (ex.: `"bash"`) |
| `tool_input.command` | `tool_input.command` | `beforeShellExecution.command` (evento dedicado a shell) OU `preToolUse.tool_input` (objeto, quando `tool_name="Shell"`) | `tool_input` (objeto; campo `.command` não citado literalmente na doc, mas o shape geral é `tool_name`+`tool_input` igual ao canônico) | `input.args.command` (quando `input.tool === "bash"`) |
| `tool_input.file_path` | `tool_input.file_path` | `afterFileEdit.file_path` (evento dedicado; sem `permission`, é pós-fato) | **não existe** na edição: `tool_name` é `apply_patch` e os caminhos vêm no texto do patch, em `tool_input.command` (medido, 0.180.0) | `input.args.filePath` |
| `cwd` | `cwd` | `beforeShellExecution.cwd` / `preToolUse.cwd` | `cwd` (campo comum a todo hook, **idêntico** ao canônico) | **não é campo do evento** — disponível só no **contexto do plugin** (`directory`/`worktree`, passado 1x ao registrar, não por-chamada) |

### Saída — `forma canônica → forma nativa do harness`

| Forma canônica | Claude Code (nativo) | Cursor | Codex | OpenCode |
|----------------|----------------------|--------|-------|----------|
| Decisão de permissão | `hookSpecificOutput.permissionDecision` (`allow\|ask\|deny`) | `permission` **top-level** (`"allow"\|"deny"\|"ask"` em `beforeShellExecution`; mas **`preToolUse` só aceita `allow\|deny`, sem `ask`** — diferença real de capacidade) | `hookSpecificOutput.permissionDecision` (`allow\|deny`) — **nome de campo idêntico** ao canônico; `ask` **não é aceito** no `PreToolUse`: o hook falha e a ação segue (medido, 0.180.0) | **não é campo de retorno** — o hook **lança exceção** (`throw`) para bloquear; ausência de exceção = allow implícito. Não há "ask" (binário allow/deny por design) |
| Contexto informativo | `hookSpecificOutput.additionalContext` | `postToolUse.additional_context` (snake_case, campo próprio — não aninhado em `hookSpecificOutput`) | `hookSpecificOutput.additionalContext` (**idêntico**) | _a verificar_ — não encontrado equivalente direto nos hooks `tool.execute.*`; pode exigir hook de `session`/`chat.message` separado |
| Silêncio | `exit 0` sem stdout | stdout vazio + exit 0 = segue; exit code 2 = bloqueia (`deny` equivalente); outro código = **fail-open** (segue mesmo assim — diverge do fail-safe do Claude Code) | exit 0 com stdout vazio = sucesso (igual canônico) | não lançar erro = segue (é o "silêncio" do modelo imperativo) |

> **Achado relevante (não assumir paridade):**
> - **Codex converge quase campo-a-campo** com o canônico (`hook_event_name`, `cwd`,
>   `hookSpecificOutput.permissionDecision`/`additionalContext`) — o adapter para Codex tende a ser
>   uma tradução **quase idêntica** (poucos campos a ajustar).
> - **Cursor tem exit-code fail-open** (código de saída ≠ 0/2 deixa a ação seguir) — **oposto** ao
>   fail-safe assimétrico dos guards deste projeto (erro → nunca `allow` por engano). O adapter para
>   Cursor **precisa** garantir que erro do script tradutor produza `permission: "ask"` explícito no
>   JSON de saída, nunca depender do exit code para o lado seguro.
> - **OpenCode não é stdin/stdout de processo** — é uma função JS/TS **in-process** (plugin), que
>   bloqueia lançando uma exceção. Isso **não é** um harness incompatível com o contrato — só muda
>   **onde** a tradução acontece: o plugin JS chama o script pwsh/bash existente como **subprocesso**
>   (com o JSON canônico no stdin dele) e traduz o stdout/exit-code do script de volta para
>   `throw`/retorno normal. Ver §Como um adapter usaria este contrato.
> - Nenhum dos 3 harnesses tem, documentado, um equivalente direto e completo de
>   `additionalContext` fora do fluxo de `PostToolUse`/eventos de sessão — quando ausente, o adapter
>   degrada para **passthrough silencioso** (perde o nudge informativo, mas não quebra nem bloqueia).

---

## Como um adapter usaria este contrato

Dois formatos de adapter, conforme o harness invoca hooks como **processo** (stdin/stdout) ou
**in-process** (função JS/TS):

### Cursor e Codex — processo externo (mesmo modelo do Claude Code)

`stdin (harness) → [adapter: mapeia entrada] → contrato canônico → script puro (destructive-guard /
curation-nudge) → contrato de saída → [adapter: mapeia saída] → stdout (harness)`.

O adapter é um script (`.ps1`/`.sh`) registrado no `hooks.json`/`config.toml` do harness, que:
1. Lê o stdin nativo do harness.
2. Monta o JSON canônico (campos da tabela de entrada acima).
3. Invoca o script existente **dot-sourced** (reusa `Get-DestructiveDecision`/`Get-StalenessSignals`
   direto — sem reprocessar stdin, já que o seam `Read-NormalizedEvent` aceita o objeto já montado).
4. Traduz a decisão canônica (`allow`/`ask`/`deny` + texto) para o shape nativo do harness.
5. Para o **Cursor**, nunca depender do exit code p/ o lado seguro (fail-open documentado) — sempre
   emitir `permission` explícito no JSON, mesmo em erro (`"ask"`).

### OpenCode — plugin in-process (subprocesso)

`plugin JS (tool.execute.before) → monta contrato canônico → spawna o script pwsh/bash como
subprocesso (stdin = contrato canônico) → lê stdout/exit-code do script → traduz p/ throw (deny) ou
retorno normal (allow)`.

Como o OpenCode não expõe um evento de processo, o plugin **é** o adapter: ele reimplementa em poucas
linhas de JS a ponte que os outros dois harnesses fazem via `hooks.json` + script tradutor, mas o
**script de decisão em si continua sendo o mesmo `.ps1`/`.sh`** — só muda quem o invoca.

### GitHub Copilot CLI e Antigravity CLI — medidos ao vivo (2026-10-18, Windows)

Nenhum dos dois lê o `~/.claude`. O passo A2k do instalador (`onboarding/windows/install-harness-guards.ps1`)
grava o guard na config de usuário de cada um, só quando a CLI está no PATH.

| | Copilot CLI 1.0.98 | Antigravity CLI 1.4.2 |
|---|---|---|
| Onde | `~/.copilot/hooks/native-sdd-guards.json` (arquivo nosso) | chave `native-sdd-guard` do `~/.gemini/config/hooks.json` (as outras chaves ficam) |
| Entrada | evento em PascalCase `PreToolUse` → o payload do Claude Code: `tool_name: "Bash"` (também para a tool powershell do Windows), `tool_input.command`, `cwd` | `toolCall.name: "run_command"`, `toolCall.args.CommandLine`, `toolCall.args.Cwd`; sem nome de evento no payload |
| Adapter | **nenhum**: roda o `bash-guards.ps1` do Claude Code | `adapters/antigravity/adapter-guard.ps1` |
| Saída | aceita o `hookSpecificOutput.permissionDecision` "ask" e abre o "Hook permission request" com a razão, inclusive com `--allow-all-tools`; ao recusar, o modelo recebe a razão | `{"decision": "force_ask", "reason": ...}` (o "ask" do guard vira `force_ask` por decisão do mantenedor). Com `dangerouslySkipPermissions` (flag ou settings) e no `agy -p`, `ask` e `force_ask` são aprovados sozinhos: só `deny` barrou ali |
| Falha do hook | fail-closed (doc) | o agy recusa o comando (medido: exit 64). Por isso a linha não leva aspas, que o agy repassa literais ao pwsh, e home com espaço não recebe o hook |

Não medido: Copilot e Antigravity no Linux e no macOS, e o `force_ask` com as permissões normais do agy.

### Seam `Read-NormalizedEvent`

Cada script tem uma `Read-NormalizedEvent` pura: ponto único onde o adapter injeta o payload já no formato
canônico, sem mexer nas funções de decisão.

---

## Procedência

- Coluna canônica: extraída do código de `destructive-guard.ps1` e `curation-nudge.ps1`; schema de hook do
  Claude Code verificado via context7 (`/anthropics/claude-code`).
- Coluna **Cursor**: [`cursor.com/docs/hooks`](https://cursor.com/docs/hooks) (WebFetch, 2026-07-06)
  — eventos `beforeShellExecution`/`afterShellExecution`/`beforeMCPExecution`/`afterFileEdit`/
  `preToolUse`/`postToolUse`/`sessionStart`/`stop`/etc., formato `hooks.json`, exit-code fail-open.
- Coluna **Codex**: [`developers.openai.com/codex/hooks`](https://developers.openai.com/codex/hooks)
  (WebFetch, 2026-07-06) — eventos `PreToolUse`/`PostToolUse`/`PermissionRequest`/`SessionStart`/…,
  `hookSpecificOutput.permissionDecision`/`additionalContext` **quase idênticos** ao Claude Code.
- Coluna **OpenCode**: [`opencode.ai/docs/plugins`](https://opencode.ai/docs/plugins) (WebFetch,
  2026-07-06) + gist de referência da comunidade (`tool.execute.before`/`.after`, `input.tool`/
  `input.args.command`/`input.args.filePath`/`input.sessionID`) — modelo **in-process** (plugin
  JS/TS), não stdin/stdout de processo; bloqueio via `throw`, não via campo de decisão.
