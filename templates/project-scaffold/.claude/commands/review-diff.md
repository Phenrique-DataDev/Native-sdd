---
description: "Revisar um PR ou o diff atual em busca de bugs e melhorias"
argument-hint: "[número do PR ou vazio p/ diff local]"
---

# /review-diff — Revisão de código

Revisar `$ARGUMENTS` (um PR) ou, se vazio, o **diff atual** da branch contra a base.

**`/review-diff` × `/code-review` (nativo):** o nativo revisa um diff qualquer. Este carrega o que
só o projeto sabe: o `## Não exercitado` do BUILD_REPORT, o `review-repertoire.md` e o DEFINE/DESIGN
da feature. Feature do ciclo SDD → este; diff avulso, fora do ciclo → o nativo basta.

## Processo
1. Obtenha o diff: `git diff --merge-base <base>` (local: commits da branch e o que está pendente; arquivo
   novo sem `git add` só aparece no `git status`) ou o do PR, pela CLI do host: `gh pr diff <n>` (GitHub),
   `glab mr diff <n>` (GitLab). Sem CLI: `git fetch` e `git diff origin/<base>...origin/<branch>`.
2. Leia `project-context.md` e os arquivos tocados para ter contexto.
3. **Se existir `BUILD_REPORT` da feature em `.claude/sdd/reports/`, leia a seção
   `## Não exercitado` (ou `## Not exercised`, se o projeto escreve em inglês — o `sdd-lint`
   aceita as duas) ANTES de escolher onde olhar — e comece por ali.** É o mapa de cobertura
   que o executor declarou: o que o código aceita e ele não rodou. Medido quatro vezes nas
   rodadas 5 e 6 do baseline: **todos** os defeitos que a revisão comprou estavam numa superfície
   declarada ali. Uma seção dizendo "Nenhuma" é uma afirmação forte — trate-a como hipótese a
   derrubar, não como dispensa.
4. **Carregue `.claude/checklists/review-repertoire.md` e responda item por item, com execução** —
   pelos IDs, `[ok]` / `[FALHA]` / `[n/v]`, cada `[FALHA]` com reprodução.
   Este command revisa **sem subagente**, então a instrução que o `code-reviewer` carrega no
   contrato dele **não te alcança**: ela precisa estar aqui. O repertório é o repositório de
   pontos cegos medidos — na rodada 2 do baseline um defeito passou por **três topologias** e
   foi ele que o pegou.
5. Avalie, em ordem de prioridade:
   - **Correção** — bugs, edge cases, erros de lógica, concorrência, dados.
   - **Segurança** — input não validado, segredos, injeção.
   - **Aderência** — bate com o DESIGN/DEFINE e as convenções do projeto?
   - **Simplicidade/reuso** — duplicação, código morto, complexidade desnecessária.
   - **Testes** — cobrem os Acceptance Tests? Faltou caso?
6. Verifique afirmações rodando lint/testes quando fizer sentido.

## Saída
Liste achados por severidade (🔴 bloqueante / 🟡 sugerido / 🟢 nit), cada um com
arquivo:linha e a correção proposta. Seja específico e acionável; sem elogios vazios.

## Racionalizações comuns

| Desculpa | Realidade |
|----------|-----------|
| "O código parece certo, aprovo sem rodar nada" | "Parece" não é prova. Rode lint/testes quando a afirmação for verificável. |
| "Achei um bug mas é pequeno, deixo passar" | Severidade ≠ existência. Marque (🟢 nit / 🟡 sugerido / 🔴 bloqueante) e deixe o autor decidir. |
| "Elogio o PR pra não travar o merge" | Elogio vazio não é revisão. Achado acionável com arquivo:linha é. |
| "O BUILD_REPORT diz que não exercitou X, então X está fora do escopo da revisão" | Ao contrário: é exatamente onde a revisão compra defeito. O mapa dirige, não isenta. |

## O que NÃO fazer

- Aprovar afirmando que testes passam sem ter rodado.
- Omitir um achado por ser "pequeno" — registre com a severidade certa.
- Devolver elogio genérico no lugar de achado acionável.
