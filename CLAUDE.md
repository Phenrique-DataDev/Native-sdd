# CLAUDE.md

> **Fonte principal: [`AGENTS.md`](AGENTS.md)** — o contrato canônico para quem abre este
> repositório (onboarding/framework). Este arquivo carrega o `AGENTS.md` e só acrescenta o que é
> específico do **Claude Code**. Complementa também o seu `~/.claude/CLAUDE.md` pessoal (**este
> arquivo, mais específico, vence** em caso de conflito).

@AGENTS.md

---

## Específico do Claude Code

- **Ofereça os opcionais via `AskUserQuestion`**, não em texto corrido.
- **CLI-first:** confira se `install.ps1`/`new-project.ps1` já resolve com uma flag antes de improvisar
  um script.
- Pedido sobre **desenvolver o próprio framework** (fora do onboarding, e com a Guarda de escopo
  conferida): veja `features/BACKLOG.md` e `.claude/sdd/` (só existem no repositório de desenvolvimento).
