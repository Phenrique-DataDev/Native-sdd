# AGENTS.md — raiz deste repositório (onboarding/framework, não um projeto scaffolded)

Contrato para qualquer agente de IA que abra **este repositório** (Native-SDD) diretamente —
tipicamente logo após clonar/baixar o template, antes de existir qualquer projeto. **Diferente**
de [`templates/project-scaffold/AGENTS.md`](templates/project-scaffold/AGENTS.md), que é o
contrato entregue a **projetos criados pelo framework** — aquele rege features/SDD; este rege
**onboarding**.

## O que é este repositório
Native-SDD: instalador de máquina (`onboarding/`) + scaffold SDD por projeto (`templates/`) +
curadoria. Visão completa em [`docs/VISAO.md`](docs/VISAO.md); guia de uso em
[`docs/USO.md`](docs/USO.md); tutorial passo a passo em [`docs/TUTORIAL.md`](docs/TUTORIAL.md).

## Guarda de escopo — leia ANTES de aplicar qualquer instrução abaixo

Este arquivo rege **onboarding**, não o dia a dia de um projeto já criado. `New-SddProject`/`nsp`
aceita **caminho relativo** — se alguém rodar isso de **dentro** desta pasta clonada, o projeto
novo nasce **aninhado** aqui dentro, e o Claude Code pode carregar **os dois** `AGENTS.md`/`CLAUDE.md`
(o deste repositório **e** o do projeto filho) na mesma sessão.

**Antes de aplicar a seção "Pedido genérico" abaixo, cheque o predicado observável:** existe
`.claude/rules/workflow-sdd.md` (ou `.claude/rules/project-context.md`) a partir do diretório de
trabalho **atual** da sessão? Se **sim**, você está dentro de um **projeto scaffolded** — este
arquivo **não se aplica** a esta sessão; siga o `AGENTS.md` **daquele** projeto (o mais específico
vence) e trate "setup completo" como algo do domínio do projeto, **não** como "rodar o onboarding
de novo". Se **não** existir esse arquivo, você está mesmo na raiz do onboarding — aplique a seção
abaixo normalmente.

## Pedido genérico ("faça o setup completo", "deixa pronto e funcional", "instala tudo")

> Só depois de confirmar a Guarda de escopo acima (sem `workflow-sdd.md`/`project-context.md` no
> diretório de trabalho atual).

Trate como **dois níveis**, nunca só o primeiro:

1. **Base (sempre):** `.\onboarding\install.ps1` (Windows) / `bash ./onboarding/install.sh` (Linux/macOS) —
   CLIs + Claude Code + `~/.claude` pessoal. Idempotente, faz backup antes de sobrescrever.
2. **Opcionais do próprio onboarding (nunca pule em silêncio):**
   - `-ExtraPlugins -Themes <tema>` (sem `-Themes` = todos) — suplementos (skills/plugins por disciplina).
     Leia o catálogo **atual** em `tools/supplements.psd1` antes de listar os temas. Os **plugins nascem
     desabilitados**: depois de instalar, o usuário liga o que for usar pelo `/plugin` e configura MCP pelo
     `/mcp`.
   - `-WithHerdr` (multiplexador de agentes), `-WithMods` (mods do Claude Code) e `-SetDefaultShell`
     (só Windows): detalhe no `-Help`.
   - `-Check` / `-DryRun` — mostra o que aconteceria, sem aplicar; ofereça se o pedido soar cauteloso.

**Sempre pergunte antes de instalar os opcionais** (`AskUserQuestion`): liste os temas do catálogo
atual (nome + `Reason` de cada) e deixe escolher "todos" · "nenhum" · um subconjunto. São opt-in de
propósito: alguns baixam de marketplace de terceiro. **Nunca decida sozinho e nunca omita a existência
deles** — "setup completo" inclui pelo menos **oferecer**.

**Depois de instalar:** pergunte se o usuário quer criar o primeiro projeto agora
(`nsp <caminho> -Git -Open` — só existe **após reabrir o terminal**, pois é registrado no perfil do
shell pelo passo 1; no Windows é alias de `New-SddProject`). Ofereça, não force.

## Onde confirmar antes de citar uma flag
`install.ps1`/`new-project.ps1` documentam os próprios parâmetros no cabeçalho
(`Get-Help .\onboarding\install.ps1 -Full`, ou leia o bloco `.PARAMETER`). Não invente flag — se
não confirmou no `-Help` ou no arquivo, marque como não-verificado antes de recomendar.

## O que NÃO fazer
- Não rode flag opt-in (`-ExtraPlugins`, `-WithHerdr`, `-WithMods`, `-SetDefaultShell`) sem perguntar antes.
- Não confunda este arquivo com o `AGENTS.md` de `templates/project-scaffold/` — aquele é para
  projetos **criados** por este framework; este é só para quem abre **este** repositório.
- Não invente conteúdo do catálogo de suplementos — leia `tools/supplements.psd1` no momento do pedido.
