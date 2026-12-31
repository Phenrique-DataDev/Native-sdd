# DEFINE: {Nome da Feature}

| Feature | Data | Status |
|---------|------|--------|
| <FEATURE> | {AAAA-MM-DD} | Rascunho / Precisa esclarecer / Pronto |

> Seção que não se aplica sai. As regras de cada uma estão no `/define`.

## Problema
{1–2 frases: quem sofre, qual o impacto e de onde se sabe. Quem pede para si já é a fonte; se ninguém relatou a dor, escreva `Dor suposta`.}

## Escopo
- **Entra:** {o que a feature entrega; marque com SHOULD ou COULD só o que pode ser cortado}
- **Out of Scope:** {o que NÃO faremos agora, com a frase ou o arquivo que sustenta}

## Constraints
- {restrição técnica, prazo ou regra do projeto que o código tem de respeitar}

## Acceptance Tests

> **Falsificador** = a condição concreta que faz o AT reprovar. O `/build` parte dele para provar o teste. AT de
> saída de modelo reprova pelo limiar do `## Eval Set`; critério que só uma pessoa julga vai para o
> `## Julgamento humano`.

| ID | Given | When | Then | Falsificador: reprova se… |
|----|-------|------|------|---------------------------|
| AT-001 | {estado} | {ação} | {resultado esperado, com número quando há medida} | {condição desligada} |

## Eval Set (só se `Componente LLM` = sim, senão apague a seção)

| Campo | Valor |
|-------|-------|
| **Casos** | {caminho do dataset versionado} · N = {nº de casos} |
| **Métrica e limiar** | {ex.: acurácia ≥ 0,9 · JSON válido em 100%} |
| **Baseline** | {o degrau mais simples e a métrica dele} |
| **Juiz** | {determinístico (match, schema, execução) > rubrica > LLM-judge de outro modelo} |
| **Como roda** | {comando · modelo e versão · temperatura/seed, se o provedor deixar · custo por rodada} |

## Julgamento humano (só se algum critério só uma pessoa julga, senão apague a seção)

> A linha fica ⏳ no BUILD_REPORT até o juiz responder.

| ID | Critério | Por que não vira métrica | Juiz | Como | Aprovado se… |
|----|----------|--------------------------|------|------|--------------|
| JH-001 | {ex.: o pulo "responde" ao controle} | {o que já virou AT e o que sobra} | {papel, nº de pessoas} | {ex.: playtest de 10 min com roteiro, na build X} | {ex.: 4 de 5 jogadores dizem que sim sem ajuda} |

## Contexto técnico

| Aspecto | Valor |
|---------|-------|
| **Localização do código** | {src/ \| scripts/ \| models/ \| …} |
| **O que já existe** | {o que hoje resolve parte disto e por que não basta \| nada, e onde procurou} |
| **Quem já usa o dado** | {relatório, total, exportação, junção, cancelamento… e o que muda em cada um \| nenhum} |
| **Domínios de KB** | {ex.: sql, python, dbt \| nenhum} |
| **Componente LLM** | {não \| sim: o que o modelo decide} |
| **Dado pessoal** | {não \| sim: quais, para que serve, por quanto tempo fica, como se apaga} |
| **Decisão de arquitetura** | {não: vai direto ao `/build` \| sim: qual, e segue para o `/spec`} |

## Assumptions

| ID | Premissa | Se errada, o que muda |
|----|----------|-----------------------|
| A-001 | {…} | {…} |
