# DESIGN: {Nome da Feature}

| Feature | Data | DEFINE |
|---------|------|--------|
| <FEATURE> | {AAAA-MM-DD} | [DEFINE_<FEATURE>.md](./DEFINE_<FEATURE>.md) |

> Seção que não se aplica sai.

## Decisões

| Decisão | Alternativa descartada | Por quê |
|---------|------------------------|---------|
| {ex.: gravar em SQLite} | {ex.: arquivo JSON com trava} | {ex.: duas pessoas gravam ao mesmo tempo} |

## Arquitetura e componentes
{como o dado percorre o sistema, em passos curtos. Diagrama Mermaid só com mais de dois componentes trocando dados}

| Componente | Responsabilidade | Onde mora |
|------------|------------------|-----------|
| {A} | {o que faz} | {arquivo ou pasta} |

## Integration Points
{contratos de entrada e saída com API, banco, fila e com o que já usa o dado}

## Componente LLM

> Só se o DEFINE diz `Componente LLM` = sim, senão apague a seção. Antes de preencher, leia
> `.claude/postures/llm-systems.md`.

**Padrão escolhido:** {chamada única · chain · routing · parallel · evaluator-optimizer · agente ·
multiagente} — **degrau mais simples rejeitado:** {qual, e o número do Eval Set que o reprovou}

**(a) Fronteira código × modelo**

| Passo | Quem decide | Contrato de saída | Portão |
|-------|-------------|-------------------|--------|
| {ex.: classificar o ticket} | modelo | {JSON `{categoria, confiança}`} | {validador de schema → retry 1× com o erro → fallback `triagem-manual`} |
| {ex.: gravar a categoria} | código | {linha na tabela} | {—} |

**(b) Tools expostas ao modelo** (apague se não houver)

| Tool | Schema de entrada | Efeito colateral | Portão | Saída inválida |
|------|-------------------|------------------|--------|----------------|
| {nome} | {campos e tipos, neutro de provedor} | {nenhum · reversível · irreversível} | {auto · confirma · humano} | {o que o código faz} |

**(c) Limites**

| Limite | Valor |
|--------|-------|
| Passos máximos / timeout | {…} |
| Detecção de "parado" | {ex.: mesma tool com os mesmos args 2× seguidas} |
| Backoff no erro do provedor | {…} |
| Modelo pinado · prompt versionado | {id exato do modelo · caminho do prompt no repositório} |

Retrieval, memória e estado: ver a postura; registre aqui só a decisão (ex.: "pedaços de N tokens,
recall medido no Eval Set").

## Testing Strategy
{o que o AT não diz sozinho: nível do teste, dublê, dado de teste}

## Error Handling
{falhas esperadas, retries, fallback, mensagens}

## Security
{validação de input, segredos, autenticação/autorização, dados sensíveis}
{com componente LLM: saída do modelo, documento recuperado e resultado de tool são input não
confiável — diga onde cada um é validado antes do sink}

## Observability
{logs, métricas, traços: o que medir e como verificar em produção}
{com componente LLM: trace das tool calls e decisões do modelo, tokens e latência por chamada}

## Conhecimento da KB consultado
{`id` de cada entrada usada e o que ela ancorou; sem entrada, apague a seção}

## Localização e infra
- **Mudanças de infra/IaC:** {recursos novos ou alterados}
- **Volta atrás:** {só com migração de dados, contrato público ou deploy, senão apague a linha: como desfazer, até quando dá e o que se perde}
