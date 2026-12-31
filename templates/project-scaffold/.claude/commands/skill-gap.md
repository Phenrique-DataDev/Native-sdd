---
description: "Fechar lacunas de skill — detecta capacidades pressupostas pelas ondas e gera a skill faltante"
---

# /skill-gap — fechar lacunas de skill (skill-gap killer)

Detecta as **capacidades** (skills) que as ondas do `/train-kb` **pressupõem** mas o ambiente
**não tem**, e **gera a skill faltante**: cruza o campo `skills_needed:` das ondas com o
inventário do `/update-skills` (I1), propõe os gaps e — sob confirmação — grava o **esqueleto**
da skill em `.claude/skills/`, que o LLM então **preenche**.

> Feature **I2** (EPIC I — skills). Depende do **I1** (inventário) e do **G3** (ondas). O
> `/skill-gap` só cuida do **gap-específico** (detectar + gerar esqueleto). É **referenciado** pelo
> `/train-kb` quando uma onda traz `skills_needed`, mas também roda avulso.

---

## Uso

```text
/skill-gap              # detectar gaps → gerar esqueletos (confirmação) → preencher conteúdo
/skill-gap --plan-only  # só o relatório de gaps (declarados + sugeridos), read-only
```

---

## Passo 1 — Detectar (read-only)

Carregue as funções e cruze as ondas com o inventário de skills:

```text
# resolva $toolsRoot pela cascata (rules/tooling.md): relativo → $env:SDD_WORKFLOW_HOME → degradação
. "$toolsRoot/skill-gap.ps1"     # (já dot-source o update-skills.ps1 do I1 via $PSScriptRoot)
$gaps = Get-SkillGap -WavesRoot ".claude/kb/_waves" `
                     -GlobalRoot "$HOME/.claude/skills" -ProjectRoot ".claude/skills"
