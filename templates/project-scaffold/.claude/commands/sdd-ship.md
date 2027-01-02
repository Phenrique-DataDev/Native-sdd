---
description: "Fase 4 SDD — encerrar feature, arquivar e registrar lições"
argument-hint: "<FEATURE>"
---

# /sdd-ship — Fase 4 (Ship)

Fechar a feature `$ARGUMENTS`: conferir, arquivar e registrar o que se aprendeu.

## Pré-condição — o gate roda, ninguém afirma
Antes de qualquer arquivo, resolva `$toolsRoot` pela cascata de [`rules/tooling.md`](../rules/tooling.md)
e rode o gate:

```powershell
. "$toolsRoot/ship-gate.ps1"
$gate = Test-ShipReady -Root . -Feature '<FEATURE>'   # Ready · Failures · Warnings · Verifier
```

Ele confere que todo `BUILD_REPORT` da feature em `reports/` está **✅ COMPLETE**, sem AT nem JH em
⏳, com o `## Não exercitado` preenchido, e **roda agora** os comandos da seção `## Verificação` do
`project-context.md`.

- **`Ready` falso → pare.** Mostre cada item de `Failures`. Falha de verificação já traz o critério,
  o comando em texto puro, o exit e o fim da saída: não rode de novo para ver. Volte ao `/build`. Não
  escreva o SHIPPED.
- **`Warnings`** (ex.: nenhum teste declarado em `## Verificação`) → diga ao usuário o que não
  rodou e siga só com o "sim" dele.
- **Sem `$toolsRoot`**: degradação consciente: confira o ✅ e rode os testes à mão, e diga que o gate
  não rodou.

## Faça
1. Gere `.claude/sdd/archive/<FEATURE>/SHIPPED_<YYYY-MM-DD>.md` pelo template
   `.claude/sdd/templates/SHIPPED_TEMPLATE.md`. A evidência de cada critério já está no BUILD_REPORT, que vai para
   a mesma pasta: não a copie. A primeira frase do Resumo vira a linha do catálogo. Dor que o DEFINE marca como
   suposta entra em *Recomendações para o futuro* como pendência: o uso que a confirmaria.
2. **Mova** para `.claude/sdd/archive/<FEATURE>/` o que existir da feature:
   `features/{BRAINSTORM,DEFINE,DESIGN}_<FEATURE>.md` e **todos** os `reports/BUILD_REPORT_<FEATURE>*.md`
   (entrega em levas tem mais de um, com o nome que cada um já tem). O que fica em `reports/` é lido como build em
   andamento: o `/status` lista a feature como aberta e o `sdd-lint` reprova (`orphan-build-report`).
   `Move-FeatureToArchive -Root . -Feature '<FEATURE>'`, do mesmo `ship-gate.ps1`, move tudo e corrige os links
   relativos. Sem `$toolsRoot`, mova à mão e corrija os links que saíam de `reports/` e de `features/`.
3. **Reindexar.** O `SHIPPED` novo já deixa o catálogo do archive defasado, e a feature pode ter mexido em command,
   rule ou agente. Cheque antes de agir:

   ```powershell
   . "$toolsRoot/resync.ps1"
   $sync = Invoke-Resync -ClaudeDir .claude -Check    # fonte única de "gerado × disco"
   ```

   Há drift? Diga em uma linha o que vai rodar e dispare `Skill(skill: "sync-context")`: ele só regenera
   derivados. Tudo em dia, siga em silêncio. `/learn`, `/reflect` e `/simulate` continuam **pull-only**: decidem o
   que entra ou sai da KB, e quem os roda é o usuário.
4. **Bump de versão** (se o projeto versiona — há `VERSION`, `CHANGELOG.md` ou tag de versão): siga a
   regra **do projeto** (`Versionamento` no `project-context.md`, tags e releases anteriores). Em SemVer,
   quebra de contrato é **major**, funcionalidade é **minor**, correção é **patch**; se a release é
   automática no CI, não bumpe. Só sem regra nenhuma: **patch** por feature, **minor** ao fechar um EPIC.
   Atualize a versão onde ela mora (`VERSION`, `package.json`, `pyproject.toml`…) e o `CHANGELOG.md`, e
   crie a **tag** no merge, no formato das existentes.
5. Resuma para o usuário, com o *Lembrete de segurança* do `workflow-sdd.md` se a feature pedir e a revisão ainda não
   rodou, e proponha o merge da branch, que só sai com a confirmação dele (`main` é protegida).
