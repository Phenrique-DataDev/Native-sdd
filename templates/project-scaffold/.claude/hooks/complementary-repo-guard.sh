#!/usr/bin/env bash
# Hook PreToolUse (matcher Write|Edit|Bash|PowerShell) — backstop do boundary read-only de repositorios
# complementares. ESPELHO SHELL de complementary-repo-guard.ps1.
#
# Em cada Write/Edit (e em cada Bash/PowerShell, pelo destino de escrita do comando):
#   - file_path cai dentro de um Path registrado (.claude/complementary-repos.psd1, ainda no
#     disco) OU dentro do cache .claude/.cache/complementary-repos/          -> "ask"
#   - qualquer outro caso                                                    -> PASSTHROUGH (exit 0)
# No shell, ler passa; escrita por script (python -c) ou caminho em variavel nao e' vista.
#
# NUNCA usa "deny": so pede confirmacao (mesma filosofia do .ps1/secret-guard/destructive-guard).
# Fail-safe ASSIMETRICO: registro AUSENTE -> passthrough. Registro PRESENTE mas erro de leitura ->
# "ask". Sem `jq` -> degrada (fail-OPEN), pois sem jq nao ha como nem parsear o payload; o aviso
# sai 1x/dia por systemMessage (molde secret-guard.sh).
#
# Parse do .psd1 e' simples (nao um parser PSD1 geral), sem depender de pwsh: acha cada `Path = 'valor'` ou
# `Path = "valor"`, tambem com varias chaves na mesma linha, porque o arquivo pode ser editado a mao.

emit_decision() {
  jq -nc --arg r "$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r},systemMessage:$r}'
}

# Aviso unico (1x/dia, NUNCA bloqueia) quando falta jq. Molde secret-guard.sh: sai como systemMessage
# no STDOUT, porque stderr de hook com exit 0 vai so para o debug log. JSON fixo por printf -- o jq e'
# justamente o que falta.
_sdd_ask_degraded() {
  local m="${TMPDIR:-/tmp}/.sdd-complementary-guard-degraded.$(date +%Y%m%d 2>/dev/null)"
  [ -e "$m" ] && return 0
  printf '%s\n' '{"systemMessage":"[sdd] aviso: jq ausente - complementary-repo-guard (.sh) INATIVO: escritas nos repos complementares registrados passam sem pedir confirmacao. Instale o jq para reativar."}'
  : > "$m" 2>/dev/null || true
}

# PURA: extrai os valores de `Path = ...` do registro .psd1 (ver cabecalho), um por linha.
extract_registered_paths() {
  local file="$1" line q="'" re v
  [ -f "$file" ] || return 0
  re="(^|[^[:alnum:]_])[Pp][Aa][Tt][Hh][[:space:]]*=[[:space:]]*($q(([^$q]|$q$q)*)$q|\"([^\"]*)\")(.*)\$"
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^[[:space:]]*# ]] && continue
    while [[ $line =~ $re ]]; do
      v="${BASH_REMATCH[3]}${BASH_REMATCH[5]}"; line="${BASH_REMATCH[6]}"
      printf '%s\n' "${v//$q$q/$q}"
    done
  done < "$file"
}

# Minuscula (so A-Z, como o `tr`) sem subir processo: cada um custa ~40 ms no MSYS. Resultado em _CL. Texto com
# acento ou longo segue pelo `tr`.
_cg_lower() {
  local s="$1" c
  case "$s" in *[![:ascii:]]*) _CL="$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')"; return 0 ;; esac
  [ "${#s}" -le 1024 ] || { _CL="$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')"; return 0; }
  for c in A:a B:b C:c D:d E:e F:f G:g H:h I:i J:j K:k L:l M:m N:n O:o P:p Q:q R:r S:s T:t U:u V:v W:w X:x Y:y Z:z; do
    case "$s" in *"${c%:*}"*) s="${s//${c%:*}/${c#*:}}" ;; esac
  done
  _CL="$s"
}

