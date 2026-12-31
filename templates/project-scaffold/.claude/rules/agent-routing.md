# Roteamento de agentes

> Subagents **genéricos** em `.claude/agents/`; os **de domínio** surgem na curadoria (`/audit-agents`).
> Quem é cada um, e onde termina, está no `description`, que já está no seu contexto.

## Quando delegar

Use a ferramenta `Agent` quando a tarefa for **independente e focada** e se beneficiar de contexto
próprio: codebase desconhecida, revisão com olhar novo, investigação longa. Tarefas independentes vão em
paralelo, na mesma mensagem. Edição pequena, pergunta direta ou um comando: faça você mesmo. As fases SDD
não têm agente: o slash command de cada uma é auto-contido.

- **Ações externas:** `external-observer` (browser, web) e `reverse-engineer` (executar o alvo) pedem
  confirmação do usuário antes.
- **Encadeamento** (um agente alimenta o outro): `/orchestrate`. Quem passa trabalho para quem:
  `Grep '^connects_to:'` em `.claude/agents/`.

### Refino de pedido (opt-in)

Se o usuário pediu para refinar, ou se o pedido é vago a ponto de custar retrabalho, antes de executar:

1. **Devolva sua leitura técnica** do pedido, com as premissas expostas.
2. **Liste o arsenal aplicável:** agentes, skills, domínios da KB (`kb/_index.yaml`), MCP.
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

## Crescimento do catálogo

Agentes de domínio vêm do `/audit-agents`, e o roteamento deles mora em **`agent-routing-domain.md`**
(também always-on). **Nunca escreva conteúdo gerado neste arquivo:** ele vem do template, e o
`-Update` pararia de atualizá-lo. Mantenha o conjunto **enxuto** — só o que é usado.