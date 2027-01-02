---
description: "Fase 1 SDD — capturar requisitos e critérios de aceite"
argument-hint: "<caminho do BRAINSTORM ou descrição>"
---

# /define — Fase 1 (Define)

Transformar o pedido em **requisitos verificáveis**.

## Antes de começar
- Leia o BRAINSTORM ou a descrição em `$ARGUMENTS` e o template `.claude/sdd/templates/DEFINE_TEMPLATE.md`.
- Leia `docs/combinados.md`, se existir (seção *Todo pedido que muda código* do `workflow-sdd.md`). As linhas que
  atingem esta feature entram como AT; se o pedido contraria uma delas, pergunte qual vale.
- **Quem já usa o dado.** Feature que cria ou muda registro, valor ou cadastro atinge o que já existe em volta.
  Procure no código e na documentação o que hoje soma, lista, busca, avisa, exporta, junta, cancela, inativa ou apaga
  esse tipo de coisa, começando pelo nome de um registro parecido, e decida cada caso pelo que o projeto já diz dele
  ("o total é tudo o que foi cobrado" inclui a cobrança nova): o que muda vira AT; o que fica igual vai para Out of
  Scope, com a frase ou o arquivo que sustenta. Só vira pergunta o que o projeto não responde.
- **O que já existe.** Em funcionalidade nova, procure no projeto, na plataforma e nas ferramentas já em uso o que
  resolve o problema, mesmo que em parte, e escreva no DEFINE o que é e por que não basta. Não basta, ou não achou
  nada: siga, sem pergunta. **Basta:** diga antes de escrever o DEFINE e recomende não fazer (seção *Gate*).
- **O que o pedido não decide.** Para cada regra do pedido, procure a situação que o sistema aceita e ela não
  resolve: a entrada que falta, duas regras valendo ao mesmo tempo, o que muda depois de gravado. Passe por estas, que
  quase nunca vêm escritas:
  - **prazo e vencimento:** caiu em fim de semana ou feriado; dias corridos ou úteis; o próprio dia conta;
  - **valor:** o valor no limite; teto e mínimo; para onde arredonda e em que passo; período incompleto é cheio ou
    proporcional; período que atravessa duas tabelas de preço;
  - **quantidade:** a conta é por item, por pedido, por dia, por pessoa ou por contrato;
  - **registro:** o mesmo registro lançado duas vezes, qual vale; cancelado depois, o que já foi cobrado fica ou sai;
    preço, dono ou cadastro que mudou, vale o da época ou o de agora; quem tem pendência continua podendo.

  Regra do negócio vem antes de pergunta sobre ferramenta, formato ou layout. Busque a resposta no pedido, no código e
  na documentação. O que seguir aberto e mudar valor, permissão ou dado gravado vira pergunta: todas numa rodada só,
  em lista numerada, cada uma com a sua recomendação. Não corte a lista para caber no `AskUserQuestion`, que aceita
  poucas por vez. O resto você decide e registra em *Assumptions*. **Nem a recomendação nem a suposição recusa, exclui
  ou zera** algo que o pedido não manda: um "pode seguir" viraria regra que ninguém pediu. Pedido que já responde tudo
  segue sem pergunta.

## Produza
Gere `.claude/sdd/features/DEFINE_<FEATURE>.md` seguindo o template. **O documento acompanha o tamanho do
pedido:** seção que não se aplica sai, em vez de ficar com `N/A`, e o que o pedido já diz não se reescreve com
outras palavras em três seções.

As regras de negócio do pedido vão também para `docs/combinados.md`, uma linha com a data, sem perguntar e sem esperar
a KB, com o alcance que o usuário deu: a que só vale para pedidos futuros não tem outro lugar onde ficar. As
*Assumptions* entram lá no fim do `/build`, já confirmadas pelo código.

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
- **Suposição que muda valor, permissão ou dado gravado: mostre e espere.** Se o usuário ainda não a viu, liste-a
  na conversa, numerada, e **termine a resposta ali**: `/spec`, `/build` e código ficam para depois que ele
  responder. Junte-as às perguntas, se houver, para ele responder uma vez só. "Ok" ou "pode seguir" aceita todas;
  a correção atualiza o DEFINE e os AT antes do código.
- **Não fazer é um fim aceito.** Quem decide é o usuário. Se ele aceitar, registre no `BACKLOG.md`, em
  *Decidido: NÃO fazer*, o motivo e o que reabriria; não gere o DEFINE, e o BRAINSTORM, se houver, vai para
  `.claude/sdd/archive/<FEATURE>/`: em `features/`, ele contaria como feature aberta. Se ele quiser a feature assim
  mesmo, ou se não houver quem responda, siga, com isso escrito no DEFINE.
- **Sem suposição dessas, siga** para a próxima fase na mesma resposta. Siga também, e mostre a lista no fim, se o
  usuário já mandou ir até o fim sem parar ou se não há quem responda (`claude -p`).

## O que NÃO fazer

- Pôr no `## Julgamento humano` um critério que tem número, unidade ou condição binária: é AT com Falsificador.
- Escrever AT de saída de modelo com `Then` exato e uma rodada só.

## Próxima fase
- **A feature pede decisão de arquitetura** → `/spec .claude/sdd/features/DEFINE_<FEATURE>.md`. Pede quando traz
  componente ou dependência nova, armazenamento ou formato de dado novo, migração, contrato que outros consomem,
  integração externa, concorrência ou componente LLM.
- **Não pede** → `/build .claude/sdd/features/DEFINE_<FEATURE>.md`, e diga em uma linha por que o DESIGN saiu.
