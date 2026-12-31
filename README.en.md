<p align="center">
  <img src="docs/assets/native-sdd-banner.png" alt="Native-SDD" width="680">
</p>

<h1 align="center">Native-SDD</h1>

<p align="center">
  <a href="README.md">Português</a> · <strong>English</strong> ·
  <a href="https://github.com/Phenrique-DataDev/Native-sdd/releases/latest">Latest release</a> ·
  <a href="https://nativesdd.me">nativesdd.me</a>
</p>

<p align="center">
  <img alt="PowerShell 7+" src="https://img.shields.io/badge/PowerShell-7%2B-5391FE?logo=powershell&logoColor=white">
  <img alt="Claude Code" src="https://img.shields.io/badge/Claude%20Code-ready-D97757">
  <img alt="Platforms: Windows, Linux and macOS" src="https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-0078D6">
  <a href="https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml"><img alt="Product smoke test (Windows and Linux)" src="https://github.com/Phenrique-DataDev/Native-sdd/actions/workflows/smoke.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

---

Native-SDD sets up your machine for Claude Code and gives every new project a Spec-Driven
Development (SDD) workflow: up to five phases, each one writing an artifact the next one reads, so
requirements and design are on disk before the code is. A shortcut for requests with nothing left to decide (`/dev`), a
conformance check (`/check`) and a pre-commit hook that blocks secrets come with every project.

> **Language note.** The scaffold's commands, agents and templates are written in Brazilian
> Portuguese. Your own project can be in English: the sections the linters require are recognized
> in both languages, and the commit-message language is one line in the project's `AGENTS.md`.
> The detailed docs ([usage guide](docs/USO.md), [vision](docs/VISAO.md)) are in Portuguese.

## Who it's for

| If you are building… | What the scaffold gives you |
|---|---|
| **A game** (Unity, Godot, Unreal) | `/adapt` recognizes the engine from its project marker, and the CI offer explains why Unity and Unreal are declined. `/supplements gamedev` installs the official Unity and Epic Games plugins. The spec has a **human judgment** section for what no number decides (game feel, difficulty), with who judges and what counts as a pass. `visual-check` screenshots a Godot window at a size it proves first. |
| **Something on top of an LLM** | Declaring an LLM component in the spec turns its acceptance tests into a **rate over N fixed cases**, with a baseline and a judge, instead of one lucky run. The design records which steps the code decides and which the model decides. The `security-reviewer` treats model output, retrieved documents and tool results as untrusted input (OWASP Top 10 for LLM Applications). `/supplements ai` adds Agent SDK, MCP server and plugin tooling. |
| **Data pipelines** | `/adapt` detects Python and dbt projects. `/supplements data` adds data-agent-kit, ClickHouse best practices and DuckDB skills. |
| **A web UI** | A `designer` agent with three modes (refine an existing screen, match a Figma source, start from scratch), a `visual-check` skill that screenshots the page at proven widths before anyone says "done", and a redesign track in `/dev` that shows before and after for approval before touching code. |
| **On an existing codebase** | `/adapt` detects the stack and the test, CI and docs hygiene, absorbs an existing `.claude/` without overwriting it, and hands off to `/curate`. |

