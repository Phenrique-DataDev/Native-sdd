---
description: "Documentar/registrar em docs/ (humano×LLM, fora da KB) — fan-out p/ o documenter, nunca-destrutivo"
argument-hint: "<o que documentar: módulo, decisão, acontecimento, runbook>"
---

# /document — documentação humano×LLM (fora da KB)

Gatilho **explícito em lote** para a postura `documentation.md` (o predicado vive na rule de mesmo nome). Produz/atualiza
documentação em `docs/` que **não entra na KB**: doc de código/módulos, ADR, runbook/onboarding,
registro de acontecimentos, referência/notas.

> Use quando quiser documentar **sob pedido** (um lote, uma área inteira). No dia a dia, a postura
> **proativa** da rule já cobre o registro contínuo — este comando é o caminho explícito, mesma disciplina.

## Antes de começar
- **Pré-condição (sequência KB→docs):** o documenter atua **após o 1º `/train-kb`**. Se a KB ainda não foi
  treinada (`.claude/kb/_index.yaml` sem domínios / `.claude/kb/` vazia), **oriente a rodar `/train-kb`
  (ou `/curate`) primeiro** — a curadoria vem antes da documentação. Sob pedido explícito, prossiga avisando.
- Leia `.claude/postures/documentation.md` (Proativo seguro) e `project-context.md`.
- Identifique o alvo em `$ARGUMENTS` (o quê documentar) e leia o **código/artefatos reais** correspondentes.

## Execução
1. **Fan-out:** invoque o subagent `documenter` via a ferramenta `Agent` (um por área/alvo quando fizer
   sentido paralelizar) — contexto próprio, lê o código real e propõe a doc.
2. **Plano/diff:** o `documenter` devolve o **plano** do que será criado/atualizado em `docs/`, com **diff**.
3. **Aprovação só para o que muda texto existente.** Arquivo novo e entrada acrescentada ao fim de um
   registro são aplicados direto e listados no relatório. Doc de código e sobrescrita: mostre o diff e
   **peça confirmação** uma vez, em lote (`AskUserQuestion`: aplicar tudo / escolher / cancelar).
   **Sem `AskUserQuestion`** (sessão não interativa, `claude -p`): não pare no plano — siga o passo 4 na
   modalidade "sem aprovação" abaixo.
4. **Aplica:** escreve em `docs/` — **nunca-destrutivo**: registros são **append-only**
   (entrada nova datada, nunca reescreve o passado); doc de código é update **pontual** do trecho tocado,
   nunca regenera a árvore. Faça backup quando sobrescrever.
   **Sem aprovação possível (sessão não interativa):** aplique **só** o que é append-only — entrada nova
   datada em registro/ADR (arquivo novo, ou entrada acrescentada ao fim de um existente). Doc de código e
   qualquer sobrescrita **não** são aplicadas: devolva o plano + diff no relatório final, marcado
   *"não aplicado — precisa de aprovação"*. Diga no relatório o que foi gravado e o que ficou de fora.
5. **Reindexar:** rode `/sync-context` para regenerar `docs/_index.md` e o ponteiro — é o catálogo
   que a busca por significado lê (ver [`semantic-search.md`](../rules/semantic-search.md)).

## Regras
- **Nunca escreve na KB** (`.claude/kb/`) — isto é documentação humano×LLM, fora dela. A KB tem seu próprio
  caminho (`/train-kb`).
- **Nunca-destrutivo:** não apaga nem sobrescreve sem diff e confirmação; registros nunca perdem histórico.
- Deriva do código/eventos **reais** — não inventa.
- `docs/` é separado do README fixo do projeto (sem changelog no README).

## O que NÃO fazer
- Escrever conhecimento curado/agente-facing — isso é KB (`/train-kb`), não `docs/`.
- Regenerar a árvore de docs inteira (doc-rot) — atualize só o trecho tocado.
- Mudar texto existente sem mostrar o diff e obter aprovação. Registro **append-only** (passo 4) vai
  direto: não destrói nada.

**Próximo passo:** `/sync-context` (reindexa `docs/`).