# PURA: normaliza um path (barra unica, minusculo, sem barra final) p/ comparacao. No macOS, /tmp, /var
# e /etc sao links para /private/...: as duas grafias sao o mesmo lugar.
# Resultado em _CN.
normalize_path() {
  _cg_lower "${1//\\//}"; _CN="$_CL"
  while [[ $_CN == */ ]]; do _CN="${_CN%/}"; done
  case "$_CN" in /private/tmp|/private/tmp/*|/private/var|/private/var/*|/private/etc|/private/etc/*) _CN="${_CN#/private}" ;; esac
}

# PURA: $1 (file_path normalizado) cai dentro de algum path protegido (lista em $2, um por linha)?
path_under_protected() {
  local target list="$2" p pn
  normalize_path "$1"; target="$_CN"
  [ -z "$target" ] && return 1
  while IFS= read -r p; do
    [ -z "$p" ] && continue
    normalize_path "$p"; pn="$_CN"
    [ "$target" = "$pn" ] && return 0
    case "$target" in "$pn"/*) return 0 ;; esac
  done <<< "$list"
  return 1
}

# PURA: token de caminho -> absoluto normalizado (espelho de Resolve-CommandPathToken). $1 token,
# $2 base, $3 home. Imprime o caminho; retorno 1 quando nao resolve sem executar (variavel, vazio).
resolve_cmd_path() {
  local t="$1" base="$2" home="$3" c out="" lead=""
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  while [[ $t == [\"\']* ]]; do t="${t#?}"; done
  while [[ $t == *[\"\'] ]]; do t="${t%?}"; done
  [[ $t != *[![:space:]]* ]] && return 1
  case "$t" in *'$'*) return 1 ;; esac
  t="${t//\\//}"; base="${base//\\//}"
  if [ "$t" = "~" ] || [ "${t#\~/}" != "$t" ]; then
    [ -z "$home" ] && return 1
    home="${home//\\//}"; t="${home%/}${t#\~}"
  fi
  case "$base" in
    [a-zA-Z]:*)
      if [[ $t == /[a-zA-Z] || $t == /[a-zA-Z]/* ]]; then t="${t:1:1}:/${t:3}"
      # `/tmp` do Git Bash = %TEMP% (montagem usertemp); espelho do .ps1.
      elif [[ $t == /tmp || $t == /tmp/* ]] && command -v cygpath >/dev/null 2>&1; then
        # -l: forma longa, igual ao GetTempPath do .ps1 (o TEMP do runner vem em nome curto, 8.3).
        t="$(cygpath -m -l /tmp 2>/dev/null)${t:4}"
      fi ;;
  esac
  case "$t" in
    [a-zA-Z]:/*|/*) ;;
    *) [ -z "$base" ] && return 1; t="${base%/}/$t" ;;
  esac
  [ "${t#/}" != "$t" ] && lead="/"
  local -a parts=() comps=()
  IFS='/' read -r -a comps <<< "$t"
  for c in "${comps[@]}"; do
    case "$c" in
      ''|.) ;;
      ..) if [ "${#parts[@]}" -gt 1 ] || { [ "${#parts[@]}" -eq 1 ] && [ "${parts[0]%:}" = "${parts[0]}" ]; }; then
            unset "parts[$((${#parts[@]} - 1))]"; parts=("${parts[@]}")
          fi ;;
      *) parts+=("$c") ;;
    esac
  done
  local IFS='/'; out="${parts[*]}"; unset IFS
  out="$lead$out"
  [[ $out == [a-zA-Z]: ]] && out="$out/"
  _cg_lower "$out"; printf '%s' "$_CL"
}

# PURA: divide o comando em segmentos, um por linha. Espelho de Split-ShellCommand do .ps1 (a explicacao do
# formato e das marcas \001 espaco, \002 quebra, \003 `>`, \020 `(` e \021 `)` mora la). $1 comando, $2 = 1 no
# PowerShell. Um awk so: letra a letra em bash custaria segundos num heredoc grande.
split_shell_command() {
  printf '%s\n' "$1" | LC_ALL=C awk -v ps="${2:-0}" '
  function trim(x) { sub(/^[ \t\r]+/, "", x); sub(/[ \t\r]+$/, "", x); return x }
  function flush(  t) { t = trim(cur); if (t != "") print t; cur = "" }
  function mask(x) { gsub(/[ \t\r]/, "\001", x); gsub(/\n/, "\002", x); gsub(/>/, "\003", x); return x }
  function push(kind) { top++; sc[top] = cur; si[top] = instr; sk[top] = kind; cur = ""; instr = 0; print "\020" }
  function pop() { print "\021"; cur = sc[top]; instr = si[top]; top-- }
  function find(needle, from,  p) { p = index(substr(s, from, n), needle); return p ? from + p - 1 : 0 }
  function last() { return substr(cur, length(cur), 1) }
  { s = s $0 "\n" }
  END {
    s = substr(s, 1, length(s) - 1); n = length(s); q = "\""; a = "\047"; esc = ps ? "`" : "\\"
    i = 1; top = 0; instr = 0; cur = ""; nh = 0; ls = 1
    stopout = "[\n\r;|&()\047`\"#<>\\\\$]"; stopin = "[\"`\\\\$]"
    while (i <= n) {
      # Anda em blocos de 256: o resto inteiro do texto a cada passo seria quadratico.
      bl = substr(s, i, 256)
      if (!match(bl, instr ? stopin : stopout)) { cur = cur (instr ? mask(bl) : bl); i += length(bl); continue }
      if (RSTART > 1) { t = substr(bl, 1, RSTART - 1); cur = cur (instr ? mask(t) : t) }
      j = i + RSTART - 1; c = substr(s, j, 1); x = substr(s, j + 1, 1); i = j + 1
      if (c == esc) {
        if (x == "") break
        if (x == "\n" || (x == "\r" && substr(s, j + 2, 1) == "\n")) { if (!instr) cur = cur " "; i = j + (x == "\n" ? 2 : 3); continue }
        if (ps || index(instr ? "\"\\`$" : "\"\047\\ \t;&|<>()#`$", x)) { cur = cur mask(x); i = j + 2 }
        else cur = cur c
        continue
      }
      if (c == "$" && x == "(") {
        if (substr(s, j + 2, 1) == "(" && (f = find("))", j + 3))) { cur = cur "$"; i = f + 2; continue }
        cur = cur "$"; push("S"); i = j + 2; continue
      }
      if (c == "`") {
        if (top > 0 && sk[top] == "C") { flush(); pop() } else { cur = cur "$"; push("C") }
        continue
      }
      if (instr) {
        if (c == q) { if (ps && x == q) i++; else instr = 0 } else cur = cur c
        continue
      }
      if (c == q || c == a) {
        if (ps && last() == "@" && (x == "\n" || x == "\r")) { f = find("\n" c "@", i); cur = cur "_"; i = f ? f + 3 : n + 1; continue }
        if (c == q) { instr = 1; continue }
        if (!ps && last() == "$") { f = i; while (f <= n && (t = substr(s, f, 1)) != a) f += (t == "\\") ? 2 : 1 }
        else f = find(a, i)
        if (!f || f > n) f = n + 1
        cur = cur mask(substr(s, i, f - i)); i = f + 1; continue
      }
      if (c == "#") {
        t = j > 1 ? substr(s, j - 1, 1) : " "
        if (ps && t == "<") { f = find("#>", i); cur = substr(cur, 1, length(cur) - 1); i = f ? f + 2 : n + 1 }
        else if (index(" \t\n;|&(", t)) { f = find("\n", i); i = f ? f : n + 1 }
        else cur = cur c
        continue
      }
      if (c == "<") {
        if (!ps && x == "<") {
          if (substr(s, j + 2, 1) == "<") { cur = cur " "; i = j + 3; continue }
          t = substr(s, j, 256); sub(/\n.*/, "", t)
          if (match(t, /^<<-?[ \t]*("[^"]+"|\047[^\047]+\047|\\?[^ \t\r;|&<>()"\047]+)/)) {
            i = j + RLENGTH; t = substr(t, 1, RLENGTH); sub(/^<<-?[ \t]*/, "", t); gsub(/["\047\\]/, "", t); hd[++nh] = t; continue
          }
        }
        cur = cur " "; if (!ps && x == "&") i++
        continue
      }
      if (c == ">") { if (x != "(") cur = cur ">"; if (x == "|") i++; continue }
      if (c == "&" && (last() == ">" || x == ">")) { if (x != ">") cur = cur "&"; continue }
      if (ps && (c == "(" || c == ")")) { cur = cur " "; continue }
      if (c == "(") {
        if (x == "(" && trim(cur) ~ /^(if|elif|while|until|for|do|then|else|!)?$/ && (f = find("))", i + 1))) { i = f + 2; continue }
        push("P"); continue
      }
      if (c == ")") { flush(); if (top > 0 && sk[top] != "C") pop(); continue }
      if (c != "\n" && c != "\r" && c != ";" && c != "|" && c != "&") { cur = cur c; continue }
      flush()
      if (c != "\n") continue
      if (nh > 0) {
        t = tolower(substr(s, ls, j - ls))
        if (t !~ /(^|[ \t;&|(\/])(ba|da|z|k)?sh(\.exe)?([ \t\r;&|<)]|$)/ || t ~ /(^|[ \t;&|(\/])(ssh|wsl|docker|podman|kubectl)(\.exe)?[ \t]/)
          for (h = 1; h <= nh && i <= n; h++)
            while (i <= n) {
              f = find("\n", i); if (!f) f = n + 1
              t = trim(substr(s, i, f - i)); i = f + 1
              if (t == hd[h]) break
            }
        nh = 0
      }
      ls = i
    }
    flush()
    while (top > 0) { cur = sc[top--]; flush() }
  }'
}

