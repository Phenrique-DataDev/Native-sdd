---
description: "Fase 2 SDD — arquitetura e spec técnica"
argument-hint: "<caminho do DEFINE>"
---

# /spec — Fase 2 (Design)

Decidir **como** construir o que o DEFINE pediu, quando a feature traz decisão de arquitetura. Sem essa decisão,
o DEFINE vai direto ao `/build`.

## Antes de começar
- Leia o DEFINE em `$ARGUMENTS`, o template `.claude/sdd/templates/DESIGN_TEMPLATE.md` e os padrões que o
  código já segue. Lacuna do DEFINE em que o usuário mandou seguir é risco do design.
- **KB:** se o DEFINE declara domínios e `.claude/kb/_index.yaml` lista entradas deles, leia as de
  `implementation` (schemas, IDs) e `operations` (runbooks), e use os nomes e contratos reais em vez de
  improvisar. KB vazia ou domínio sem entrada: siga o design, sem parar por isso.

## Produza
Gere `.claude/sdd/features/DESIGN_<FEATURE>.md` seguindo o template. Seção que não se aplica sai.
- **Decisões**: cada escolha com a alternativa descartada e o motivo. É a parte que o código não conta.
- **Arquitetura e componentes**, com diagrama só quando houver mais de dois componentes trocando dados.
- **Integration Points**, com o que já soma, lista, exporta ou junta o dado que a feature cria
  ou muda. Achou um que o DEFINE não cita: decida pelo que o projeto diz dele e acrescente o AT ao DEFINE.
- **Testing Strategy**: só o que o AT não diz sozinho (nível do teste, dublê, dado de teste).
- **Error Handling**, **Security** e **Observability** do que esta feature traz de novo.
- **Localização e infra**; **volta atrás** só com
  migração de dados, contrato público ou deploy.
- **Componente LLM** só quando o DEFINE diz `Componente LLM` = sim: antes de escolher a arquitetura, leia
  `.claude/postures/llm-systems.md` (a escada de padrões; subir de degrau pede número do Eval Set).

O design mais simples que cumpre o DEFINE e as Constraints dele é o certo.

**Próximo passo:** `/build .claude/sdd/features/DESIGN_<FEATURE>.md`
