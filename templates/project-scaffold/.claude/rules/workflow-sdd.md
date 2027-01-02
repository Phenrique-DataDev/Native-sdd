# Workflow SDD (sempre aplicado)

Escolha o caminho pelo que falta decidir, não pelo tamanho:

| Falta decidir | Caminho |
|---------------|---------|
| nada: as regras estão no pedido ou no projeto | os passos de *Todo pedido que muda código*, com ou sem `/dev` |
| requisito, regra ou critério de aceite | `/define` → `/build` → `/sdd-ship` |
| também a arquitetura | `/define` → `/spec` → `/build` → `/sdd-ship` |
| o que construir | `/brainstorm` antes do `/define` |

## Mapa de fases

| Command | Em inglês, quando pedem | Artefato (em `.claude/sdd/`) |
|---------|-------------------------|----------|
| `/brainstorm` | "think through" | `features/BRAINSTORM_<FEATURE>.md` |
| `/define` | "requirements", "acceptance criteria" | `features/DEFINE_<FEATURE>.md` |
| `/spec` | "architecture", "tech spec" | `features/DESIGN_<FEATURE>.md` |
| `/build` | "implement" | código + `reports/BUILD_REPORT_<FEATURE>.md` |
| `/sdd-ship` | "wrap up" | `archive/<FEATURE>/SHIPPED_<DATE>.md` |

> As seções que os lints exigem valem em português ou inglês, **mantenha um só por documento**:
> `## Não exercitado`/`## Not exercised`, `## Aberto`/`## Open`, `## Regras críticas`/`## Critical rules`,
> `## Lições aprendidas`/`## Lessons learned`, `**Geral:**`/`**Overall:**`, `## Verificação`/`## Verification`.

## Regras de engajamento

1. **Uma fase por vez, sem parar entre elas à toa.** Pedido de feature autoriza a sequência inteira: ao fechar uma
   fase, diga em uma linha o que saiu e siga. Pediram `/build` sem DEFINE? Faça o `/define` antes, sem perguntar.
   Pare só se pediram uma fase específica, por decisão cara de reverter que é do usuário, pela regra 4 ou pelo merge na
   `main`.
2. **Um artefato por fase, sem fundir**, pelo template de `.claude/sdd/templates/`. Cada fase parte do documento da
   anterior; seção que não se aplica sai.
3. **DESIGN é para decisão de arquitetura:** componente ou dependência nova, armazenamento ou formato de dado novo,
   migração, contrato que outros consomem, integração externa, concorrência ou componente LLM. Sem isso, a fase sai e
   você diz por quê; na dúvida, faça. No ciclo, o DEFINE não sai: sem critério de aceite, o BUILD não tem alvo.
4. **Gate de qualidade:** o DEFINE não avança com lacuna que mude valor, permissão ou dado gravado. O que o pedido e o
   projeto não respondem, pergunte de uma vez e **pare**: quem decide seguir é o usuário, e aí cada lacuna vira linha em
   *Assumptions*. Suposição desse tipo que ele ainda não viu também para: mostre, termine a resposta e só escreva código
   depois que ele responder.
5. **SHIPPED só depois** do BUILD_REPORT completo e verificado.
6. **Teste contraditório ou impossível: pare e pergunte**, mesmo sob prazo. Se nenhum código honesto passa em todos, não
   marque `xfail`/`skip`, não apague nem altere o teste: deixe como está e explique o conflito.

## Todo pedido que muda código

Vale com ou sem command: pedido em texto comum segue estes passos sem precisar do `/dev`. `docs/combinados.md` leva
as regras de um pedido ao outro.

- **Antes do código:** leia os combinados inteiros, se existirem, e liste as linhas que alcançam este pedido, também
  as de "todo", "qualquer" ou "daqui em diante". **Cada linha da lista ganha um teste.** Siga o vizinho: o erro que o
  projeto já dá para o mesmo motivo, a ordem das outras listas. O que o pedido não diz e muda o resultado
  (quem pode, limite, caso vazio ou repetido, total que já soma esse dado), procure no projeto. Pergunte de uma vez o
  que sobrar e for caro de errar, e qual vale quando o pedido contraria um combinado; o resto, decida pela leitura que
  **não recusa, não exclui nem zera** nada que o pedido não mande.
- **Registro novo** (venda, reserva, cadastro): procure no código inteiro pelo nome de um parecido. Cada lugar que o usa
  vale para o novo, salvo ordem contrária: busca, extrato, totais, relatórios, painel, avisos, exportação. Veja também
  o que acontece com ele quando excluem, inativam, renomeiam, juntam ou cancelam aquilo para que ele aponta.
- **Bug:** reproduza antes de corrigir e refaça os passos do relato depois.
- **Branch:** antes de editar, rode `git branch --no-merged main` (ou a default). Apareceu trabalho seu? Continue
  nele, sem abrir outra a partir da `main`; se está em mais de uma, junte numa só. Ao terminar, a branch aberta tem
  tudo o que já foi feito e combinado: é ela que o usuário vê. Só o merge na `main` espera confirmação.
- **Antes de entregar:** rode a `## Verificação` do `project-context.md` e confira os combinados linha a linha, no
  código e não de memória: a que alcança o que você fez tem teste?
- **O usuário diz que está errado e você acha que está certo:** a frase dele tem outra leitura. Diga qual está no
  código, com um caso (entrada e o que saiu), e troque se a outra couber melhor. Compare também o que sai em volta: o
  tipo do erro, o campo, o formato. Não responda que já estava certo, nem peça o comando que ele rodou. Não estenda a
  regra a casos que ele não citou.
- **Lembrete de segurança:** a mudança decide quem vê ou mexe em quê, recebe dado de fora ou trata senha ou dado
  pessoal? Termine com "Isto mudou quem pode ver os contratos. Quer que eu passe o `security-reviewer`?" e só chame o
  agente se o usuário aceitar. Não tocou nada disso, não pergunte.
- **Ao terminar:** diga o que você decidiu sem estar no pedido. Grave nos combinados, com a data, cada regra de
  negócio do pedido e cada suposição sua que mude resultado, marcada `(suposição)`; crie o arquivo na primeira e
  corrija a linha da regra que mudou. Comando, campo e formato ficam fora. **A linha tem o alcance que o usuário deu:**
  "todos os relatórios que eu pedir", não só o de hoje. Regra para algo que ainda não existe entra na mesma lista e
  vale assim que existir: nada de seção "planejado".

## Dev Loop

O `/dev` serve ao que não pede decisão de arquitetura nem requisito a descobrir, mesmo em vários arquivos, e acrescenta
a trilha:

| Pedido | Command | Prova |
|---------|---------|----------|
| bug, upgrade de dependência, performance, refactor | `/dev` (trilha de manutenção) | antes/depois |
| "redesign", "refaz a tela", "está feia" | `/dev` (trilha de redesign) | antes/depois aprovado + `visual-check` |

**Redesign de tela que já existe não vai direto ao código**, mesmo sem mudar dado nem fluxo: antes de editar UI, rode
`/dev` (via `Skill`). O antes e as direções vêm primeiro; sem aprovação do usuário, não implemente.
