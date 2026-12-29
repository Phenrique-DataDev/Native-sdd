# 02 · Execução com SDD

> Como **tocar o trabalho** com IA via **Spec-Driven Development (SDD)**: especificar antes
> de codar, uma fase por vez, com verificação real. O *porquê* aqui; os comandos em
> [`../../docs/USO.md`](../../docs/USO.md); a regra operacional em
> [`workflow-sdd.md`](../../templates/project-scaffold/.claude/rules/workflow-sdd.md).

## Princípio

Código é a **última** etapa, não a primeira. SDD força clareza antes do esforço: cada fase
produz um artefato que a próxima consome, então ambiguidade é resolvida no papel — barato —
antes de virar retrabalho — caro. A disciplina vale porque **um artefato por fase** mantém
o raciocínio rastreável e revisável.

## As fases

| # | Fase | Pergunta que responde | Artefato |
|---|------|------------------------|----------|
| 0 | **Brainstorm** | *Vale a pena? Quais caminhos existem?* | `BRAINSTORM_<FEATURE>.md` |
| 1 | **Define** | *O que exatamente, e como sei que está pronto?* | `DEFINE_<FEATURE>.md` |
| 2 | **Design** | *Como vou construir? Que trade-offs?* | `DESIGN_<FEATURE>.md` |
| 3 | **Build** | *Construir + provar que funciona.* | código + `BUILD_REPORT_<FEATURE>.md` |
| 4 | **Ship** | *Encerrar, arquivar, registrar o aprendizado.* | `SHIPPED_<DATE>.md` |

Artefatos vivem em `.claude/sdd/` (`features/`, `reports/`, `archive/`).

## Regras de engajamento

1. **Uma fase por vez, sem parar entre elas.** O BRAINSTORM sai quando o pedido já traz os requisitos; o DESIGN,
   quando não há decisão de arquitetura. O DEFINE não sai: sem ele, o BUILD não tem alvo.
2. **Passe o artefato anterior** como contexto da fase seguinte (a cadeia BRAINSTORM →
   DEFINE → DESIGN → BUILD → SHIP).
3. **Não funda fases** num documento gigante — um artefato por fase.
4. **Gate de qualidade no DEFINE:** nenhuma lacuna que mude valor, permissão ou dado gravado segue sem resposta;
   quem decide seguir com ela aberta é o usuário.
5. **Verificação real no BUILD:** lint, type-check e testes da stack; cobrir os
   *Acceptance Tests* do DEFINE. Nada é "pronto" com teste falhando.

## Dev Loop

Quando nada falta decidir, o ciclo é peso morto. Use **`/dev`**: vai direto ao código, sem os artefatos. A escolha
entre o ciclo e o Dev Loop é de quanta **decisão** falta, não de tamanho.

## Subagents

Trabalho focado e independente é delegado a subagents (ferramenta `Agent`), que rodam em
contexto próprio. O scaffold traz um catálogo de **12 experts de papel**; os mais usados no ciclo:

- `@explorer` — mapear código/arquitetura desconhecida (read-only).
- `@test-writer` — gerar/completar testes cobrindo os Acceptance Tests.
- `@code-reviewer` — revisar diff/PR antes de encerrar.

Os demais (`security-reviewer`, `validator`, `debugger`, `git-workflow`, `documenter`,
`external-observer`, `reverse-engineer`, `designer`, `tracker`) e as fronteiras entre eles estão
no roteamento.

Quando não há subagent dedicado, o slash command da fase é **auto-contido**. Roteamento e
mapa em [`agent-routing.md`](../../templates/project-scaffold/.claude/rules/agent-routing.md).

## Veja também

- Como contextualizar a IA antes de executar: [`../01-onboarding/`](../01-onboarding/)
- Padrões de qualidade e convenções: [`../03-standards/`](../03-standards/)
