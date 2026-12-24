# Roteamento de agentes

> Subagents **genéricos** em `.claude/agents/` (mapa: [`../agents/AGENT_MAP.md`](../agents/AGENT_MAP.md)).
> Agentes **de domínio** surgem na curadoria (`/audit-agents`).

## Princípio

Use a ferramenta `Agent` quando a tarefa for **independente e focada** e se beneficiar de contexto
próprio (investigação, testes, codebase desconhecida); as independentes rodam em paralelo, na mesma
mensagem. As 5 fases SDD não têm agente: o slash command de cada uma é auto-contido.

## Catálogo genérico (experts de papel)

Experts universais, agnósticos de stack. Os de domínio saem do `/audit-agents`, em
`.claude/agents/domain/`, inclusive o simulador (papel `simulation`).

| Subagent | `role` | Quando usar | Modo |
|----------|--------|-------------|------|
| `explorer` | search | Codebase desconhecida: onde fica X. Alvo rodando → `external-observer`; artefato → `reverse-engineer` | read-only |
| `code-reviewer` | review | Revisão ampla de diff/PR. Profundidade em segurança → `security-reviewer` | read-only |
| `security-reviewer` | security | Eixo segurança a fundo, quando a revisão ampla não basta | read-only |
| `test-writer` | testing | Escrever/completar os testes dos Acceptance Tests do DEFINE | escreve + roda |
| `validator` | validation | O resultado cumpre a spec? Por que falhou → `debugger` | read-only |
| `debugger` | debug | Causa-raiz a partir de falha/stacktrace/flaky | roda p/ reproduzir |
| `git-workflow` | vcs | O fluxo em volta do código: commit, PR, CI vermelho, board | roda git/gh |
| `documenter` | documentation | Registrar em `docs/`. KB curada → `/train-kb` | escreve em `docs/` |
| `external-observer` | observation | Alvo externo/opaco (site/API/app): VALIDAR ou MAPEAR. Arquivo local (binário/APK/ASAR) → `reverse-engineer` | read-only / **outward** (browser/web = confirmar) |
| `reverse-engineer` | reverse-engineering | Artefato local sem fonte: binário, ASAR, APK, .NET, captura salva | read-only; executar o alvo = confirmar + isolar |
| `designer` | design | Criar/revisar UI/frontend (shape → craft → audit) | escreve UI |
| `tracker` | tracking | Tráfego/traqueamento: plano de medição, tags, consentimento, QA | escreve tags/dataLayer |

> O `description` de cada agente já está no contexto; a coluna "Quando usar" dá só a fronteira com o
> vizinho confundível.

## Seleção de executor

O líder escolhe o expert (ou a cadeia) pelo **tipo de tarefa**, com esta tabela, e usa o
`/orchestrate` quando há encadeamento. O `connects_to` do frontmatter vira grafo em
`agents/graph.json` (mantido pelo `/sync-context`); o subagente não recebe o dele. Hub e `ultracode`:
o `/max` e o `/orchestrate` os carregam quando precisam.

### Refino de pedido (opt-in)

Se o usuário pediu para refinar, ou se o pedido é vago a ponto de custar retrabalho, antes de executar:

1. **Devolva sua leitura técnica** do pedido, com as premissas expostas.
2. **Liste o arsenal aplicável** do `agents/graph.json`: agentes, skills, KB, MCP.
3. **Espere o OK** do usuário.

Pedido claro: siga direto. Não reescreva o pedido no lugar do usuário.

### Reagindo a review recebida

Vale para veredito ou sugestão de `code-reviewer`, humano ou terceiro:

- **Verifique contra o código real antes** de concordar ou implementar; sem concordância performática
  ("Você está certo!").
- **Item ambíguo: esclareça antes de implementar qualquer um**, porque podem estar relacionados.
- **"Implementar isso direito": confira o uso real antes** (`grep`). Sem uso, recomende **não**
  implementar (YAGNI) em vez de propor como fazer.
- **Responda antes:** quebra algo que funciona? O revisor tem o contexto (motivo do código, compat
  legada)?

Se houver problema, **discorde com razão técnica**: nem implemente cego, nem ignore em silêncio. Se a
sugestão procede, corrija e diga o que mudou.

### Política de modelo

- Agentes base usam `model: inherit` (o modelo da sessão). Sem hardcode.
- Tarefa pesada ou pedido explícito: passe `model: opus` (ou `effort`) **na invocação**. Ordem de
  resolução: invocação → frontmatter → `CLAUDE_CODE_SUBAGENT_MODEL` → sessão.

## Menção @agente

Quando o usuário escrever `@nome-do-agente` (ex.: `@code-reviewer`), invoque esse subagent
com o resto da mensagem como tarefa.

## Crescimento do catálogo

Agentes de domínio vêm do `/audit-agents`, e o roteamento deles mora em **`agent-routing-domain.md`**
(também always-on). **Nunca escreva conteúdo gerado neste arquivo:** ele vem do template, e o
`-Update` pararia de atualizá-lo. Mantenha o conjunto **enxuto** — só o que é usado.