# PURA: o comando escreve num path protegido? Espelho de Get-BashProtectedWrite. $1 comando, $2 cwd,
# $3 lista protegida (1 por linha), $4 home, $5 = 1 no PowerShell, $6 nivel (`bash -c` dentro de `bash -c`).
# Imprime o caminho atingido e retorna 0; senao 1. Heuristica de texto: segmentos, `cd`, redirecao (> e >>),
# comandos de escrita, `sed -i`/`perl -i`, git (com -C) e o corpo de `bash -c`. Script (python -c) nao e' visto.
BASH_WRITE_PREFILTER='>|(^|[^a-z0-9_-])(tee|touch|mkdir|md|rm|rmdir|rd|del|erase|ln|chmod|chown|truncate|mv|move|ren|set-content|sc|add-content|ac|out-file|new-item|ni|remove-item|ri|move-item|mi|rename-item|rni|clear-content|clc|cp|copy|copy-item|cpi|rsync|install|scp|sed|perl|git)([^a-z0-9_-]|$)'
# Com texto so' ASCII o bash responde igual ao grep (a classe negada cobre a quebra de linha), sem processo.
bash_write_prefilter() {
  local had=0 rc=0
  case "$1" in
    *[![:ascii:]]*) printf '%s' "$1" | grep -qiE "$BASH_WRITE_PREFILTER"; return $? ;;
  esac
  shopt -q nocasematch && had=1
  shopt -s nocasematch; [[ $1 =~ $BASH_WRITE_PREFILTER ]]; rc=$?
  [ "$had" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}