```

- `Get-DeclaredSkills` lê o `skills_needed:` das ondas (`_waves/*.yaml`); `Get-SkillGap` marca cada
  skill declarada como **`missing`** (ausente do inventário → gerar) ou **`exists`** (já instalada).
- Além das declaradas, **sugira** (LLM) capacidades faltantes lendo o `project-context.md` e as
  ondas — apresente-as como `suggested` (revisar). Para não estreitar a busca, use as **9 categorias
  recorrentes** observadas em skills reais como checklist de amplitude (Anthropic, *"How we use
  Skills"*, 2026-06) — nem todo projeto precisa das 9, é ponto de partida, não requisito:

  | Categoria | Pergunta que provoca a sugestão |
  |-----------|----------------------------------|
  | Referência de lib/API | tem lib interna/externa com uso não-óbvio que se repete? |
  | Verificação de produto | como confirmar que o código funciona (não só compila)? |
  | Fetch/análise de dados | há stack de dados/monitoramento com credencial/consulta recorrente? |
  | Automação de processo | algum workflow manual se repete em vários turnos? |
  | Scaffolding de código | boilerplate com requisito além do puramente sintático? |
  | Qualidade/review | padrão interno de revisão que vale automatizar? |
  | CI/CD e deploy | fetch/push/deploy/rollback com passos fixos? |
  | Runbook | sintoma → investigação estruturada entre ferramentas? |
  | Operação de infra | manutenção rotineira com guarda contra ação destrutiva? |
- As funções são **read-only**.

Se `--plan-only`, **pare aqui** (mostre o relatório).

---

## Passo 2 — Gerar esqueleto

Para cada gap **`missing`** (declarado ou sugerido aceito):

1. **Declaradas** nas ondas: gere sem perguntar, o pedido já está no `.yaml`. **Sugeridas** por você:
   pergunte uma vez, em lote (`AskUserQuestion`: todas · escolher quais · nenhuma).
2. Para cada skill, gere o esqueleto e grave em `.claude/skills/<name>/SKILL.md`:
   ```text
   $md = Format-SkillScaffold -Name $g.Skill -Description $g.Capability -Capability $g.Capability
   # gravar só se .claude/skills/<name>/SKILL.md NÃO existir (não sobrescreve)
   ```
3. **Nunca** sobrescreva uma skill existente — se já houver, **pule** e avise (atualizar é o
   `/update-skills`, I1). Gaps `exists` ficam fora da geração.

---

## Passo 3 — Preencher o conteúdo (padrão avançado, sempre)

Para cada skill recém-criada, **autore** (LLM) as seções `TODO` (Quando usar · Passos · Casos reais ·
Regras críticas · Gotchas · Referências · Se crescer) a partir da capacidade e do contexto do
projeto. Mantenha `status: scaffolded` até revisão humana — o conteúdo gerado é **proposta**, não
verdade final.

**Pesquise antes de escrever — nunca da memória.** `Casos reais`, `Regras críticas` e `Gotchas`
exigem fonte real: `WebSearch`/`WebFetch` para prática de mercado, `context7` quando a skill envolve
lib/framework/CLI **versionável** (mesma disciplina de [`docs-first.md`](../rules/docs-first.md)).
Toda afirmação nessas três seções precisa aparecer em `## Referências` (título + URL) — sem fonte
citável, não escreva a afirmação como se fosse regra.

**Ao preencher:**

- `description` é gatilho para o **modelo**: use as palavras do pedido real (verbo, sintoma, ferramenta).
- Documente só o que o modelo **não** saberia sozinho. **Gotchas** é a seção mais valiosa: comece pelo caso que
  motivou a skill e nunca a deixe vazia.
- **Casos reais**: 2 ou 3 cenários com fonte, no formato sintoma → causa → antídoto.
- Dê contexto e snippet pronto, não um roteiro rígido: a adaptação é de quem usa.
- Alvo de **~100 linhas**; passou disso, mova detalhe para `assets/`, `scripts/` ou `references/`.

**Garanta que ela seja acionada.** Só pela `description`, o modelo aciona uma skill interna em ~3–10% dos casos
em que deveria (medido). O que funciona: o `/nome` digitado, o campo `skills:` de um subagente (injeta o conteúdo
no startup) e um command que a chama por predicado. `disable-model-invocation: true` fecha os dois últimos.
`skills:` vale só para skill interna; a opcional, de marketplace, vai em `skills_used:`.

A skill gerada nasce como **`custom`** para o `/update-skills` (sem contraparte no baseline) → é
**preservada** na próxima higiene.

---

## Passo 4 — Ressincronizar os artefatos derivados (fechar o ciclo na criação)

Se ≥1 skill foi criada, **normalize e ressincronize** o mapa + índice-KB na hora. Use o **driver one-shot** (feature `auto-resync`), determinístico e idempotente:

```text
# resolva $toolsRoot pela cascata (rules/tooling.md): relativo → $env:SDD_WORKFLOW_HOME → degradação
. "$toolsRoot/resync.ps1" ; Invoke-Resync -ClaudeDir .claude -Write
```

`Invoke-Resync -Write` regenera `AGENT_MAP.md` e `.claude/kb/_index.yaml`
(escreve só o que mudou) — fonte única, a mesma do `/sync-context`. Sem o `$toolsRoot` (degradação),
rode `/sync-context` ao final. **Sem backstop automático:** o `resync-lint` (staleness-lint) não
roda no `check.ps1`/CI — rodar `/sync-context` após curar é
responsabilidade de quem cura, não uma rede de segurança do CI.

---

## Regras

- **Detecção read-only:** `Get-DeclaredSkills`/`Get-SkillGap` nunca escrevem.
- **Não sobrescrever:** skill já existente → pular (não regerar); `exists` fora do plano.
- **Sugestão sob confirmação:** skill que as ondas não declaram só entra se o usuário aceitar.
- **Escopo projeto:** a skill gerada vai para `.claude/skills/` (gap é do domínio).
- **Conteúdo do LLM é proposta:** `status: scaffolded` sinaliza revisar.
- **`--plan-only` é read-only:** só o relatório, sem gerar nada.
- **Duas rotas de distribuição, não confundir:** `/skill-gap` cobre a rota **repo-based**
  (`.claude/skills/`, gap específico do domínio deste projeto); a rota **repertório curado**
  (skills/plugins de terceiros validados) é o [`/supplements`](supplements.md) — opt-in,
  user-scoped. Gap do domínio → `/skill-gap`; capacidade genérica já validada → `/supplements`.
