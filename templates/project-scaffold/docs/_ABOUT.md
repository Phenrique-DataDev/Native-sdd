# docs/ — Documentação do projeto (humano × LLM)

> Onde mora a documentação que **não entra na KB e nem deveria**: doc de código/módulos, ADR,
> runbook/onboarding, **registros de acontecimentos** (append-only) e referência/notas. É para **humano
> e LLM** — markdown que a pessoa lê e o agente carrega sob demanda (sem custar o orçamento da KB, que é
> sempre-on). Produzida pelo subagent `documenter` ou pelo comando `/document`.

## Para que serve

- **Doc de código:** como módulos/partes funcionam, referência derivada do código real, ADRs (decisões).
- **Acontecimentos:** o que mudou/ocorreu — entradas **datadas, append-only** (histórico imutável).
- **Runbook / onboarding:** como rodar, operar e retomar o projeto.
- **Referência / notas:** material humano×LLM longo que não cabe na KB.
- **Combinados (`combinados.md`):** as regras de negócio dos pedidos e as suposições do agente, uma linha cada,
  para o próximo pedido não as perder. O agente lê antes de codar, confere linha a linha antes de entregar e
  grava ao terminar; a linha da regra que muda é corrigida (não é registro append-only).

## O que NÃO é

| Não confundir com | Onde isso vive |
|-------------------|----------------|
| Conhecimento **curado e agente-facing** do domínio | `.claude/kb/` (via `/train-kb`) |
| Insumo que **chega de fora** (specs, planilhas, solicitações) | `inbox/` |
| Artefatos SDD gerados (BRAINSTORM/DEFINE/DESIGN/BUILD/SHIPPED) | `.claude/sdd/` |
| **Fila de trabalho** do projeto (o que falta fazer, com critério de entrada) | `BACKLOG.md` (raiz) |
| Documentação viva e **fixa** do projeto (sem changelog) | `README.md` (raiz) |

## Convenção

`docs/_index.md` é **gerado por `/sync-context`** (não editar à mão). A disciplina de escrita —
**append-only para registros, pontual e nunca-destrutiva para doc de código** — está no
subagent `documenter` (`.claude/agents/documenter.md`). Nunca se escreve na KB a partir daqui.
