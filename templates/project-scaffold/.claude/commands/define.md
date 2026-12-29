---
description: "Fase 1 SDD — capturar requisitos e critérios de aceite"
argument-hint: "<caminho do BRAINSTORM ou descrição>"
---

# /define — Fase 1 (Define)

Transformar o pedido em **requisitos verificáveis**.

## Antes de começar
- Leia o BRAINSTORM ou a descrição em `$ARGUMENTS` e o template `.claude/sdd/templates/DEFINE_TEMPLATE.md`.
- Leia `docs/combinados.md`, se existir: são as regras que o usuário já disse valerem para os próximos
  pedidos. As que atingem esta feature entram como Constraint ou AT; se o pedido contraria uma delas,
  pergunte qual vale.
- **Quem já usa o dado.** Feature que cria ou muda registro, valor ou cadastro atinge o que já existe em volta.
  Procure no código e na documentação o que hoje soma, lista, exporta, junta, cancela ou apaga esse tipo de
  coisa e decida cada caso pelo que o projeto já diz dele ("o total é tudo o que foi cobrado" inclui a cobrança
  nova): o que muda vira AT; o que fica igual vai para Out of Scope, com a frase ou o arquivo que sustenta. Só
  vira pergunta o que o projeto não responde.
- **O que o pedido não decide.** Para cada regra do pedido, procure a situação que o sistema aceita e ela não
  resolve: o valor no limite, a entrada que falta, duas regras valendo ao mesmo tempo, o que muda depois de
  gravado. Busque a resposta no pedido, no código e na documentação. O que seguir aberto e mudar valor, permissão
  ou dado gravado vira pergunta: todas numa rodada só, em lista numerada, cada uma com a sua recomendação. Não
  corte a lista para caber no `AskUserQuestion`, que aceita poucas por vez. O resto você decide e registra em
  *Assumptions*. Pedido que já responde tudo segue sem pergunta.

## Produza
Gere `.claude/sdd/features/DEFINE_<FEATURE>.md` seguindo o template. **O documento acompanha o tamanho do
pedido:** seção que não se aplica sai, em vez de ficar com `N/A`, e o que o pedido já diz não se reescreve com
outras palavras em três seções.

Regra que o usuário disse valer além desta feature vai também para `docs/combinados.md`, criado na
primeira: uma linha com a data, sem perguntar e sem esperar a KB. Regra que mudou, corrija a linha dela.
Suposição sua fica em Assumptions, não lá.

## Acceptance Tests

- **Todo AT de comportamento executável tem Falsificador:** a condição concreta que o faz reprovar ("a
  validação de `email` for removida"). Se a resposta for "nada óbvio" ou "o sistema inteiro", o AT está vago:
  reescreva. AT de redação, estrutura ou decisão diz ali o que o verifica (lint, revisão humana).
- **Número onde há medida:** "mais rápido" não é critério; "p95 < 200 ms" é.
- **Saída de modelo é taxa.** Quando o `Then` depende do que um LLM responde (classificar, extrair, resumir,
  escolher a tool), marque `Componente LLM` = sim e preencha o `## Eval Set`: N casos fixos e versionados,
  métrica, limiar e baseline do degrau mais simples (um prompt só); cadeia, roteador ou agente só entram se o
  superarem. Juiz, nesta preferência: determinístico > rubrica escrita > LLM-judge de **outro** modelo. O código
  em volta (parse, retry, fallback, roteamento) continua AT comum, com o modelo stubado.
- **O que só uma pessoa julga** (game feel, dificuldade, tom, clareza de uma tela) vai para o
  `## Julgamento humano`, depois de decomposto: altura do pulo e tempo de quadro são AT; só o resto vai para
  lá, com quem julga, como e o que conta como aprovado. Quem constrói não julga.

## Gate
O DEFINE fecha quando **nenhuma lacuna que mude valor, permissão ou dado gravado** ficou sem resposta ou sem uma
suposição à vista do usuário.

- **Pedido vago** (não dá para dizer quem sofre, o que muda ou o que fica de fora): carregue a skill
  [`grill-me`](../skills/grill-me/SKILL.md) (tool `Skill`) e feche as lacunas em rodadas, sem inventar requisito.
- **Pergunta aberta:** espere a resposta. Se o usuário mandar seguir sem responder, siga: cada lacuna vira uma
  linha em **Assumptions**, com o que se supôs e o que muda se estiver errado.
- Ao fechar, mostre na conversa,
  numeradas, as *Assumptions* que mudam resultado, para o usuário corrigir pelo número, e siga. Suposição que só
  existe no arquivo ninguém corrige; a correção que vier atualiza o DEFINE e os AT antes do código.

## O que NÃO fazer

- Pôr no `## Julgamento humano` um critério que tem número, unidade ou condição binária: é AT com Falsificador.
- Escrever AT de saída de modelo com `Then` exato e uma rodada só.

## Próxima fase
- **A feature pede decisão de arquitetura** → `/spec .claude/sdd/features/DEFINE_<FEATURE>.md`. Pede quando traz
  componente ou dependência nova, armazenamento ou formato de dado novo, migração, contrato que outros consomem,
  integração externa, concorrência ou componente LLM.
- **Não pede** → `/build .claude/sdd/features/DEFINE_<FEATURE>.md`, e diga em uma linha por que o DESIGN saiu.
