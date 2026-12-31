---
description: "Fase 0 SDD — explorar a ideia antes de definir requisitos"
argument-hint: "<ideia, pergunta ou caminho de arquivo>"
---

# /brainstorm — Fase 0 (Brainstorm)

Explorar `$ARGUMENTS` por diálogo **antes** de capturar requisitos formais.

## Antes de começar
- Leia `AGENTS.md`, `.claude/rules/project-context.md` e o template
  `.claude/sdd/templates/BRAINSTORM_TEMPLATE.md`.
- Se o projeto não estiver inicializado (`status: template`), avise do `/setup` em uma linha e siga.

## Processo
1. **Contexto** — explore estrutura do projeto, padrões existentes, commits recentes e o que já resolve o problema,
   mesmo que em parte.
2. **Interrogatório** — carregue a skill [`grill-me`](../skills/grill-me/SKILL.md) (tool `Skill`)
   e conduza as rodadas até a *frontier* esvaziar. Este **é** o passo de perguntas da fase: não o
   troque por perguntas soltas nem por uma pergunta por turno. O que o passo 1 pode descobrir sozinho
   não entra na rodada — rodada carrega **decisão**, não fato.
3. **Amostras** — colete dados/arquivos de exemplo que sirvam de *grounding* (few-shot).
4. **Abordagens** — proponha 2–3 caminhos com prós/contras e recomende um. **Não fazer** é um deles quando o que já
   existe basta ou quando ninguém relatou a dor.
5. **YAGNI** — corte o que for desnecessário; registre o que foi removido.
6. **Valide** — uma confirmação do entendimento no fim; divida em incrementos só se a ideia tiver partes
   que se decidem em separado.

## Saída
Gere `.claude/sdd/features/BRAINSTORM_<FEATURE>.md` seguindo o template (inclua as
abordagens, decisões, itens cortados e um rascunho dos requisitos para o DEFINE).

**Se a decisão for não fazer**, a fase termina aqui, sem o arquivo: registre no `BACKLOG.md`, em
*Decidido: NÃO fazer*, o motivo e o que reabriria.

**Próximo passo:** `/define .claude/sdd/features/BRAINSTORM_<FEATURE>.md`
