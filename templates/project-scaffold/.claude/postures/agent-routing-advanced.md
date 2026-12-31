# Agent-routing — avançado (carga SOB DEMANDA, fora do always-on)

> Lido pelo [`/max`](../commands/max.md) ao agir como hub e pelo
> [`/orchestrate`](../commands/orchestrate.md) ao montar o pacote de contexto. O núcleo (quando delegar,
> política de modelo) está em [`../rules/agent-routing.md`](../rules/agent-routing.md).

## Consultar as ligações

Cada ligação mora no arquivo de quem a usa. Busque com `Grep`, sem ler os arquivos inteiros:

| Pergunta | Onde |
|----------|------|
| Para quem os agentes passam o trabalho? | `^connects_to:` em `.claude/agents/` |
| Quem usa esta skill? | `^skills(_used)?:.*<skill>` em `.claude/agents/` |
| Que conhecimento existe no domínio? | `<domínio>` em `.claude/kb/_index.yaml` |
| Que entrada da KB cita esta? | `^related:.*<id>` em `.claude/kb/` |

O `/check` avisa quando o cabeçalho e o texto do agente discordam. Para **ver** tudo num mapa interativo:
`Invoke-GraphExport -Open` (`tools/graph-export.ps1`), página local que não vai para o git.

## Montar o pacote de uma task

O subagente não vê a conversa nem as ligações dos outros agentes. Mande no prompt: o objetivo, o que já foi descartado, os
arquivos, o critério de pronto e as entradas de KB do domínio (por default `operations` e
`implementation`).

## Cadeias que valem o segundo agente

| Situação | Cadeia |
|----------|--------|
| Mudança em superfície sensível | `code-reviewer` e `security-reviewer`, em paralelo |
| Falha sem causa óbvia | `debugger` → `test-writer` (teste de regressão) |
| Falta cobertura dos ATs | `test-writer` → `validator` |
| Tracking | `tracker` → `external-observer` (o disparo no alvo rodando) |
| Artefato sem o fonte | `reverse-engineer` → `security-reviewer` (segredo ou cripto embutidos) |

## Gatilho `ultracode`

A palavra **`ultracode`** no pedido é o opt-in do Claude Code para a ferramenta `Workflow`: prefira
`Workflow` a `/orchestrate` ou a uma cadeia de `Agent`. Detalhe em [`max-mode.md`](max-mode.md) §(a).
