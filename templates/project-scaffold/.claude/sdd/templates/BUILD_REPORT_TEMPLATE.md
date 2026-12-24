# BUILD REPORT: {Nome da Feature}

> Relatório da implementação conforme o DESIGN.

## Metadados

| Atributo | Valor |
|----------|-------|
| **Feature** | <FEATURE> |
| **Data** | {AAAA-MM-DD} |
| **DESIGN** | [DESIGN_<FEATURE>.md](../features/DESIGN_<FEATURE>.md) |
| **Branch** | {feat/...} |

---

## Resumo
{o que foi construído, em 2–3 frases}

## Arquivos criados/alterados

| Arquivo | Mudança | Notas |
|---------|---------|-------|
| {caminho} | criado/alterado | {…} |

## Verificação (saídas reais)

### Lint
```
{saída do linter da stack — ex.: ruff, eslint}
```
### Type-check
```
{saída — ex.: mypy, tsc}
```
### Testes
```
{saída — ex.: pytest, vitest: N passed / N failed}
```

## Verificação dos Acceptance Tests

| ID | Resultado | Evidência |
|----|-----------|-----------|
| AT-001 | ✅/❌ | {teste/log que prova} |
| AT-002 | ✅/❌ | {…} |
| JH-001 | ⏳/✅/❌ | {só se o DEFINE tem `## Julgamento humano`: juiz, data e o que ele respondeu — ⏳ até lá} |

## Não exercitado (mapa de cobertura, obrigatória)

> O que o código **aceita** e você **não executou**: entrada, formato, encoding, ambiente, caminho
> de erro. É o mapa de onde a revisão parte.

| Superfície não exercitada | Por que ficou de fora |
|---|---|
| {ex.: delimitador diferente de vírgula; arquivo em UTF-16; flag desconhecida} | {sem carga; fora dos AT; ambiente indisponível} |

> **Nada ficou de fora?** Troque a tabela por `Nenhuma — {o que sustenta}`: afirma que toda entrada
> aceita foi executada. O `sdd-lint` reprova a seção ausente ou só com o placeholder.

## Verificação por mutação (obrigatória quando há comportamento executável)

> Para cada comportamento novo: desligue o fix, mostre **qual** teste reprova (o nome, não "a suíte
> falhou"), restaure. Teste que passa com o defeito reintroduzido não cobre nada.

| Comportamento | Como o defeito foi reintroduzido | Teste que reprovou | Restaurado |
|---|---|---|---|
| {o que o fix garante} | {a linha/condição desligada} | `{nome exato do teste}` | ✅ |

**Suíte após restaurar:** {N passed / 0 failed}

> **Sem comportamento executável?** (só redação, doc, template) Escreva **"N/A — mudança sem
> comportamento executável"** e o que a torna verificável (ex.: revisão humana). Não apague a seção:
> ausente lê como "não foi feito". Se um teste ou lint **lê** esse texto, o N/A não vale: apague a
> linha guardada e mostre qual teste reprova.

## Revisão de repertório (quando houve revisor fresh-context)

> Cole a resposta do revisor **como ela veio**, com os IDs de
> [`../../checklists/review-repertoire.md`](../../checklists/review-repertoire.md). Só daqui sai a
> contagem *item → achado* que aposenta item do checklist.

```text
[ok]    IO-01  {item}  -> {evidência da execução}
[FALHA] CT-02  {item}  -> {modo de falha + repro}
[n/v]   EC-03  {item}  -> {razão de uma linha}
```

**Achados fora do checklist** (`[FALHA] —`): {liste, ou "Nenhum"} — cada um é candidato a **virar
item novo** no checklist do projeto.

> **Sem revisor nesta feature?** (regime `solo`) Escreva **"N/A — regime `solo`, sem revisor"**; não
> apague a seção.

## Desvios do design
{o que mudou em relação ao DESIGN e por quê — ou "Nenhum"}

## Issues e blockers
{problemas encontrados; bloqueios pendentes — ou "Nenhum"}

## Status final

**Geral:** {✅ COMPLETE / 🔄 IN PROGRESS / ❌ BLOCKED}

---

**Próximo passo (quando ✅):** `/sdd-ship <FEATURE>`. Com AT ou JH em ⏳ não é ✅: o gate reprova.
