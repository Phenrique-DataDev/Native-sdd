# Repositórios complementares — disciplina completa (sob demanda)

> **Carregada sob demanda**, não always-on. A rule [`../rules/complementary-repos.md`](../rules/complementary-repos.md)
> guarda o **predicado** (o registro existe?) e manda ler este arquivo antes de consultar um repo
> complementar. Custo numa sessão que não consulta nenhum: **0 token**.

## Princípio

Cada projeto reinventa convenções/soluções que já existem noutro repositório do mesmo usuário. O
registro dá ao agente um jeito de **consultar** esse conhecimento sem misturar histórico/conteúdo
entre repos nem vendorizar código de lá pra cá — o valor é a **referência**, não a importação.

## Quando aplicar (opt-in)

Consulte o registro quando a tarefa atual tiver um sinal como:

| Sinal | Exemplo |
|-------|---------|
| Pedido para seguir um padrão "como no outro projeto" | "faz igual o `design-system` faz nos componentes" |
| Convenção que provavelmente já foi resolvida alhures | versionamento de API, estrutura de módulo, nomeação |
| O próprio registro tem uma entrada com `Reason` que bate com a tarefa | entrada diz "convenções de UI já validadas" e a tarefa é criar um componente |

**Não** consulte por hábito em toda tarefa — se nenhuma entrada do registro é claramente
relevante, ignore o registro e siga o trabalho normal. Postura opt-in, não always-on.

## O ciclo CONSULTAR → RESOLVER → LER → ADAPTAR

| Passo | O que acontece |
|-------|-----------------|
| **CONSULTAR** | Verifique se alguma entrada do registro é relevante para a tarefa atual (pelo `Reason`). |
| **RESOLVER** | `Path` local existente → use direto. Só `Url` → pode exigir clone lazy (cache em `.claude/.cache/complementary-repos/`, gitignored) na primeira consulta — ver `tools/complementary-repos.ps1` (`Resolve-ComplementaryRepoLocation`). |
| **LER** | Leitura **sempre read-only** — nunca edite/escreva nada dentro do repo complementar (path local ou cache). |
| **ADAPTAR** | Reimplemente o padrão encontrado no contexto do **projeto atual**, adaptado às convenções locais — **cite a origem** (nome do repo complementar + caminho) no código/commit, para rastreabilidade. |

## Boundary read-only (nunca escrever no repo complementar)

- **Nunca** editar, criar ou apagar arquivo dentro de um `Path` registrado ou do cache de clone.
- O hook `complementary-repo-guard` (`PreToolUse`, matcher `Write|Edit|Bash|PowerShell`) pede
  confirmação (`ask`, nunca bloqueia sozinho) se um `Write`/`Edit` mirar um caminho protegido, ou
  se um comando de shell escrever ali: redirecionamento (`>`/`>>`), `tee`/`cp`/`mv`/`rm`/`touch`/`mkdir`
  e os cmdlets equivalentes, `sed -i`/`perl -i` e git que muda o repositório (também via `cd`,
  `git -C` ou `bash -c`). Ler passa, e texto entre aspas ou em heredoc não conta como comando. É o backstop determinístico, não a única defesa: escrita por script
  (`python -c`, `node -e`) ou com caminho em variável não é vista, e a disciplina desta regra cobre
  esse caso.
- Se identificar algo que "deveria mudar" no repo complementar, **não mexa por aqui** — no
  máximo sugira ao usuário abrir essa mudança diretamente naquele projeto.

## Nunca vendorizar (só referência/padrão)

Adaptar **não** é copiar. Nunca copie um arquivo/módulo inteiro do repo complementar esperando que
funcione como está — reimplemente adaptado ao contexto local (convenções, stack, dependências já
existentes aqui). Mesma disciplina do caso `md-fetch` (preferir versão nativa adaptada a vendorizar
um binário/skill externo).

## Red flags

| Red flag | O que indica |
|----------|---------------|
| Consultou o registro numa tarefa sem nenhum sinal de relevância | Postura devia ficar em silêncio — não é always-on |
| Copiou um arquivo inteiro do repo complementar sem adaptar | Vendorização — viola a disciplina desta regra |
| Não citou de onde veio o padrão adaptado | Perde a rastreabilidade — sempre cite repo + caminho |
| Editou um arquivo dentro do `Path`/cache de um repo complementar | Violou o boundary read-only — o hook deveria ter pedido confirmação; não force um `Bash` bruto pra contornar |

## O que NÃO fazer

- **Não** crie o registro sozinho — ele só existe se o usuário rodou `/complementary-repos add`.
- **Não** consulte um repo complementar em toda tarefa — é opt-in, sob sinal de relevância real.
- **Não** escreva nada dentro de um `Path` registrado ou do cache de clone — read-only sempre.
- **Não** copie arquivo/módulo inteiro — sempre reimplemente adaptado, citando a origem.
- **Não** tente contornar o hook `complementary-repo-guard` (script, variável no caminho) — a
  intenção da regra é não escrever ali, o mecanismo de contorno existir não muda a intenção.
- **Não** construa indexação prévia/motor de sincronização — leitura é sempre sob demanda nesta
  versão (ver `DESIGN_REPOS_COMPLEMENTARES.md`, Abordagem B cortada por YAGNI).
