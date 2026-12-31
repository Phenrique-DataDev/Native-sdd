#!/usr/bin/env bash
# Hook PreToolUse (matcher Bash) — guard ASK do destrutivo NAO-git. ESPELHO de destructive-guard.ps1 (J5).
#
# Irmao do secret-guard.sh; usado quando NAO ha `pwsh`. Em cada Bash:
#   - destrutivo nao-git arriscado (rm -rf/chmod -R 777 fora do cwd/TEMP, home, glob; curl|sh)
#     e git destrutivo fora do TEMP                                                              -> "ask"
#   - qualquer outro caso                                                                          -> PASSTHROUGH (exit 0)
#
# NUNCA usa "deny": so pede confirmacao (o deny inviolavel vive na managed policy). Sem git/rede ->
# sem fail-safe assimetrico: o lado seguro e' sempre silencio. Sem `jq` ou sem a lib -> passthrough
# COM aviso por systemMessage, 1x/dia (_sdd_ask_degraded).
#
# Deteccao vem da lib UNICA lib/destructive-patterns.sh (sourced). Paridade .ps1==.sh por Pester.

case "${BASH_SOURCE[0]}" in   # sem `\`, a pasta sai sem o processo do dirname
  *\\*) HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
  */*) HERE="$(cd "${BASH_SOURCE[0]%/*}/" && pwd)" ;;
  *) HERE="$PWD" ;;
esac
# shellcheck source=/dev/null
[ -f "$HERE/lib/destructive-patterns.sh" ] && . "$HERE/lib/destructive-patterns.sh"

# PURA: extrai os 5 campos canonicos do payload em $1 (contrato H5/HARNESS-CONTRACT.md) e o
# permission_mode. Seta as variaveis globais NORM_HOOK_EVENT_NAME/NORM_TOOL_NAME/NORM_COMMAND/
# NORM_FILE_PATH/NORM_CWD/NORM_PERMISSION_MODE.
# Espelha Read-NormalizedEvent (.ps1) -- ponto unico de acesso aos campos.
# Um jq so, campos separados por \x1f (como o statusline.sh). O comando vai por ULTIMO e fica com o resto
# inteiro: um \x1f dentro dele nao desloca os outros campos nem esconde o que vem depois.
read_normalized_event() {
  local raw="$1"
  local us=$'\037' v
  raw="$(printf '%s' "$raw" | jq -r '[.hook_event_name, .tool_name, .permission_mode, .cwd,
      (.tool_input.file_path? // ""), (.tool_input.command? // "")]
    | map(. // "" | tostring) | join("\u001f")' 2>/dev/null)"
  # O jq do Windows grava CRLF, e `\` + CR + LF nao casa com a continuacao de linha dos detectores.
  case "$raw" in *$'\r\n'*) raw="${raw//$'\r\n'/$'\n'}" ;; esac
  for v in NORM_HOOK_EVENT_NAME NORM_TOOL_NAME NORM_PERMISSION_MODE NORM_CWD NORM_FILE_PATH; do
    printf -v "$v" '%s' "${raw%%"$us"*}"; raw="${raw#*"$us"}"
  done
  NORM_COMMAND="$raw"
}

# PURA: monta o JSON da decisao. Espelha New-HookDecisionJson.
emit_decision() {
  jq -nc --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:$d,permissionDecisionReason:$r},systemMessage:$r}'
}

# Aviso unico (1x/dia, NUNCA bloqueia) quando a camada ASK degrada por dep ausente.
# Sem isso, a falta de jq/lib desliga o guard em SILENCIO (fail-OPEN) — Y4 do e2e.
# Sai como systemMessage no STDOUT (stderr de hook com exit 0 nao chega ao usuario) -- ver o par em
# secret-guard.sh. Marcador proprio por guard: um guard degradado nao cala o aviso do outro.
_sdd_ask_degraded() {
  local m="${TMPDIR:-/tmp}/.sdd-ask-degraded.destructive.$(date +%Y%m%d 2>/dev/null)"
  [ -e "$m" ] && return 0
  printf '{"systemMessage":"[sdd] aviso: %s ausente - guards interativos (.sh) INATIVOS (passthrough: destrutivo). Instale para reativar a camada ASK."}\n' "'$1'"
  : > "$m" 2>/dev/null || true
}

# I/O (so env): contexto que a lib pura recebe por argumento (GUARD_RM_ESCOPO, D2). Espelha
# Get-DestructiveGuardContext. No MSYS o env chega como `/tmp` e o shell do agente ve `C:\...\Temp`
# (medido 2026-09-28): com `cygpath`, o temp entra nas duas formas. Seta CTX_ENVVARS/CTX_TEMPS.
destructive_guard_context() {
  local n v t="${TMPDIR:-/tmp}"
  CTX_ENVVARS=""
  for n in TEMP TMP TMPDIR; do
    eval "v=\"\${$n-}\""
    [ -n "$v" ] && CTX_ENVVARS="${CTX_ENVVARS}${n}$(printf '\t')${v}
"
  done
  CTX_TEMPS=("$t")
  if command -v cygpath >/dev/null 2>&1; then
    local m l
    m="$(cygpath -m "$t" 2>/dev/null || printf '%s' "$t")"
    CTX_TEMPS=("$m" "/tmp")
    # 8.3 (2026-10-01): com o TEMP em nome curto (`C:/Users/RUNNER~1/...`, o runner do GitHub), o
    # `/tmp` resolve para a forma curta, e o .NET do lado .ps1 entrega a LONGA. Sem a longa aqui, o
    # `rm` no temp escrito na forma longa virava `ask` so neste runtime.
    # Nome curto sempre tem `~`: sem ele, as duas formas sao a mesma e o segundo processo sobra.
    l=""; case "$m" in *'~'*) l="$(cygpath -m -l "$m" 2>/dev/null)" ;; esac
    [ -n "$l" ] && [ "$l" != "$m" ] && CTX_TEMPS+=("$l")
  fi
  # macOS: o TMPDIR e' /var/folders/…, mas /tmp segue sendo temp; e /tmp e /var sao symlinks para
  # /private/…, a grafia que `pwd -P` e realpath devolvem. O APFS padrao nao diferencia caixa.
  GUARD_SEM_CAIXA=0
  case "${OSTYPE-}" in
    darwin*)
      GUARD_SEM_CAIXA=1
      case "$t" in /var/*) CTX_TEMPS+=("/private$t") ;; esac
      CTX_TEMPS+=(/tmp /private/tmp) ;;
  esac
}

main() {
  command -v jq >/dev/null 2>&1 || { _sdd_ask_degraded jq; exit 0; }
  command -v get_destructive_decision >/dev/null 2>&1 || { _sdd_ask_degraded 'lib de hooks'; exit 0; }   # lib ausente -> passthrough
  # Sem `grep -E` funcional toda deteccao daria "pass" — avisa em vez de fingir que verificou.
  printf 'x\n' | grep -qE 'x' 2>/dev/null || { _sdd_ask_degraded 'grep -E'; exit 0; }
  local raw; raw="$(cat)" || exit 0
  [[ $raw != *[![:space:]]* ]] && exit 0
  local reason
  read_normalized_event "$raw"
  case "$NORM_TOOL_NAME" in Bash|PowerShell) ;; *) exit 0 ;; esac   # PowerShell: tool nativa do Windows
  [[ $NORM_COMMAND != *[![:space:]]* ]] && exit 0

  GUARD_CONFIRMED_ONLY=0
  case "$NORM_PERMISSION_MODE" in bypassPermissions|auto) GUARD_CONFIRMED_ONLY=1 ;; esac
  destructive_guard_context
  if reason="$(get_destructive_decision "$NORM_COMMAND" "$NORM_CWD" "${HOME-}" "$CTX_ENVVARS" "${CTX_TEMPS[@]}")"; then
    emit_decision ask "$reason"
  fi
  exit 0
}

# Guard: roda o fluxo so quando executado, nao quando sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main; fi