_cg_hit() {   # $1 token; usa cur_dir/home/protected do chamador
  local r; r="$(resolve_cmd_path "$1" "$cur_dir" "$home")" || return 1
  path_under_protected "$r" "$protected" || return 1
  printf '%s' "$r"
}
_cg_unmask() { _CU="${1//$'\001'/ }"; _CU="${_CU//$'\002'/$'\n'}"; _CU="${_CU//$'\003'/>}"; }
get_bash_protected_write() {
  local cmd="$1" cur_dir="$2" protected="$3" home="$4" ps="${5:-0}" nivel="${6:-0}"
  [[ $cmd != *[![:space:]]* ]] && return 1
  [ -z "$protected" ] && return 1
  # Pre-filtro (so desempenho): espelho de $script:BashWritePrefilter do .ps1.
  bash_write_prefilter "$cmd"; [ $? -eq 1 ] && return 1
  local redir_re='[0-9]?>>?[[:space:]]*([^[:space:]>]+)' ps_val='^-(value|target|encoding|itemtype|type|inputobject|filter|include|exclude|erroraction|ea|delimiter|width|stream)$'
  local seg rest r t i n c a k dest sub next git_dir tipo script seco opt
  local -a dirs=()
  while IFS= read -r seg; do
    case "$seg" in
      '') continue ;;
      $'\020') dirs[${#dirs[@]}]="$cur_dir"; continue ;;
      $'\021') n=${#dirs[@]}; if [ "$n" -gt 0 ]; then cur_dir="${dirs[$((n - 1))]}"; unset "dirs[$((n - 1))]"; fi; continue ;;
    esac
    if [[ $seg == *'>'* && ! $seg =~ (^|[[:space:]])\[\[[[:space:]] ]]; then
      rest="$seg"; seg=""
      while [[ $rest =~ $redir_re ]]; do
        t="${BASH_REMATCH[0]}"; a="${BASH_REMATCH[1]}"
        seg+="${rest%%"$t"*} "; rest="${rest#*"$t"}"
        case "$a" in '&'*|[Nn][Uu][Ll]) continue ;; esac                      # `2>&1`, `> NUL`
        _cg_unmask "$a"; r="$(_cg_hit "$_CU")" && { printf '%s' "$r"; return 0; }
      done
      seg+="$rest"
    fi
    local -a toks=() argv=() pos=()
    IFS=$' \t' read -r -a toks <<< "$seg"
    n="${#toks[@]}"; i=0
    while [ "$i" -lt "$n" ]; do
      if [[ "${toks[$i]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then i=$((i + 1)); continue; fi
      case "${toks[$i]}" in sudo|command|builtin|exec|nohup|time) i=$((i + 1)); continue ;; esac
      break
    done
    [ "$i" -ge "$n" ] && continue
    _cg_lower "${toks[$i]}"; c="${_CL##*[/\\]}"; c="${c%.exe}"
    # Comando que nao interessa sai antes de montar os argumentos (a maioria dos segmentos).
    case "$c" in
      cd|pushd|set-location|sl|push-location|bash|sh|zsh|dash|ksh|pwsh|powershell|git|sed|perl) tipo="$c" ;;
      popd|pop-location) cur_dir=""; continue ;;
      tee|touch|mkdir|md|rm|rmdir|rd|del|erase|chmod|chown|truncate|mv|move|ren|remove-item|ri|move-item|mi|rename-item|rni) tipo=todos ;;
      set-content|sc|add-content|ac|out-file|new-item|ni|clear-content|clc) tipo=um ;;
      cp|copy|copy-item|cpi|rsync|install|scp|ln) tipo=copia ;;
      *) continue ;;
    esac
    for ((k = i + 1; k < n; k++)); do _cg_unmask "${toks[$k]}"; argv+=("$_CU"); done
    n="${#argv[@]}"
    case "$tipo" in
      cd|pushd|set-location|sl|push-location)
        # Sem saber para onde foi (`cd "$X"`, `cd -`), o caminho relativo que vem depois fica sem resposta.
        t="$home"
        for a in ${argv[@]+"${argv[@]}"}; do case "$a" in -?*) ;; *) t="$a"; break ;; esac; done
        # `cd pasta/$x` continua dentro de `pasta`.
        [[ $t =~ ^([^$]*/)[^/$]*\$ ]] && t="${BASH_REMATCH[1]}"
        if [ "$t" = "-" ]; then cur_dir=""; else cur_dir="$(resolve_cmd_path "$t" "$cur_dir" "$home")"; fi
        continue ;;
      bash|sh|zsh|dash|ksh|pwsh|powershell)
        [ "$nivel" -lt 3 ] || continue
        for ((k = 0; k + 1 < n; k++)); do
          a="${argv[$k]}"
          case "$tipo" in
            pwsh|powershell) _cg_lower "$a"; case "$_CL" in -c|-command) ;; *) continue ;; esac; t="${argv[*]:$((k + 1))}"; opt=1 ;;
            *) [[ $a =~ ^-[a-z]*c$ ]] || continue; t="${argv[$((k + 1))]}"; opt=0 ;;
          esac
          r="$(get_bash_protected_write "$t" "$cur_dir" "$protected" "$home" "$opt" "$((nivel + 1))")" && { printf '%s' "$r"; return 0; }
          break
        done
        continue ;;
      git)
        git_dir="$cur_dir"; sub=""
        for ((k = 0; k < n; k++)); do
          a="${argv[$k]}"
          case "$a" in
            -C|--work-tree|--git-dir)
              if [ $((k + 1)) -lt "$n" ]; then
                git_dir="$(resolve_cmd_path "${argv[$((k + 1))]}" "$git_dir" "$home")"
                k=$((k + 1)); continue
              fi ;;
            -c|--namespace|--config-env) k=$((k + 1)); continue ;;
          esac
          case "$a" in -*) continue ;; esac
          _cg_lower "$a"; sub="$_CL"; break
        done
        # So leem: `stash list|show`, `worktree list`, `apply --stat|--check` e a simulacao (`--dry-run`; o `-n`
        # do `commit` e do `merge` e' outra coisa). O resto do `stash` mexe na arvore.
        next=""; seco=0
        for ((k = k + 1; k < n; k++)); do
          a="${argv[$k]}"
          case "$a" in
            --dry-run) [ "$sub" = stash ] || seco=1 ;;
            --stat|--numstat|--summary|--check) [ "$sub" = apply ] && seco=1 ;;
            --apply) [ "$sub" = apply ] && { seco=0; break; } ;;
            -*) case "$sub" in add|clean|rm|mv|push) [[ $a =~ ^-[a-zA-Z]*n ]] && seco=1 ;; esac ;;
            *) [ -z "$next" ] && next="$a" ;;
          esac
        done
        case "$sub $next" in "stash list"|"stash show"|"worktree list") continue ;; esac
        [ "$seco" -eq 1 ] && continue
        case "$sub" in
          add|am|apply|checkout|cherry-pick|clean|commit|merge|mv|pull|push|rebase|reset|restore|revert|rm|switch|worktree|stash)
            r="$(resolve_cmd_path "." "$git_dir" "$home")" && path_under_protected "$r" "$protected" && { printf '%s' "$r"; return 0; } ;;
        esac
        continue ;;
      sed|perl)
        t='^-[a-zA-Z]*i|^--in-place'; [ "$tipo" = perl ] && t='^-[a-zA-HJ-LN-Z0-9]*i'
        k=0; for a in ${argv[@]+"${argv[@]}"}; do [[ $a =~ $t ]] && { k=1; break; }; done
        [ "$k" -eq 1 ] || continue ;;
    esac

    # Alvos: os posicionais, menos o valor de opcao que nao e' caminho; `-Path`/`-Destination` valem por si.
    case "$c" in
      truncate) opt='^-[sr]$' ;; touch) opt='^-[dtr]$' ;; mkdir) opt='^-m$' ;; install) opt='^-[mog]$' ;;
      sed) opt='^-[a-zA-Z]*[ef]$' ;; perl) opt='^-[a-zA-Z0-9]*[eE]$' ;; *) opt='' ;;
    esac
    dest=""; script=0
    for ((k = 0; k < n; k++)); do
      a="${argv[$k]}"
      case "$a" in -*) ;; *) pos+=("$a"); continue ;; esac
      _cg_lower "$a"
      case "$tipo:$_CL" in
        copia:-destination|copia:-dest) dest="${argv[$((k + 1))]-}"; k=$((k + 1)); continue ;;
        copia:--target-directory=?*) dest="${a#*=}"; continue ;;
        um:-path|um:-literalpath|um:-filepath) [ $((k + 1)) -lt "$n" ] && pos=("${argv[$((k + 1))]}" ${pos[@]+"${pos[@]}"}); k=$((k + 1)); continue ;;
      esac
      if [ "$tipo" = copia ] && [ "$a" = "-t" ]; then dest="${argv[$((k + 1))]-}"; k=$((k + 1)); continue; fi
      if [[ $_CL =~ $ps_val ]] || { [ -n "$opt" ] && [[ $a =~ $opt ]]; }; then script=1; k=$((k + 1)); fi
    done
    # O 1o posicional do sed sem `-e` e' o script; o do chmod/chown, o modo ou o dono.
    if [ "$c" = chmod ] || [ "$c" = chown ] || { [ "$c" = sed ] && [ "$script" -eq 0 ]; }; then pos=(${pos[@]+"${pos[@]:1}"}); fi
    n="${#pos[@]}"
    case "$tipo" in
      copia)
        if [ -z "$dest" ]; then case "$n" in 0) ;; 1) dest="." ;; *) dest="${pos[$((n - 1))]}" ;; esac; fi
        pos=(); [ -n "$dest" ] && pos=("$dest") ;;
      um) [ "$n" -gt 1 ] && pos=("${pos[0]}") ;;
    esac
    for a in ${pos[@]+"${pos[@]}"}; do r="$(_cg_hit "$a")" && { printf '%s' "$r"; return 0; }; done
  done <<< "$(split_shell_command "$cmd" "$ps")"
  return 1
}