**Not for you if** you only want a `CLAUDE.md` and a handful of commands, or need measured support
in a tool that has not been verified yet ([supported tools](#native-in-claude-code-measured-in-the-rest)). See also the
[comparison with Spec Kit and OpenSpec](docs/VISAO.md#alternativas-spec-kit-e-openspec) (Portuguese).

## The workflow

| Phase | Command | What it produces |
|---|---|---|
| 0 · Brainstorm | `/brainstorm` | Explores the idea before fixing requirements |
| 1 · Define | `/define` | Requirements and acceptance tests, each one with the condition that fails it |
| 2 · Design | `/spec` | Architecture and technical spec |
| 3 · Build | `/build` | Implementation with real lint and tests, plus a build report |
| 4 · Ship | `/sdd-ship` | Archives the feature and records the lessons |

One phase at a time: each phase reads the previous phase's artifact. Small tasks skip the cycle
with `/dev`. In daily use, start with `/status`, a read-only panel that shows git, the open SDD
phase and the recommended next step.

This page is a summary. The full list of the 29 commands and the 12 agents, with what each one
does, is in the Portuguese README: [Comandos / Commands](README.md#comandos--commands) and
[Agentes / Agents](README.md#agentes--agents).

## Quickstart

**1 · Install** (machine setup: CLIs, Claude Code, your personal `~/.claude`). The bootstrap
installs the latest tagged release, not `main`. You can read it first:
[`bootstrap.ps1`](onboarding/bootstrap.ps1) · [`bootstrap.sh`](onboarding/bootstrap.sh).

```powershell
# Windows, in PowerShell
irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.38/onboarding/bootstrap.ps1 | iex
```

```bash
# Linux and macOS (needs bash, curl and tar)
curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.38/onboarding/bootstrap.sh | bash
```

**See what changes before installing.** `-Check` / `--check` only reports, `-DryRun` / `--dry-run`
lists each action without running it, and `-ProjectOnly` / `--project-only` leaves your `~/.claude`
configuration alone. A normal install backs up every file it overwrites (`<file>.bak-<date>`).

```powershell
iex "& { $(irm https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/v1.0.38/onboarding/bootstrap.ps1) } -DryRun"
```

**2 · Create a project** (reopen the terminal first: the installer adds `nsp` to your shell
profile).

```powershell
nsp my-project -Open
```

The default `mvp` profile brings the five phase commands, `/dev`, curation and the secret-blocking
pre-commit. `-Profile full` adds orchestration (`/orchestrate`, `/max`, `/peers`) for long
multi-agent sessions.

**3 · Inside the project, in Claude Code**

```text
/setup     fills in the project context (stack, domain, conventions)
/curate    specializes the scaffold: curates agents, trains the domain knowledge base, syncs indexes
/brainstorm → /define → /spec → /build → /sdd-ship
```

**Updating** has two layers: rerun the bootstrap for the machine, then `nsp <path> -Update` in each
project (`-DryRun` shows the plan first). Files you customized are never overwritten: when the
template changed them too, they are listed as conflicts.

## Native in Claude Code, measured in the rest

Support is per tool (the CLI that runs the model). All of them read the same contract, the
project's `AGENTS.md`.

| Tool | Level |
|---|---|
| **Claude Code** | Native: commands, skills, hooks, subagents. Tested in CI on every release. |
| **Codex CLI**, **Hermes Agent**, **GitHub Copilot CLI**, **Antigravity CLI** | Measured live, with the destructive-command guard in Codex, Copilot and Antigravity (Antigravity does not prompt when permissions are skipped). |
| **Cursor**, **OpenCode** | Guard hook only, tested with fixtures, no live run. |

Details and how each was measured: [Ferramentas suportadas](README.md#nativo-no-claude-code-medido-nas-demais--native-in-claude-code-measured-in-the-rest).

## Requirements

Windows, Linux or macOS 15+. The framework runs on PowerShell 7+, which the installer sets up. macOS is
validated on Apple Silicon CI runners and, for Intel, on a physical Mac (macOS 26). Homebrew no longer
ships Intel bottles, so Intel Macs get each project's official binary in `~/.local`, SHA-256 checked,
with no sudo. The installer also sets up `git`,
`gh`, `node`, `python`, `uv`, `jq`, `yq` and `ripgrep`.

## License and author

[MIT](LICENSE). Built by **Pedro Henrique Lopes** (data engineer, analytics engineer, applied AI):
[LinkedIn](https://www.linkedin.com/in/pedro-henrique-lopes-datadev/) ·
[GitHub](https://github.com/Phenrique-DataDev).
