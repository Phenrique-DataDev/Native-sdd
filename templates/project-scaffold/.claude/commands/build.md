---
description: "Fase 3 SDD — implementar conforme o DEFINE/DESIGN + relatório de build"
argument-hint: "<caminho do DESIGN, ou do DEFINE quando não há DESIGN>"
---

# /build — Fase 3 (Build)

Implementar o que foi especificado e registrar o resultado.

## Antes de começar
- Leia `$ARGUMENTS`: o DESIGN e o DEFINE que ele referencia, ou só o DEFINE, quando a feature não pediu DESIGN.
  Apareceu no caminho uma decisão de arquitetura que nenhum dos dois fixa? Faça o `/spec` antes de continuar.
- Trabalhe em **branch de feature** (não na `main`), conforme o item *Branch* do `workflow-sdd.md`: trabalho seu ainda
  não juntado continua na mesma.

## Execução
1. Quebre o trabalho em tarefas verificáveis. Cada uma é um **tracer bullet**: caminho estreito e **completo**
   pelas camadas que a feature toca, e não uma camada por vez. Prefactor vem antes, em tarefa própria.
   **Exceção, *wide refactor*:** mudança mecânica que quebra os call-sites de uma vez pede
   **expand → migrate em lotes → contract**.
   - [`.claude/postures/orchestration.md`](../postures/orchestration.md), §*A forma da fatia*: leia para dividir os lotes.
2. Implemente seguindo a stack e as convenções de `project-context.md`.
3. Cubra cada **Acceptance Test** do DEFINE e **verifique** com os comandos da seção `## Verificação` do
   `project-context.md` (lint e teste); type-check entra além deles. Sem teste declarado lá, registre o comando
   que deduziu e ofereça gravá-lo. Não marque como pronto com teste falhando.
   **Um exemplo comum não prova o limite.** Regra com limite (valor, quantidade, prazo, hora, vigência) leva teste no
   valor exato e no vizinho que muda de lado: o aceito **e** o recusado, e nas duas pontas quando é faixa. Cada valor
   de tabela e cada recusa nova também leva um caso. Prefira teste parametrizado.
4. **Prove os testes que guardam o que é caro errar.** Suíte verde não prova cobertura. Para cada regra nova de
   valor, limite, permissão, dado gravado ou concorrência, o teste tem de reprovar quando a regra é desligada:
   - Teste que você viu reprovar antes de o código existir, **pela regra** e não por erro de import, já está provado.
   - Para os demais, liste os defeitos de uma vez (o Falsificador do AT; para regra nova que nenhum AT cobre, a
     condição invertida; para limite, a borda trocada, `<` por `<=`, que a condição invertida não testa) e faça tudo
     **num script só**, fora do repositório: ele aplica cada defeito, roda só os testes daquele trecho até o primeiro
     que reprovar, imprime **qual** foi, pelo nome, e restaura o arquivo
     pela **cópia** (`git checkout` leva junto o que não foi commitado).
   - Dê a cada defeito um limite de tempo curto, medido pela duração normal desses testes: defeito que trava o teste
     conta como reprovado, com o nome do teste que travou.
   - Nenhum reprovou? Rode a suíte inteira com o defeito. Se ela também passar, **conserte o teste antes de seguir**
     e repita **só** o defeito que faltava, não o lote. Confira a contagem: parametrização mal formada gera
     **zero** casos e passa verde.
   - Com tudo restaurado, rode a suíte inteira **uma vez**, no fim.

5. **Confira os combinados.** Passe `docs/combinados.md` linha a linha: a que alcança o que foi construído tem um
   teste, inclusive a que nenhum AT cobre; faltou, escreva o teste e corrija. No mesmo passe, olhe o contrário:
   comportamento novo no diff que nenhum AT, regra, combinado ou suposição pede sai do código ou vai para *Desvios e
   pendências*, com o motivo. Mudou código aqui, rode os testes de novo. Acrescente as *Assumptions* que valeram,
   marcadas `(suposição)`.

**AT do Eval Set** (saída de modelo): rode o eval com o N declarado e registre a taxa. Para prová-lo, degrade o
componente (o prompt do baseline, sem o validador de saída) e confirme que a métrica cai abaixo do limiar.

**Critério de julgamento humano**: não tem teste. Entregue o que o juiz precisa (a build exata, o roteiro) e
registre a linha como ⏳; o agente não preenche o veredito no lugar dele. Com qualquer ⏳ o Geral fica 🔄 e o
`/sdd-ship` reprova.

## Delegar trabalho mecânico a uma sessão headless (opt-in)

Diagnóstico de suíte, varredura de call-sites ou fix guiado por erro pode ir para outra sessão:
`"<prompt>" | claude -p --tools 'Bash,Read,Edit,Grep' --allowedTools 'Bash,Read,Edit,Grep'`. O **`--tools` restringe**;
o `--allowedTools`, sozinho, só pré-aprova. **Anuncie ao usuário** antes: ela consome tokens e edita arquivos.
Decisão, veredito e ação **outward** (`git push`, PR, release, deploy) ficam com você. Meta que pede várias
tentativas até o verde é do [`/iterate`](iterate.md).

## Saída
Escreva o relatório **uma vez, no fim**, em `.claude/sdd/reports/BUILD_REPORT_<FEATURE>.md`, pelo template
`.claude/sdd/templates/BUILD_REPORT_TEMPLATE.md`. Só entra o que o diff e a saída dos comandos não contam sozinhos.
Seção que não se aplica sai, menos `## Não exercitado`: o `sdd-lint` reprova quem a apaga ou a deixa com o
placeholder.

## Regras
- Resultado de teste é a saída real. Falhou, mostre a falha.
- Desvio do que foi especificado se registra, com o porquê.
- Commits seguem Conventional Commits. Na branch de trabalho, faça push sem perguntar, salvo se o
  `CLAUDE.md` global ou o do projeto pedir confirmação.

**Próximo passo (quando ✅):** `/sdd-ship <FEATURE>`
