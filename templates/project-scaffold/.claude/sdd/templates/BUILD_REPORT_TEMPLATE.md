# BUILD REPORT: {Nome da Feature}

| Feature | Data | Branch | Especificação |
|---------|------|--------|---------------|
| <FEATURE> | {AAAA-MM-DD} | {feat/...} | [DEFINE_<FEATURE>.md](../features/DEFINE_<FEATURE>.md) {e o DESIGN, se houver} |

## Resumo
{o que foi construído, em 2–3 frases}

## Verificação (saídas reais)

| Comando | Saída |
|---------|-------|
| `{lint}` | {última linha real, ex.: `All checks passed!`} |
| `{teste}` | {ex.: `42 passed in 1.3s`} |

## Verificação dos Acceptance Tests

> **Defeito reintroduzido** = o que foi desligado para ver o teste reprovar. Obrigatório em regra de valor, limite,
> permissão, dado gravado ou concorrência; nas outras, `—`. Regra nova sem AT ganha linha própria.

| ID | Resultado | Teste ou evidência | Defeito reintroduzido |
|----|-----------|--------------------|-----------------------|
| AT-001 | ✅/❌ | `{nome exato do teste}` | {condição desligada, e o teste reprovou · visto reprovar antes do código · —} |
| JH-001 | ⏳/✅/❌ | {só se o DEFINE tem `## Julgamento humano`: juiz, data e o que respondeu} | — |

## Não exercitado (mapa de cobertura, obrigatória)

> O que o código **aceita** e você **não executou**: entrada, formato, encoding, ambiente, caminho de erro. É de
> onde a revisão parte. Nada ficou de fora? Troque a tabela por `Nenhuma — {o que sustenta}`.

| Superfície não exercitada | Por que ficou de fora |
|---|---|
| {ex.: delimitador diferente de vírgula; arquivo em UTF-16; flag desconhecida} | {sem carga; fora dos AT; ambiente indisponível} |

## Revisão de repertório (só se houve revisor fresh-context, senão apague)

> A resposta do revisor **como ela veio**, com os IDs de
> [`../../checklists/review-repertoire.md`](../../checklists/review-repertoire.md). Só daqui sai a
> contagem *item → achado* que aposenta item do checklist. Achado fora dele é candidato a item novo.

```text
[ok]    IO-01  {item}  -> {evidência da execução}
[FALHA] CT-02  {item}  -> {modo de falha + repro}
[n/v]   EC-03  {item}  -> {razão de uma linha}
```

## Desvios e pendências
{o que mudou em relação ao especificado e por quê; o que ficou no código sem ninguém ter pedido; o que ficou bloqueado — ou apague}

## Status final

**Geral:** {✅ COMPLETE / 🔄 IN PROGRESS / ❌ BLOCKED}
