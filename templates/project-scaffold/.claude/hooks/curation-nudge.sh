#!/usr/bin/env bash
# Degradacao CONSCIENTE do curation-nudge sem pwsh (J4). NAO porta os sinais de staleness:
# eles dependem da camada tools/*.ps1 (init/update-skills/sync-context/agent-lint/kb-lint),
# que esta FORA do escopo do J4. Aqui apenas avisamos 1x por sessao que o nudge requer pwsh —
# para que a ausencia da curadoria nao passe em silencio total fora do Windows.
#
# Acionado pela dispatch-line do settings.json SO quando nao ha pwsh. Read-only, nunca bloqueia.
#   - SessionStart -> 1 additionalContext curto avisando a indisponibilidade
#   - UserPromptSubmit / demais / erro / sem jq -> SILENCIO (exit 0)

emit_context() {
  jq -nc --arg e "$1" --arg c "$2" '{hookSpecificOutput:{hookEventName:$e,additionalContext:$c}}'
}

main() {
  command -v jq >/dev/null 2>&1 || exit 0
  local raw; raw="$(cat)" || exit 0
  [[ $raw != *[![:space:]]* ]] && exit 0
  local ev; ev="$(printf '%s' "$raw" | jq -r '.hook_event_name // "SessionStart"' 2>/dev/null)"
  [ "$ev" = "SessionStart" ] || exit 0   # so no baseline de sessao; UserPromptSubmit -> silencio
  emit_context "$ev" "curation-nudge: avisos de staleness da curadoria indisponiveis: o PowerShell (pwsh) nao esta no PATH desta sessao. Instale-o pelo onboarding do Native-SDD (install.sh; no Windows, install.ps1) ou abra o Claude Code de um terminal em que o pwsh rode. Enquanto isso, use /curate e /sync-context manualmente."
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main; fi