# Gate da dispatch-line (`--gate <registro>`, payload no stdin): retorno 0 = nada na chamada pode atingir um
# repo registrado, e o interpretador nem precisa subir. Sem jq e sem processo por linha. Pula quando:
#   - o NOME da pasta registrada (ou do cache) nao aparece no comando ou no caminho, nem no cwd; ou
#   - e' Bash/PowerShell e o comando so le (nenhum nome que escreve, nem redirecao fora `2>&1`/`/dev/null`).
# Qualquer coisa fora do comum (nome com acento ou espaco, registro editado a mao) -> 1, sobe.
# No Write/Edit um registro ilegivel pede confirmacao, e so o guard inteiro sabe disso: la o registro tem de estar,
# linha a linha, no formato que o /complementary-repos grava.
_gate_so_le() {   # $1 = comando, ainda com os escapes do JSON
  local c="$1" re
  [ "${#c}" -le 4096 ] || return 1
  case "$c" in *\\u*) return 1 ;; esac
  c="${c//\\\\//}"; c="${c//\\n/ }"; c="${c//\\r/ }"; c="${c//\\t/ }"
  c="${c//2>&1/ }"; c="${c//>\/dev\/null/ }"; c="${c//> \/dev\/null/ }"
  # git, sed e perl quase sempre leem: contam so com subcomando que escreve ou com a opcao de editar no lugar.
  re="${BASH_WRITE_PREFILTER/|sed|perl|git)/|add|am|apply|checkout|cherry-pick|clean|commit|merge|pull|push|rebase|reset|restore|revert|switch|worktree|stash)}"
  [[ $c =~ $re ]] && return 1
  [[ $c =~ (^|[^a-z0-9_-])(sed|perl)([^a-z0-9_-]|$) && $c =~ [^a-z0-9]-[a-z0-9]*i|--in-place ]] && return 1
  return 0
}
payload_is_irrelevant() {
  local raw cwd reg line base re alvo ed=0 abre=0 fecha=0 q="'"
  # Sem isto, `[a-z]` no macOS em UTF-8 casa tambem letra acentuada, e a pasta com acento era pulada.
  LC_ALL=C
  raw="$(cat)"
  shopt -s nocasematch
  [[ $raw =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] || return 1
  cwd="${BASH_REMATCH[1]//\\\\//}"
  case "$cwd" in *\\*) return 1 ;; esac
  if [[ $raw =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"(Bash|PowerShell)\" ]]; then
    # Comando longo demais para a regex: vale o payload inteiro.
    alvo="$raw"
    [ "${#raw}" -le 8192 ] && [[ $raw =~ \"command\"[[:space:]]*:[[:space:]]*\"(([^\"\\]|\\.)*)\" ]] && alvo="${BASH_REMATCH[1]}"
    [ "$alvo" != "$raw" ] && _gate_so_le "$alvo" && return 0
  elif [[ $raw =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"(Write|Edit)\" ]]; then
    ed=1
    [[ $raw =~ \"file_path\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] || return 1
    alvo="${BASH_REMATCH[1]}"
  else return 1; fi
  alvo="$alvo $cwd"
  case "$alvo" in *complementary-repos*) return 1 ;; esac
  # `~` e `/tmp` (o %TEMP% no Git Bash) so escondem o nome de uma pasta que esteja no caminho deles.
  case "$alvo" in *'~'*) [ -n "${HOME-}" ] || return 1; alvo="$alvo ${HOME//\\//}" ;; esac
  case "$alvo" in */tmp*)
    case "$cwd" in [a-z]:*)
      base="$(cygpath -m -l /tmp 2>/dev/null)"; [ -n "$base" ] || return 1; alvo="$alvo $base" ;;
    esac ;;
  esac
  re="^[[:space:]]*Path[[:space:]]*=[[:space:]]*'([^']*)'[[:space:]]*\$"
  # O guard prefere o registro do cwd ao do projeto; aqui valem os dois.
  for reg in "$1" "$cwd/.claude/complementary-repos.psd1"; do
    [ -f "$reg" ] || continue
    abre=0; fecha=0
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      if [[ $line =~ $re ]]; then
        base="${BASH_REMATCH[1]//\\//}"
        while [[ $base == */ ]]; do base="${base%/}"; done
        base="${base##*/}"
        case "$base" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac
        [[ $alvo == *"$base"* ]] && return 1
      elif [[ $line == *path*=* ]]; then
        return 1
      elif [ "$ed" -eq 1 ]; then
        line="${line#$'\357\273\277'}"; line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
        case "$line" in
          ''|'#'*) ;;
          '@{'|'Repos = @(') abre=$((abre + 1)) ;;
          '}'|')') fecha=$((fecha + 1)) ;;
          *) [[ $line =~ ^(Name|Url|Reason)[[:space:]]*=[[:space:]]*$q([^$q]|$q$q)*$q$ ]] || return 1 ;;
        esac
      fi
    done < "$reg"
    [ "$abre" -eq "$fecha" ] || return 1
  done
  return 0
}

