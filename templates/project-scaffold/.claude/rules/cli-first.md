# CLI-first — verificar CLIs antes de agir

Antes de escrever script ad-hoc, parsing manual ou chamada HTTP, use a **CLI que já resolve**. O
onboarding instala estas:

| Tarefa | CLI |
|--------|-----|
| GitHub (PRs, issues, releases, API) | `gh`, não HTTP manual |
| JSON · YAML | `jq` · `yq`, não regex |
| Buscar em código | `rg`, não loop de leitura |
| Python: deps / venv / runner | `uv`, não `pip`/`venv` na mão |
| Git · Node | `git` · `node`/`npm` |

- **Verifique disponibilidade só se houver dúvida** (CLI fora da tabela, ou "não encontrado"):
  `Get-Command <cli>` no PowerShell, `command -v <cli>` no Bash.
- **Não invente flags.** Em dúvida, confirme com `--help` antes de rodar.
- **CLI ausente:** registre a lacuna **antes** de cair no fallback manual; não reimplemente em silêncio.
