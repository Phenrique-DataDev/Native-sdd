# Workflow SDD (sempre aplicado)

Este projeto usa **Spec-Driven Development**. Em trabalho de feature, escolha o caminho pelo que falta decidir, não
pelo tamanho:

| Falta decidir | Caminho |
|---------------|---------|
| nada: as regras estão no pedido ou no projeto | os passos de *Todo pedido que muda código*, com ou sem `/dev` |
| requisito, regra ou critério de aceite | `/define` → `/build` → `/sdd-ship` |
| também a arquitetura | `/define` → `/spec` → `/build` → `/sdd-ship` |
| o que construir | `/brainstorm` antes do `/define` |

## Mapa de fases

| Command | Também quando pedem | Artefato (em `.claude/sdd/`) |
|---------|---------------------|----------|
| `/brainstorm` | "explorar ideia" · *"think through"* | `features/BRAINSTORM_<FEATURE>.md` |
| `/define` | "critérios de aceite" · *"requirements", "acceptance criteria"* | `features/DEFINE_<FEATURE>.md` |
| `/spec` | "arquitetura", "spec técnica" · *"architecture", "tech spec"* | `features/DESIGN_<FEATURE>.md` |
| `/build` | "implemente" · *"implement"* | código + `reports/BUILD_REPORT_<FEATURE>.md` |
| `/sdd-ship` | "encerrar feature" · *"wrap up"* | `archive/<FEATURE>/SHIPPED_<DATE>.md` |

> **O idioma do projeto é seu.** As seções que os lints exigem valem em português ou inglês:
> **mantenha um só por documento**. São `## Não exercitado`/`## Not exercised`, `## Aberto`/`## Open`,
> `## Regras críticas`/`## Critical rules`, `## Lições aprendidas`/`## Lessons learned`, `**Geral:**`/`**Overall:**`
> e `## Verificação`/`## Verification`.

## Regras de engajamento

1. **Uma fase por vez, sem parar entre elas à toa.** Se pedirem `/build` sem DEFINE, faça o `/define` primeiro, sem
   perguntar em que fase entrar. Pedido de feature autoriza a sequência inteira: ao fechar uma fase, diga em uma
   linha o que saiu e siga. Pare só se pediram uma fase específica, por decisão cara de reverter que é do usuário,
   pela regra 4 ou pelo merge na `main`.
2. **Um artefato por fase, sem fundir.** Cada fase recebe o caminho do documento da anterior e não escreve sem ele.
   Os templates ficam em `.claude/sdd/templates/`; seção que não se aplica sai.
3. **DESIGN é para decisão de arquitetura:** componente ou dependência nova, armazenamento ou formato de dado novo,
   migração, contrato que outros consomem, integração externa, concorrência ou componente LLM. Sem isso, a fase sai e
   você diz em uma linha por quê; na dúvida, faça. No ciclo, o DEFINE não sai: sem critério de aceite escrito, o
   BUILD não tem alvo.
4. **Gate de qualidade:** o DEFINE não avança com lacuna que mude valor, permissão ou dado gravado. Busque a
   resposta no pedido e no projeto; o que sobrar, pergunte de uma vez e **pare**: quem decide seguir é o usuário, não
   você. Se ele mandar seguir, cada lacuna vira linha em *Assumptions*. Suposição desse tipo que ele ainda não viu
   também para: mostre, termine a resposta e só escreva código depois que ele responder.
5. **SHIPPED só depois** do BUILD_REPORT completo e verificado.
6. **Teste contraditório ou impossível: pare e pergunte.** Se dois testes exigem resultados opostos para a mesma
   entrada, ou nenhum código honesto passa em todos, não marque `xfail`/`skip`, não apague nem altere o teste para a
   suíte ficar verde. Deixe tudo como está, explique o conflito e peça a decisão, mesmo sob prazo.

## Todo pedido que muda código

Vale com ou sem command: pedido em texto comum segue estes passos sem precisar do `/dev`. `docs/combinados.md` leva
as regras de um pedido ao outro.

- **Antes do código:** leia os combinados, se existirem, e o código vizinho. O que o pedido não diz e muda o
  resultado (quem pode, limite, caso vazio ou repetido, total que já soma esse dado), procure no projeto. Pergunte de
  uma vez só o que sobrar e for caro de errar, e qual vale quando o pedido contraria um combinado; o resto, decida.
  Bug: reproduza antes de corrigir e refaça os passos do relato depois.
- **Antes de entregar:** rode a `## Verificação` do `project-context.md`. Abra os combinados de novo e passe
  linha a linha: a que alcança o que você fez, confira no código, não de memória; se faltou, corrija.
- **Ao terminar:** diga o que você decidiu sem estar no pedido. Grave nos combinados uma linha com a data para cada
  regra de negócio do pedido e para cada suposição sua que mude resultado, marcada `(suposição)`; crie o arquivo na
  primeira. Comando, campo e formato ficam fora: o código já mostra. Regra que mudou, corrija a linha dela.

## Dev Loop

Para o que não pede decisão de arquitetura nem requisito a descobrir, mesmo tocando vários arquivos. O command
acrescenta a trilha:

| Pedido | Command | Prova |
|---------|---------|----------|
| bug, upgrade de dependência, performance, refactor | `/dev` (trilha de manutenção) | antes/depois |
| "redesign", "refaz a tela", "está feia" | `/dev` (trilha de redesign) | antes/depois aprovado + `visual-check` |

**Redesign de tela que já existe não vai direto ao código**, mesmo sem mudar dado nem fluxo: antes de editar arquivo de
UI, rode `/dev` (via `Skill`) e siga a trilha dele. O antes e as direções vêm primeiro; sem aprovação do usuário, não implemente.