main() {
  command -v jq >/dev/null 2>&1 || { _sdd_ask_degraded; exit 0; }

  # "Só espaço?" por padrão, nunca apagando os espaços com `//`: no bash 3.2 do macOS essa troca leva
  # ~19 s num texto de 5 KB, e aqui passa o conteúdo inteiro de cada arquivo gravado.
  local raw; raw="$(cat)" || exit 0
  [[ $raw != *[![:space:]]* ]] && exit 0

  local tool file_path command cwd shell=0 ps=0
  # Um jq so, campos separados por \x1f (como no destructive-guard.sh). O alvo vai por ULTIMO e fica com o resto.
  local us=$'\037'
  raw="$(printf '%s' "$raw" | jq -r '[.tool_name, .cwd,
      (if .tool_name == "Bash" or .tool_name == "PowerShell" then .tool_input.command? else .tool_input.file_path? end)]
    | map(. // "" | tostring) | join("\u001f")' 2>/dev/null)" || exit 0
  tool="${raw%%"$us"*}"; raw="${raw#*"$us"}"
  cwd="${raw%%"$us"*}"; raw="${raw#*"$us"}"
  # Bash/PowerShell: `permissions.ask Edit(...)` nao alcanca escrita via shell (medido).
  case "$tool" in Write|Edit) ;; Bash) shell=1 ;; PowerShell) shell=1; ps=1 ;; *) exit 0 ;; esac

  if [ "$shell" = 1 ]; then
    command="$raw"
    [[ $command != *[![:space:]]* ]] && exit 0
  else
    file_path="$raw"
    [[ $file_path != *[![:space:]]* ]] && exit 0
  fi

  [ -z "$cwd" ] && cwd="$(pwd)"

  # O registro mora na raiz do projeto; depois de um `cd` para dentro do repo complementar (o cwd do
  # shell persiste), a raiz so se acha pelo CLAUDE_PROJECT_DIR. Espelho do .ps1.
  local root="$cwd"
  [ ! -f "$root/.claude/complementary-repos.psd1" ] && [ -n "${CLAUDE_PROJECT_DIR-}" ] && root="$CLAUDE_PROJECT_DIR"
  local registry_path="$root/.claude/complementary-repos.psd1"
  [ -f "$registry_path" ] || exit 0   # nada registrado -> passthrough

  # Registro presente: monta a lista de paths protegidos (cache root + Path de cada entrada).
  # NAO usa `cd ... && pwd` para "resolver": no Git Bash/MSYS isso reescreve um path Windows
  # (C:\...) para a forma POSIX do mount (/c/... ou /tmp/...), que nao bate mais, em string, com
  # o file_path recebido do payload (sempre no estilo do host, Windows). Fica no MESMO espaco de
  # path do payload — normalize_path (barra+minusculo) ja basta para a comparacao de prefixo.
  local cache_root="$root/.claude/.cache/complementary-repos"
  local protected="$cache_root"
  local paths; paths="$(extract_registered_paths "$registry_path")"
  if [ -n "$paths" ]; then
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      [ -d "$p" ] && protected="$protected"$'\n'"$p"
    done <<< "$paths"
  fi

  if [ "$shell" = 1 ]; then
    local alvo
    if alvo="$(get_bash_protected_write "$command" "$cwd" "$protected" "${HOME-}" "$ps")"; then
      emit_decision "O comando escreve em '$alvo', que pertence a um repositorio complementar registrado (leitura-only). Confirme que quer mesmo escrever fora do projeto atual."
    fi
    exit 0
  fi

  # Resolve `..` como o ramo do shell faz; o que nao resolve (tem `$`) segue como veio.
  local target; target="$(resolve_cmd_path "$file_path" "$cwd" "${HOME-}")" || target="$file_path"
  if path_under_protected "$target" "$protected"; then
    emit_decision "O caminho '$file_path' pertence a um repositorio complementar registrado (leitura-only). Confirme que quer mesmo escrever fora do projeto atual."
    exit 0
  fi
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  if [ "${1-}" = "--gate" ]; then payload_is_irrelevant "${2-}" && exit 3; exit 0; fi
  main
fi
