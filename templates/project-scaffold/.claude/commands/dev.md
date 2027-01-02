---
description: "Dev Loop — direto ao código, quando nada falta decidir"
argument-hint: "<descrição da tarefa>"
---

# /dev — Dev Loop

Direto ao código, quando nada falta decidir: ajuste, correção, script, protótipo ou funcionalidade com as regras
já escritas no pedido.

## Quando NÃO usar
Se a tarefa pede decisão de arquitetura ou tem requisito a descobrir com o usuário, prefira o SDD: comece por
`/brainstorm` ou `/define`. Tocar vários arquivos, sozinho, não é motivo. Funcionalidade nova com as regras já
escritas no pedido também não.

## Processo
1. Confirme o objetivo de `$ARGUMENTS` em 1 frase e os critérios de "pronto".
2. Leia `project-context.md` para respeitar stack e convenções, e veja como o código vizinho faz. O que o
   projeto mantém junto (teste, documentação, controle de acesso) faz parte da tarefa. Leia também
   `docs/combinados.md`, se existir (seção *Todo pedido que muda código* do `workflow-sdd.md`). Pedido que
   contraria uma linha dele é lacuna do passo 3.
3. **Feche as lacunas antes do código.** Para o que o pedido não diz e muda o resultado (quem pode,
   limite, caso vazio ou repetido, dado que já existe, relatório ou total que já soma esse dado), procure a resposta no código, na documentação e
   em `.claude/sdd/`. Só o que continuar sem resposta e for caro de errar vira pergunta, em uma rodada só
   (`AskUserQuestion`, com a sua recomendação). O resto você decide e declara no passo 6. Se nada faltar,
   siga sem perguntar.
4. Implemente de forma enxuta, em branch de trabalho, conforme os itens *Registro novo* e *Branch* do `workflow-sdd.md`.
5. **Verifique:** rode os comandos da seção `## Verificação` do `project-context.md` (lint, depois teste); mostre a
   saída real. Sem a seção ou sem teste declarado, diga que deduziu o comando, rode o que deduziu e ofereça gravá-lo
   lá. Depois **confira os combinados:** passe `docs/combinados.md` linha a linha, veja se a que alcança o que você
   fez tem teste, corrija o que faltou e registre as regras e suposições deste pedido, sem perguntar e sem esperar a
   KB.
6. Resuma o que mudou, os arquivos afetados e o que você decidiu sem estar no pedido. Feche com o *Lembrete de
   segurança* do `workflow-sdd.md`, se a mudança pedir.

## Trilha de manutenção

Bug, upgrade, performance e refactor seguem o processo acima, com uma prova a mais **antes** da mudança:

- **Bug:** reproduza pelos passos do relato e deixe um teste que falha pelo defeito; ele fica na suíte. Causa não
  óbvia → subagente `debugger`. Teste verde não prova que o sintoma sumiu: depois da correção, **refaça os passos do
  relato** e diga se ele sumiu, sumiu em parte ou continua. O que não deu para refazer sai como não refeito, com o
  motivo. Relato que não é defeito termina sem mudança de código, com o que sustenta isso.
- **Upgrade de dependência:** leia o changelog entre as duas versões e liste as quebras que atingem este
  código.
- **Performance:** meça antes e depois com o mesmo comando; sem os dois números, não é melhoria.
- **Refactor:** suíte verde antes de começar e a mesma suíte, sem editar asserção, verde no fim.

Se a correção muda contrato público, dado ou arquitetura, vá para o `/define`.

## Trilha de redesign de tela

Quando `$ARGUMENTS` é refazer a cara de uma tela que já existe (layout, hierarquia, componentes),
sem mudar dado, fluxo nem contrato, o processo acima vira estas 4 etapas. Se mexer em dado, fluxo
ou contrato, não é redesign: vá para o `/define`.

1. **Brief.** A tela (rota ou arquivo), o que incomoda nela, o que não pode mudar e as larguras que
   contam. Leia `.claude/rules/design-system.md`, se existir. Peça: subagente `designer`, modo
   **Refinar**.
2. **Protótipo antes/depois.** Registre o **antes** com a skill `visual-check`, nas larguras do
   brief. Prototipe cada direção sobre a página real (seção "Protótipo de direção" do
   `visual-check`). Com ≥ 2 direções viáveis, compare os PNGs com a skill `decision-preview`; com uma
   só, mostre o antes e a direção lado a lado.
3. **Aprovação.** O usuário escolhe pela pergunta que fecha o `decision-preview`, ou por
   `AskUserQuestion`. A direção aprovada vira a spec. **Sem aprovação, não implemente.**
4. **Implementação + `visual-check`.** Implemente a direção aprovada e rode o `visual-check` nas
   mesmas larguras do antes. A entrega é o par antes/depois com o PNG de cada largura; sem rota
   calibrada, diga "verificação visual não rodou" e o que ficou sem ver. Os PNGs ficam na pasta
   temporária e somem, então o par precisa ficar registrado: republique o artifact da etapa 2 com o
   depois ao lado da direção aprovada, ou, sem `Artifact`, salve a página no mesmo caminho que o
   `decision-preview` usa.

## Regras
- Sem cerimônia de artefatos SDD — mas a mesma disciplina de verificação.
- Conventional Commits; não tocar `main` sem confirmação.
