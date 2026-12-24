---
description: "Fase 3 SDD — implementar conforme o design + relatório de build"
argument-hint: "<caminho do DESIGN>"
---

# /build — Fase 3 (Build)

Implementar o que o DESIGN especifica e registrar o resultado.

## Antes de começar
- Leia o DESIGN em `$ARGUMENTS` e o DEFINE referenciado.
- Leia o template `.claude/sdd/templates/BUILD_REPORT_TEMPLATE.md`. A seção `## Não exercitado`
  dele é **obrigatória** e o `sdd-lint` reprova a ausência (`build-report-sem-mapa`) e o placeholder
  por preencher (`build-report-mapa-vazio`) — ver "Saída" abaixo.
- Trabalhe em **branch de feature** (não na `main`).

## Execução
1. Quebre o DESIGN em tarefas pequenas e verificáveis (use a lista de tarefas). **A forma importa:**
   cada tarefa é um **tracer bullet** — caminho estreito e **completo** pelas camadas que a feature
   toca, verificável sozinha —, não uma fatia horizontal (*"primeiro todos os schemas"*), que só é
   verificável quando a última camada fecha. Prefactor que torna a mudança fácil é tarefa própria, e
   vem antes. **Exceção — *wide refactor*:** se a mudança é mecânica e o blast-radius quebra os
   call-sites de uma vez, nenhuma fatia vertical fecha verde; use **expand → migrate em lotes →
   contract** e leia a §*A forma da fatia* de `.claude/postures/orchestration.md` antes de sequenciar.
2. Implemente seguindo a stack e convenções de `project-context.md`.
3. **Verifique de verdade** a cada parte, com os comandos da seção `## Verificação` do
   `project-context.md` (lint e teste); type-check e teste específico da tarefa entram além deles,
   não no lugar. Sem teste declarado lá, registre no BUILD_REPORT o comando que deduziu e ofereça
   gravá-lo.
   Não marque como pronto com testes falhando.
4. Cubra os **Acceptance Tests** do DEFINE.
5. **Prove o teste por mutação** — a suíte verde não prova cobertura, só ausência de falha:
   1. **Desligue o fix** (reintroduza o defeito: reverta a linha, inverta a condição, remova a chamada).
   2. **Rode a suíte e anote qual teste reprova — pelo nome.** Nenhum reprovou? O teste não cobre o
      comportamento: **conserte o teste antes de seguir**, não o registre como coberto. Confira também
      a contagem: parametrização mal formada gera **zero** casos e passa verde.
   3. **Restaure o fix** e confirme a suíte verde de novo.
   4. Registre as três coisas na seção **Verificação por mutação** do BUILD_REPORT.

   Reverta a mutação com **cópia do arquivo**, nunca com `git checkout` — o checkout leva junto
   qualquer trabalho não commitado.

   **AT do Eval Set** (saída de modelo, ver o DEFINE): rode o eval com o N declarado e registre a
   taxa. A mutação vale para ele também: degrade o componente (troque o prompt pelo baseline,
   tire o exemplo, desligue o validador de saída) e confirme que a métrica cai abaixo do limiar.
   No lugar do nome do teste, anote a métrica antes e depois.

   **Critério de julgamento humano** (`## Julgamento humano` do DEFINE): não tem teste nem
   mutação. Entregue o que o juiz precisa (a build exata, o roteiro) e registre a linha como ⏳ no
   BUILD_REPORT. Com qualquer ⏳ na tabela (juiz que não respondeu, AT que exige o que esta máquina
   não tem), o Geral fica 🔄 e o `/sdd-ship` reprova. Quem julgou, quando e o resultado entram ali
   quando o juiz responder; o agente não preenche o veredito no lugar dele.

## Delegar trabalho mecânico a uma sessão headless (`claude -p`) — opt-in

Trabalho **mecânico e conferível por máquina** (diagnosticar suíte que reprovou por ambiente, varrer
call-sites, fix guiado por erro) pode ir para uma sessão headless e poupar o contexto do DESIGN:

```bash
"<prompt do diagnóstico>" | claude -p --tools 'Bash,Read,Edit,Grep' --allowedTools 'Bash,Read,Edit,Grep'
```

- **`--tools` restringe**: a tool fora da lista não existe na sessão. **`--allowedTools` só pré-aprova**
  e, sozinha, não restringe nada. Dê só o que a tarefa exige; o `Bash` ainda escreve arquivo.
- **Anuncie ao usuário antes**: consome tokens numa sessão que ninguém vê, e ela **edita arquivos**.
- **Só trabalho local, reversível e verificável.** Decisão que o DESIGN não fixou, veredito de
  julgamento, a mutação do passo 5 e ação **outward** (`git push`, PR, release, deploy) ficam com você.
- Registre no BUILD_REPORT o que foi delegado e a **saída real**, nunca "o agente disse que passou".

Meta que pede várias tentativas até o verde é do [`/iterate`](iterate.md), em sandbox.

## Saída
Gere `.claude/sdd/reports/BUILD_REPORT_<FEATURE>.md` com:
- Resumo, arquivos criados/alterados
- Resultados de verificação (lint / type-check / testes — saídas reais)
- Desvios do design e o porquê, issues e blockers
- Verificação dos Acceptance Tests
- **Não exercitado** (mapa de cobertura) — o que o código aceita e você não rodou, ou
  `Nenhuma — <o que sustenta>`. **Obrigatória**, com backstop no `sdd-lint`
  (`build-report-sem-mapa` / `build-report-mapa-vazio`) — é dela que a revisão parte
- **Verificação por mutação** (qual defeito foi reintroduzido, qual teste reprovou, suíte restaurada)
  — ou `N/A` **declarado**, quando a mudança não tem comportamento executável
- Status final: ✅ COMPLETE / 🔄 IN PROGRESS / ❌ BLOCKED

## Regras
- Relate falhas honestamente (mostre a saída). Não fabrique resultados de teste.
- **Teste que passa com o defeito reintroduzido não conta** — é decoração, não cobertura.
- Commits seguem Conventional Commits. Na branch de trabalho, faça push sem perguntar, salvo se o
  `CLAUDE.md` global ou o do projeto pedir confirmação.

## O que NÃO fazer

- Marcar ✅ com lint/teste falhando ou sem rodar.
- Fabricar resultado de teste — mostre a saída real.
- Implementar fora do DESIGN sem registrar o desvio + porquê.
- Declarar um comportamento coberto **sem** ter visto um teste reprovar com o defeito reintroduzido.
- Disparar `claude -p` **sem** `--tools` (o `--allowedTools` sozinho não restringe), ou delegar a ela
  decisão de design/ação outward.
- Deixar a seção **Verificação por mutação** em branco ou apagá-la — se não se aplica, escreva o
  `N/A` e o porquê. Seção ausente lê como "não foi feito", e é indistinguível disso.

**Próximo passo (quando ✅):** `/sdd-ship <FEATURE>`
