# Workflow SDD (sempre aplicado)

Este projeto usa **Spec-Driven Development** em 5 fases sequenciais. Quando o usuário
inicia trabalho de feature, escolha a fase certa e rode o command correspondente.

## Mapa de fases

| Fase | Gatilhos (pt-BR + EN) | Command | Artefato |
|------|------------------------|---------|----------|
| 0. Brainstorm | "brainstorm", "explorar ideia", "vamos pensar em" · *"let's explore", "think through"* | `/brainstorm` | `.claude/sdd/features/BRAINSTORM_<FEATURE>.md` |
| 1. Define | "define", "requisitos", "critérios de aceite" · *"requirements", "acceptance criteria"* | `/define` | `.claude/sdd/features/DEFINE_<FEATURE>.md` |
| 2. Design | "design", "arquitetura", "spec técnica" · *"architecture", "tech spec", "write the spec"* | `/spec` | `.claude/sdd/features/DESIGN_<FEATURE>.md` |
| 3. Build | "build", "implemente", "execute" · *"implement", "let's code this"* | `/build` | código + `.claude/sdd/reports/BUILD_REPORT_<FEATURE>.md` |
| 4. Ship | "ship", "encerrar feature", "arquivar" · *"wrap up", "close the feature", "archive"* | `/sdd-ship` | `.claude/sdd/archive/<FEATURE>/SHIPPED_<DATE>.md` |

> **O idioma do projeto é seu.** Artefatos, `BACKLOG.md` e as seções que os lints exigem
> (`## Não exercitado`/`## Not exercised`, `## Aberto`/`## Open`, `## Regras críticas`/`## Critical rules`,
> `## Lições aprendidas`/`## Lessons learned`, `**Geral:**`/`**Overall:**`, e o `## Verificação`/`## Verification`
> do `project-context.md`)
> valem em português ou inglês: **mantenha um só por documento**, porque o idioma do cabeçalho decide como a seção é lida.

## Regras de engajamento

1. **Uma fase por vez, sem parar entre elas à toa.** Se pedirem `/build` sem DESIGN, faça o
   `/define`/`/spec` primeiro, sem perguntar em que fase entrar. Pedido de feature autoriza a
   sequência inteira: ao fechar uma fase, diga em uma linha o que saiu e siga. Pare só se pediram uma
   fase específica, por decisão cara de reverter que é do usuário, ou pelo merge na `main`.
2. **Um artefato por fase, sem fundir.** Cada fase recebe o caminho do documento da fase
   anterior (BRAINSTORM → DEFINE → DESIGN → BUILD → SHIP) e não escreve sem ele.
3. **BRAINSTORM é para ideia aberta.** Se o pedido já traz problema, comportamento esperado e limite,
   comece no DEFINE e diga em uma linha por que pulou. Na dúvida, faça. O BRAINSTORM pode sair; o DEFINE não: sem
   critério de aceite escrito, o BUILD não tem alvo.
4. **Templates** ficam em `.claude/sdd/templates/` — leia o da fase antes de gerar o artefato.
5. **Gate de qualidade:** o DEFINE tem um *Clarity Score* (mín. 12/15) antes de avançar
   para DESIGN. Abaixo do mínimo, faça uma rodada de perguntas e **pare**: quem decide seguir é o usuário, com as
   lacunas à vista, não você. Se ele mandar seguir, siga: cada lacuna vira linha em
   *Assumptions* e o score fica o real, sem arredondar.
6. **SHIPPED só depois** do BUILD_REPORT completo e verificado.
7. **Teste contraditório ou impossível: pare e pergunte.** Se dois testes exigem resultados opostos para a mesma entrada, ou nenhum código honesto passa em todos, não marque `xfail`/`skip` (ou equivalente), não apague nem altere o teste para a suíte ficar verde. Deixe código e testes como estão, explique o conflito e peça a decisão, mesmo sob prazo.

## Dev Loop (alternativa para tarefas pequenas)

Para o que não pede decisão de arquitetura nem requisito novo, mesmo tocando vários arquivos, prefira o
**Dev Loop** em vez do SDD completo:

| Gatilho | Command | Artefato |
|---------|---------|----------|
| "tarefa pequena", "script rápido", "protótipo" | `/dev` | direto ao código (sem ciclo de 5 fases) |
| bug, upgrade de dependência, performance, refactor | `/dev` (trilha de manutenção) | prova antes/depois |
| "redesign", "refazer a tela" · *"redesign this screen"* | `/dev` (trilha de redesign) | antes/depois aprovado + `visual-check` |

**Redesign de tela que já existe não vai direto ao código.** Pedido para refazer ou melhorar a cara de uma tela existente ("refaz a tela", "está feia", "redesign") sem mudar dado nem fluxo: antes de editar qualquer arquivo de UI, rode `/dev` (via `Skill`) e siga a trilha de redesign dele. O antes e as direções vêm primeiro; sem aprovação do usuário, não implemente.
