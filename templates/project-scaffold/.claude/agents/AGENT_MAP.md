# Mapa de agentes

> ⚠️ **Gerado por /sync-context — não editar à mão.** Rode /sync-context para atualizar.

## Grafo

```mermaid
graph TD
    accTitle: Mapa de agentes
    accDescr: Sessão principal e os subagentes do projeto, com as relações connects_to entre eles. Os slash commands estão listados abaixo do grafo.
    user([Usuário]) --> lead[Sessão principal / agente líder]

    subgraph CORE["Subagents genéricos"]
        a_code_reviewer["code-reviewer"]
        a_debugger["debugger"]
        a_designer["designer"]
        a_documenter["documenter"]
        a_explorer["explorer"]
        a_external_observer["external-observer"]
        a_git_workflow["git-workflow"]
        a_reverse_engineer["reverse-engineer"]
        a_security_reviewer["security-reviewer"]
        a_test_writer["test-writer"]
        a_tracker["tracker"]
        a_validator["validator"]
    end

    %% Agentes de domínio: nenhum (surgem via /audit-agents)

    lead --> CORE

    %% Relações connects_to (peer)
    a_code_reviewer --> a_security_reviewer
    a_code_reviewer --> a_test_writer
    a_debugger --> a_explorer
    a_debugger --> a_test_writer
    a_designer --> a_code_reviewer
    a_designer --> a_validator
    a_documenter --> a_explorer
    a_explorer --> a_code_reviewer
    a_explorer --> a_debugger
    a_external_observer --> a_debugger
    a_external_observer --> a_documenter
    a_external_observer --> a_security_reviewer
    a_external_observer --> a_validator
    a_git_workflow --> a_code_reviewer
    a_git_workflow --> a_debugger
    a_reverse_engineer --> a_debugger
    a_reverse_engineer --> a_documenter
    a_reverse_engineer --> a_external_observer
    a_reverse_engineer --> a_security_reviewer
    a_security_reviewer --> a_code_reviewer
    a_test_writer --> a_validator
    a_tracker --> a_external_observer
    a_tracker --> a_security_reviewer
    a_tracker --> a_validator
    a_validator --> a_test_writer
```

## Slash commands

`/adapt` · `/audit-agents` · `/brainstorm` · `/build` · `/check` · `/complementary-repos` · `/curate` · `/define` · `/dev` · `/document` · `/doubt` · `/guards-check` · `/iterate` · `/learn` · `/max` · `/orchestrate` · `/peers` · `/reflect` · `/review-diff` · `/sdd-ship` · `/setup` · `/simulate` · `/skill-gap` · `/spec` · `/status` · `/supplements` · `/sync-context` · `/telemetry` · `/train-kb` · `/update-skills`
