#!/usr/bin/env bash
# Fonte UNICA (shell) dos detectores destrutivos — espelho fiel de lib/destructive-patterns.ps1 (J5).
#
# So define funcoes (sem efeitos colaterais ao sourced; sem prompts, sem I/O, sem git/rede).
# Postura ask (educar, nao barrar): na duvida, pass. Paridade .ps1==.sh por destructive-guard.Tests.ps1;
# sob userland BSD (macOS) por tools/tests/secret-guard-sh.Tests.ps1.
#
# PORTABILIDADE (macOS: bash 3.2): nada de `local -` (bash >= 4.4). O sed e o grep BSD do macOS 15
# segmentam por `\n` e aceitam `\b` em -E como o GNU (medido no runner macos-15, 2026-09-10).

# PURA: divide o comando em segmentos por separadores de shell (1 por linha). Espelha Split-CommandSegment.
split_command_segment() {
  local s="${1-}"
  # Sem separador nao ha o que dividir. Com ele, o bash 4+ troca sem processo; no 3.2 essa troca e' cubica.
  case "$s" in *';'*|*'|'*|*'&&'*|*$'\r'*) ;; *) printf '%s' "$s"; return 0 ;; esac
  if [ "${BASH_VERSINFO[0]}" -ge 4 ] && [ "${#s}" -le 4096 ]; then
    s="${s//$'\r'/}"; s="${s//&&/$'\n'}"; s="${s//||/$'\n'}"; s="${s//;/$'\n'}"; s="${s//|/$'\n'}"
    printf '%s' "$s"; return 0
  fi
  printf '%s' "${1-}" | tr -d '\r' | sed -E 's/&&|\|\||;|\|/\n/g'
}

# PURA: `grep -qiE "$2"` em $1, sem subir o grep quando o bash ja sabe que nao casa: cada processo custa ~40 ms no
# MSYS, e quase todo comando nao casa com nada. O teste do bash e' mais frouxo (sem `\b`, e as classes negadas
# atravessam linha), entao so o "nao casou" vale; todo `^`/`$` da expressao precisa ter `\n` numa classe ao lado.
# Texto com acento ou grande vai direto ao grep.
guard_grep_i() {
  local bare had=0 rc
  case "$1" in
    *[![:ascii:]]*) ;;
    *) if [ "${#1}" -le 8192 ]; then
         bare="${2//\\b/}"
         shopt -q nocasematch && had=1
         shopt -s nocasematch
         [[ $1 =~ $bare ]]; rc=$?
         [ "$had" -eq 1 ] || shopt -u nocasematch
         [ "$rc" -eq 1 ] && return 1
       fi ;;
  esac
  printf '%s' "$1" | grep -qiE "$2"
}

# Nomes que os detectores (daqui e do secret-guard) procuram, sem diferenciar caixa. O bash 3.2 nao tem
# `(?i)`, e `shopt nocasematch` valeria para o resto do guard.
GUARD_NOMES='([Rr][Mm]|[Cc][Hh][Mm][Oo][Dd]|[Gg][Ii][Tt]|[Cc][Aa][Tt]|[Bb][Aa][Tt]|[Ll][Ee][Ss][Ss]|[Mm][Oo][Rr][Ee]|[Hh][Ee][Aa][Dd]|[Tt][Aa][Ii][Ll]|[Ss][Tt][Rr][Ii][Nn][Gg][Ss]|[Nn][Ll]|[Gg][Cc]|[Tt][Yy][Pp][Ee]|[Gg][Ee][Tt]-[Cc][Oo][Nn][Tt][Ee][Nn][Tt])'

# O que pode vir depois do `)` que fecha um subshell: nada, `&` ou redirecionamento.
GUARD_RE_FECHO='^([[:space:]]*(&|[0-9&]?[<>]+[&|]?[[:space:]]*[^[:space:]()<>&|]+))*[[:space:]]*$'

# PURA: ha `(rm`, `$(rm`, `` `rm ``, `\rm` ou `/bin/rm` no texto? Espelha Test-HasAltCommandForm. Recebe o texto
# SEM aspas (_GQ): a linha `(rm -rf /x)` dentro de uma mensagem de commit nao e' comando.
guard_has_alt_form() {
  local cam='/([^[:space:]"'\'';&|()`]*/)?'
  local re="(^|[[:space:];&|(\`])(\\\$?\\(|\`|\\\\|$cam)(\\\\|$cam)?$GUARD_NOMES([[:space:]]|\$)"
  [[ ${1-} =~ $re ]]
}

# PURA: o segmento com o nome do comando na forma que os detectores conhecem. Espelha ConvertTo-GuardSegment.
# $2=1 (guard_has_alt_form): na posicao de comando, tira `(`/`$(`/crase, a `\` de escape de alias e o
# caminho absoluto. Sempre: `RM`/`GIT` viram minuscula (no APFS executam) e sai o `)` que sobra no fim,
# mesmo com redirecionamento depois dele: `(cd x && git restore .) 2>&1`. Em _GS.
guard_norm_segment() {
  local s="${1-}" pre="" rest tok nome ini=1 wrap=0 flag=0 abriu=0 crase=0 fe
  local re_nome="^$GUARD_NOMES\$" re_asg='^[A-Za-z_][A-Za-z0-9_]*='
  local re_caixa='^(.*[[:space:]])?(R[Mm]|[Rr]M|G[Ii][Tt]|[Gg]I[Tt]|[Gg][Ii]T|C[Hh][Mm][Oo][Dd]|[Cc]H[Mm][Oo][Dd]|[Cc][Hh]M[Oo][Dd]|[Cc][Hh][Mm]O[Dd]|[Cc][Hh][Mm][Oo]D)([[:space:]].*)?$'
  if [ "${2-0}" -eq 1 ]; then
    rest="$s"
    while [ -n "$rest" ]; do
      tok="${rest%%[![:space:]]*}"; pre="$pre$tok"; rest="${rest#"$tok"}"
      if [ "$ini" -eq 1 ]; then
        case "$rest" in
          '$('*) rest="${rest#??}"; pre="$pre "; abriu=1; continue ;;
          '('*)  rest="${rest#?}"; pre="$pre "; abriu=1; continue ;;
          '`'*)  rest="${rest#?}"; pre="$pre "; abriu=1; crase=1; continue ;;
        esac
      fi
      tok="${rest%%[[:space:]]*}"
      [ -n "$tok" ] || break
      nome="${tok#\\}"
      case "$nome" in *\"*|*\'*) ;; /*) nome="${nome##*/}" ;; esac
      if [[ $nome =~ $re_nome ]]; then
        # Nome puro depois de flag e' valor (`sudo -u git /bin/rm …`); senao, e' o comando.
        if [ "$nome" != "$tok" ] || [ "$flag" -eq 0 ]; then
          if [ "$nome" != "$tok" ] || [ "$abriu" -eq 1 ]; then s="$pre$nome${rest#"$tok"}"; fi
          break
        fi
      fi
      if [ "$ini" -eq 1 ] && [[ $tok =~ $re_asg ]]; then :
      else
        case "$tok" in
          then|do|else|elif|if|while|until|'!'|'{') ;;
          sudo|doas|env|command|builtin|exec|nohup|time|nice|ionice|timeout|stdbuf|xargs|/*/sudo|/*/env|/*/xargs) wrap=1 ;;
          -*) [ "$wrap" -eq 1 ] || break; flag=1; pre="$pre$tok"; rest="${rest#"$tok"}"; continue ;;
          [0-9]*) [ "$wrap" -eq 1 ] || break ;;
          *) [ "$flag" -eq 1 ] || break; ini=0 ;;  # valor da flag anterior; outro comando encerra
        esac
      fi
      flag=0; pre="$pre$tok"; rest="${rest#"$tok"}"
    done
  fi
  while [[ $s =~ $re_caixa ]]; do
    pre="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[3]}"; _guard_lower "${BASH_REMATCH[2]}"; s="$pre$_GL$rest"
  done
  case "$s" in
    *')'*|*'`'*)
      s="${s%"${s##*[![:space:]]}"}"
      if [ "$crase" -eq 1 ]; then s="${s%\`}"; fi
      # Conta com `#`, sem fork: `${s//[^(]/}` e' cubico no bash 3.2 e estoura o prazo do hook com poucos KB.
      fe=0
      if [[ ${s##*)} =~ $GUARD_RE_FECHO ]]; then
        tok="$s"; while [[ $tok == *')'* ]]; do tok="${tok#*)}"; fe=$((fe + 1)); done
        tok="$s"; while [[ $tok == *'('* ]]; do tok="${tok#*(}"; fe=$((fe - 1)); done
      fi
      while [ "$fe" -gt 0 ] && [[ ${s##*)} =~ $GUARD_RE_FECHO ]]; do
        rest="${s##*)}"; s="${s%)*}"; s="${s%"${s##*[![:space:]]}"}${rest:+ $rest}"; fe=$((fe - 1))
      done ;;
  esac
  _GS="$s"
}

# PURA: o segmento fecha o subshell? `(cd T && ls) 2>&1; git clean -fd` ja roda fora de T.
guard_closes_subshell() { [[ $1 == *')'* ]] && [[ ${1##*)} =~ $GUARD_RE_FECHO ]]; }

# PURA: os comandos que um shell filho executa: o texto de `bash -c "…"`/`eval "…"` -> _GI (array). Espelha
# Get-GuardInnerCommand. Le da esquerda para a direita e consome string citada, `\x` e comentario, para nao
# achar `bash -c` dentro de mensagem de commit; corpo de heredoc que e' dado sai antes. rc 1 = nenhum. So o
# secret-guard usa: a decisao destrutiva precisa do `cd` e das variaveis de antes (guard_shell_c_bodies).
guard_inner_commands() {
  local rest="$GUARD_NL${1-}" m n pre q a=$'\002' bs='\' dq='"' cr='`' ci='$'
  # `\` + quebra de linha separa palavra como um espaco (`bash -c \`), e nao consome o `bash` que vem depois.
  local esp="([[:space:]]|\\\\$GUARD_NL)+"
  local re_pre='[[:space:];&|(`](([^[:space:]"'\'']*/)?(ba|z|k|da)?sh('"$esp"'(-[A-Za-z]*o[[:space:]]+[a-z]+|-[^[:space:]"'\'']+))*'"$esp"'-[A-Za-z]*c[A-Za-z]*|eval)'"$esp"'[$]?'
  local re_tem="$re_pre[\"']"
  local re="($re_pre)?(\"([^\"\\\\]|\\\\.)*\"|'[^']*')|\\\\[^$GUARD_NL]|[[:space:];&|(]#[^$GUARD_NL]*"
  _GI=()
  [[ $rest =~ $re_tem ]] || return 1
  remove_heredoc_bodies "$rest"; rest="$_GH"
  while [[ $rest =~ $re ]]; do
    m="${BASH_REMATCH[0]}"; pre="${BASH_REMATCH[1]}"; q="${BASH_REMATCH[10]}"
    # Corta por posicao: `${rest#*"$m"}` e' quadratico no bash 3.2.
    n="${rest%%"$m"*}"; rest="${rest:$((${#n} + ${#m}))}"
    if [ -n "$pre" ]; then
      case "$q" in
        \"*)
          q="${q#?}"; q="${q%?}"
          q=${q//"$bs$bs"/"$a"}; q=${q//"$bs$dq"/"$dq"}; q=${q//"$bs$ci"/"$ci"}; q=${q//"$bs$cr"/"$cr"}; q=${q//"$a"/"$bs"} ;;
        *) q="${q#?}"; q="${q%?}" ;;
      esac
      _GI[${#_GI[@]}]="$q"
    fi
  done
  [ "${#_GI[@]}" -gt 0 ]
}

# PURA: o comando e os internos dele, ate 3 niveis -> _GC (array). Espelha Get-GuardCommandList (secret-guard).
guard_command_list() {
  local ini=0 fim nivel
  _GC=("${1-}")
  for nivel in 1 2 3; do
    fim=${#_GC[@]}
    while [ "$ini" -lt "$fim" ]; do
      guard_inner_commands "${_GC[$ini]}" && _GC=("${_GC[@]}" "${_GI[@]}")
      ini=$((ini + 1))
    done
    [ "${#_GC[@]}" -gt "$fim" ] || return 0
  done
}

# Casados no proprio bash: um `grep` por segmento estourava o prazo do hook em comando longo, e ai' passa tudo.
_GUARD_RE_RM='(^|[[:space:]])rm([[:space:]]|$)'
_GUARD_RE_GIT='(^|[[:space:]])git([[:space:]]|$)'
_GUARD_RE_CHMOD='(^|[[:space:]])chmod([[:space:]]|$)'

# PURA: o segmento e' um `rm` recursivo E force? Espelha Test-IsDestructiveRm.
is_destructive_rm() {
  local seg="${1-}" tok has_rec=0 has_force=0
  [[ $seg != *[![:space:]]* ]] && return 1
  [[ $seg =~ $_GUARD_RE_RM ]] || return 1
  for tok in $seg; do
    case "$tok" in
      --recursive) has_rec=1 ;;
      --force) has_force=1 ;;
      -[A-Za-z]*)
        case "$tok" in *[rR]*) has_rec=1 ;; esac
        case "$tok" in *f*) has_force=1 ;; esac
        ;;
    esac
  done
  [ "$has_rec" -eq 1 ] && [ "$has_force" -eq 1 ]
}

# PURA: alvos (tokens nao-flag) de um segmento `rm`, 1 por linha. Espelha Get-RmTarget.
rm_targets() {
  local seg="${1-}" tok seen=0 skip=0
  for tok in $seg; do
    if [ "$seen" -eq 0 ]; then
      [ "$tok" = "rm" ] && seen=1
      continue
    fi
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$tok" in -*) continue ;; esac
    if _guard_is_redirect "$tok"; then _guard_redirect_bare "$tok" && skip=1; continue; fi
    printf '%s\n' "$tok"
  done
}

# PURA: token e' redirecao (`>`, `2>`, `>/dev/null`, `&>x`)? Espelha Test-IsGuardRedirect.
_guard_is_redirect() {
  case "${1-}" in '<'*|'>'*|'&>'*|[0-9]'<'*|[0-9]'>'*|[0-9][0-9]'<'*|[0-9][0-9]'>'*) return 0 ;; esac
  return 1
}
# operador SOLTO (o arquivo vem no token seguinte)?
_guard_redirect_bare() {
  [[ ${1-} =~ ^([0-9]*[\<\>]{1,2}|\&\>{1,2})$ ]]
}

# --- GUARD_RM_ESCOPO: contexto por parametro (cwd/temp/home/TEMP-TMP-TMPDIR), lib continua pura ---
# Os globais abaixo sao o "parametro" (bash 3.2 nao tem array associativo nem passa estrutura):
# _destructive_decision os preenche a partir dos argumentos; ninguem mais escreve neles.
#   GUARD_ROOTS    raizes seguras normalizadas, 1 por linha (guard_safe_roots)
#   GUARD_VARS     NOME<TAB>valor, 1 por linha; valor \001 = conhecido como NAO resolvivel
#   GUARD_ENVVARS  NOME<TAB>valor de TEMP/TMP/TMPDIR do env do HOOK
#   GUARD_POISON   nomes envenenados, 1 por linha; '*' = nada se resolve
GUARD_TAB="$(printf '\t')"
GUARD_UNK="$(printf '\001')"
GUARD_NL='
'

# Maiuscula de UMA letra, sem subshell (fork e' caro no MSYS). Resultado em _GU.
# Sem faixa `[a-z]`: no bash 3.2 ela segue a colacao do locale e pode casar maiuscula.
GUARD_LC=abcdefghijklmnopqrstuvwxyz
GUARD_UC=ABCDEFGHIJKLMNOPQRSTUVWXYZ
_guard_upper1() {
  local pre
  case "$GUARD_LC" in
    *"$1"*) pre="${GUARD_LC%%"$1"*}"; _GU="${GUARD_UC:${#pre}:1}" ;;
    *) _GU="$1" ;;
  esac
}

# Minuscula da string inteira, sem fork (`tr` custa um processo por chamada no MSYS). Em _GL.
_guard_lower() {
  local s="${1-}" out="" c pre
  while [ -n "$s" ]; do
    c="${s:0:1}"; s="${s:1}"
    case "$GUARD_UC" in *"$c"*) pre="${GUARD_UC%%"$c"*}"; c="${GUARD_LC:${#pre}:1}" ;; esac
    out="$out$c"
  done
  _GL="$out"
}

# PURA: normaliza caminho (D7). Espelha ConvertTo-GuardPath. Resultado em _GP.
guard_norm_path() {
  local p="${1-}" re_msys='^/([A-Za-z])(/|$)' re_drv='^([a-z]):'
  p="${p//\"/}"; p="${p//\'/}"; p="${p//\\//}"
  p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
  if [[ $p =~ $re_msys ]]; then _guard_upper1 "${BASH_REMATCH[1]}"; p="$_GU:${p:2}"; fi
  if [[ $p =~ $re_drv ]]; then _guard_upper1 "${BASH_REMATCH[1]}"; p="$_GU${p:1}"; fi
  while [[ $p == *//* ]]; do p="${p//\/\//\/}"; done
  case "$p" in [A-Z]:) p="$p/" ;; esac
  if [ "${#p}" -gt 1 ]; then
    case "$p" in
      [A-Z]:/) ;;
      */) while [ "${#p}" -gt 1 ] && [[ $p == */ ]] && [[ ! $p =~ ^[A-Z]:/$ ]]; do p="${p%/}"; done ;;
    esac
  fi
  _GP="$p"
}

# PURA: chave de comparacao (drive Windows e, com GUARD_SEM_CAIXA=1, o APFS do macOS: sem caixa).
# Espelha Get-GuardPathKey. Resultado em _GK.
guard_path_key() {
  if [ "${GUARD_SEM_CAIXA:-0}" = 1 ]; then _guard_lower "${1-}"; _GK="$_GL"; return 0; fi
  case "${1-}" in
    [A-Za-z]:*) _guard_lower "$1"; _GK="$_GL" ;;
    *) _GK="${1-}" ;;
  esac
}

# PURA: raizes seguras (D8). $1=cwd $2=home $3..=temps. Espelha Get-SafeRoot. Preenche GUARD_ROOTS.
guard_safe_roots() {
  local cwd="${1-}" home="${2-}" c r k hk=""
  shift 2 2>/dev/null || shift $#
  GUARD_ROOTS=""
  if [ -n "$home" ]; then guard_norm_path "$home"; guard_path_key "$_GP"; hk="$_GK"; fi
  for c in "$cwd" "$@"; do
    [[ $c == *[![:space:]]* ]] || continue
    guard_norm_path "$c"; r="$_GP"
    case "$r" in /*|[A-Z]:/*) ;; *) continue ;; esac
    case "$r" in /|[A-Z]:/) continue ;; esac
    [[ $r =~ (^|/)\.\.(/|$) ]] && continue
    guard_path_key "$r"; k="$_GK"
    if [ -n "$hk" ]; then
      [ "$k" = "$hk" ] && continue
      case "$hk" in "$k"/*) continue ;; esac
    fi
    GUARD_ROOTS="${GUARD_ROOTS}${r}${GUARD_NL}"
  done
}

# Calcula GUARD_ROOTS na 1a vez que um alvo absoluto aparece (o comum e' nao aparecer).
_guard_ensure_roots() {
  [ "${GUARD_ROOTS_READY-0}" -eq 1 ] && return 0
  local IFS="$GUARD_NL"
  # shellcheck disable=SC2086  # a lista de temps e' separada por linha de proposito
  guard_safe_roots "${GUARD_CTX_CWD-}" "${GUARD_CTX_HOME-}" ${GUARD_CTX_TEMPS-}
  GUARD_ROOTS_READY=1
}

# PURA: descendente ESTRITO de alguma raiz de GUARD_ROOTS? Espelha Test-IsUnderSafeRoot.
guard_under_root() {
  local p="${1-}" k r rk
  [ -n "$p" ] && [ -n "$GUARD_ROOTS" ] || return 1
  guard_path_key "$p"; k="$_GK"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    guard_path_key "$r"; rk="$_GK"
    case "$k" in "$rk"/*) return 0 ;; esac
  done <<< "$GUARD_ROOTS"
  return 1
}

# PURA: var nao resolvida DEPOIS de prefixo seguro (`$SP/ab08/$arm`)? Espelha Test-IsSafeVarSuffix.
guard_safe_var_suffix() {
  local u="${1-}" pre dir n
  u="${u//\"/}"; u="${u//\'/}"; u="${u//\\//}"
  u="${u#"${u%%[![:space:]]*}"}"; u="${u%"${u##*[![:space:]]}"}"
  pre="${u%%\$*}"
  [ "$pre" != "$u" ] && [ -n "$pre" ] || return 1
  case "$u" in *..*|*'~'*) return 1 ;; esac
  case "$pre" in */*) ;; *) return 1 ;; esac
  dir="${pre%/*}"
  [ -n "$dir" ] || return 1
  case "$dir" in *'*'*|*'?'*|*'['*) return 1 ;; esac
  case "$dir" in
    /*|[A-Za-z]:*)
      guard_norm_path "$dir"; n="$_GP"
      _guard_ensure_roots
      guard_under_root "$n"; return $? ;;
  esac
  case "$dir" in .|./|'*'*) return 1 ;; esac
  return 0
}

# PURA: o token e' UMA variavel pura (`$X`, `"$X"`, `${X}`) fora das que apontam p/ diretorio conhecido?
# Espelha Get-PureVarName (GUARD_MENOS_PEDIDOS). Seta _GPV com o nome; retorna 0 se for pura.
guard_pure_var() {
  local t="${1-}" n lc re1='^\$\{([A-Za-z_][A-Za-z0-9_]*)\}$' re2='^\$([A-Za-z_][A-Za-z0-9_]*)$'
  t="${t//\"/}"; t="${t//\'/}"
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  if [[ $t =~ $re1 ]]; then n="${BASH_REMATCH[1]}"
  elif [[ $t =~ $re2 ]]; then n="${BASH_REMATCH[1]}"
  else return 1; fi
  _guard_lower "$n"; lc="$_GL"
  case "$lc" in
    home|pwd|oldpwd|path|root|systemroot|systemdrive|windir|programfiles|programdata|programw6432|appdata|localappdata|userprofile|homedrive|homepath|onedrive*|public|allusersprofile|commonprogram*|temp|tmp|tmpdir|xdg_*|claude_project_dir|github_workspace|gopath|virtual_env|shell|*_home|*_root) return 1 ;;
  esac
  _GPV="$n"
  return 0
}

# PURA: o comando (re)define o nome por QUALQUER caminho? Espelha Test-GuardNameDefined. Var pura que o
# comando NUNCA define vem de fora (env/argumento) e, vazia, vira `rm -rf ""` (erro). Definida aqui e nao
# resolvida (`S=$(x)`, laco) pode ser `/`: segue `ask`. GUARD_POISON `*` = nao da para afirmar nada.
guard_name_defined() {
  local text="${1-}" name="${2-}" re_decl='read|mapfile|getopts|declare|local|typeset|export|unset'
  [ "$GUARD_POISON" = '*' ] && return 0
  _guard_is_poisoned "$name" && return 0
  # Cada `case` so evita um grep que nao teria o que achar.
  case "$text" in *"$name"=*|*"$name"+=*) printf '%s\n' "$text" | grep -qE "(^|[^A-Za-z0-9_\$-])${name}\+?=" && return 0 ;; esac
  case "$text" in *"$name["*) printf '%s\n' "$text" | grep -qE "(^|[^A-Za-z0-9_\$-])${name}\[" && return 0 ;; esac
  [[ $text == *printf* ]] && printf '%s\n' "$text" | grep -qE "(^|[^A-Za-z0-9_])printf[[:space:]]+-v[[:space:]]*[\"']?${name}([^A-Za-z0-9_]|\$)" && return 0
  [[ $text == *for* || $text == *select* ]] && printf '%s\n' "$text" | grep -qE "(^|[^A-Za-z0-9_])(for|select)[[:space:]]+${name}([^A-Za-z0-9_]|\$)" && return 0
  [[ $text =~ $re_decl ]] && printf '%s\n' "$text" | grep -qE "(^|[^A-Za-z0-9_])(read|mapfile|readarray|getopts|declare|local|typeset|readonly|export|unset)([^;&|]*[^A-Za-z0-9_])?${name}([^A-Za-z0-9_]|\$)" && return 0
  return 1
}

# PURA: o alvo (ja expandido) e' "arriscado"? Espelha Test-IsRiskyTarget (usa GUARD_ROOTS).
is_risky_target() {
  local t="${1-}" n u re_up='/\.\.(/|$)'
  t="${t//\"/}"; t="${t//\'/}"
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  [ -z "$t" ] && return 1
  case "$t" in
    *'$'*) guard_safe_var_suffix "$t" && return 1; return 0 ;;   # var nao resolvida
    '~'*)  return 0 ;;   # home
  esac
  u="${t//\\//}"
  case "$u" in
    ..|../*) return 0 ;;                 # sobe da cwd — J6
  esac
  [[ $u =~ $re_up ]] && return 0         # /../ ou /.. no fim — ANTES da raiz (D10)
  case "$t" in
    '*'*) return 0 ;;    # glob amplo
    '.*') return 0 ;;    # glob .*
  esac
  case "$u" in
    /*|[A-Za-z]:*)
      guard_norm_path "$t"; n="$_GP"   # copia: _guard_ensure_roots reescreve _GP
      case "$n" in *'*'*|*'?'*|*'['*) return 0 ;; esac
      _guard_ensure_roots
      guard_under_root "$n" && return 1
      return 0 ;;
  esac
  return 1               # relativo-sob-cwd: ./build, build, node_modules, dist
}

# PURA: `$(mktemp -d)` / `$(mktemp -d -t NOME)` exatos (D6). Espelha Test-IsMktempTemp.
guard_is_mktemp() {
  local v="${1-}" re='^\$\(mktemp -d( -t [A-Za-z0-9._-]+)?\)$'
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  case "$v" in \"*\") v="${v#\"}"; v="${v%\"}" ;; esac
  [[ $v =~ $re ]]
}

# PURA: segmento e' UMA atribuicao limpa? (D4) Seta ASG_NAME/ASG_RAW. Espelha Get-LiteralAssignment.
guard_literal_assignment() {
  local seg="${1-}" re='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$' raw q=0
  [[ $seg =~ $re ]] || return 1
  ASG_NAME="${BASH_REMATCH[2]}"; raw="${BASH_REMATCH[3]}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  case "$raw" in
    \"*\") [[ ${raw:1:${#raw}-2} == *\"* ]] || q=1 ;;
    \'*\') [[ ${raw:1:${#raw}-2} == *\'* ]] || q=1 ;;
  esac
  [ "${#raw}" -lt 2 ] && q=0
  if [ "$q" -eq 0 ]; then
    if [[ $raw == *[[:space:]]* ]] && ! guard_is_mktemp "$raw"; then return 1; fi
    case "$raw" in *\"*|*\'*) return 1 ;; esac
  fi
  ASG_RAW="$raw"
  return 0
}

# PURA: marca corpo de heredoc com '#HD '. Espelha ConvertTo-GuardAnalysisText. Resultado em _GA.
guard_analysis_text() {
  local cmd="${1-}" line tag="" out="" re='(^|[^<])<<-?[[:space:]]*(["'"'"']?)([A-Za-z_][A-Za-z0-9_]*)'
  case "$cmd" in *'<<'*) ;; *) _GA="$cmd"; return 0 ;; esac
  cmd="${cmd//$'\r'/}"
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$tag" ]; then
      out="${out}#HD ${line}${GUARD_NL}"
      local tl="${line#"${line%%[![:space:]]*}"}"; tl="${tl%"${tl##*[![:space:]]}"}"
      [ "$tl" = "$tag" ] && tag=""
      continue
    fi
    out="${out}${line}${GUARD_NL}"
    if [[ $line =~ $re ]]; then
      # a aspa de abertura precisa fechar igual (o \1 do .ps1)
      tag="${BASH_REMATCH[3]}"
      if [ -n "${BASH_REMATCH[2]}" ]; then
        case "$line" in *"<<"*"${BASH_REMATCH[2]}${tag}${BASH_REMATCH[2]}"*) ;; *) tag="" ;; esac
      fi
    fi
  done <<< "$cmd"
  _GA="${out%$GUARD_NL}"
}

# PURA: nomes envenenados (o guard nao acompanha a redefinicao). Espelha Get-GuardPoisonedName.
# Preenche GUARD_POISON. Recebe o texto ja marcado por guard_analysis_text.
guard_poisoned_names() {
  local cmd="${1-}" seg line qs="" ch i in_s=0 in_d=0 rest="" esc=0
  local re_decl='read|mapfile|getopts|declare|local|typeset|export|unset'
  GUARD_POISON=""
  [ -z "$cmd" ] && return 0
  if guard_grep_i "$cmd" '(^|[[:space:];&|(])(eval|source)[[:space:]]' \
     || { [[ $cmd == *.[[:space:]]* ]] && printf '%s\n' "$cmd" | grep -qE '(^|[;&|(])[[:space:]]*\.[[:space:]]+[^[:space:]]'; }; then
    GUARD_POISON='*'; return 0
  fi
  # aspas atravessando linha fora de heredoc: so as aspas e as quebras importam (1 fork: tr)
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '#HD '*) continue ;; esac
    qs="${qs}${line}${GUARD_NL}"
  done <<< "$cmd"
  # `\"` / `\'` / `\` fora de aspas simples: o proximo caractere e' LITERAL (GUARD_MENOS_PEDIDOS).
  # Por isso a contra-barra tambem sobrevive ao tr; o `esc` zera a cada linha, como no .ps1.
  case "$qs" in *[\"\']*) qs="$(printf '%s' "$qs" | tr -cd "\"'\\\\\n")" ;; *) qs="" ;; esac   # sem aspa, nada abre
  i=0
  while [ "$i" -lt "${#qs}" ]; do
    ch="${qs:$i:1}"
    if [ "$esc" -eq 1 ]; then esc=0
    elif [ "$ch" = "\\" ] && [ "$in_s" -eq 0 ]; then esc=1
    elif [ "$ch" = "'" ] && [ "$in_d" -eq 0 ]; then in_s=$((1 - in_s))
    elif [ "$ch" = '"' ] && [ "$in_s" -eq 0 ]; then in_d=$((1 - in_d))
    elif [ "$ch" = "$GUARD_NL" ] && { [ "$in_s" -eq 1 ] || [ "$in_d" -eq 1 ]; }; then GUARD_POISON='*'; return 0
    fi
    i=$((i + 1))
  done
  # segmentos que NAO sao atribuicao limpa
  while IFS= read -r seg; do
    guard_literal_assignment "$seg" && continue
    rest="${rest}${seg}${GUARD_NL}"
  done <<< "$(split_command_segment "$cmd")"
  # Aqui dentro so `[[ ]]`: o bash 3.2 le o `)` de um `case` como o fim do `$( )`.
  GUARD_POISON="$(
    {
      [[ $cmd == *'${'*=* ]] && printf '%s' "$cmd" | grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*:?=' | sed -E 's/^\$\{//; s/:?=$//'
      [[ $rest == *=* ]] && printf '%s' "$rest" | grep -oE '(^|[^A-Za-z0-9_$])[A-Za-z_][A-Za-z0-9_]*\+?=' | sed -E 's/^[^A-Za-z_]//; s/\+?=$//'
      [[ $rest == *for* || $rest == *select* ]] && printf '%s' "$rest" | grep -oE '(^|[^A-Za-z0-9_])(for|select)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' | sed -E 's/.*[[:space:]]//'
      [[ $rest =~ $re_decl ]] && printf '%s' "$rest" | grep -oE '(^|[^A-Za-z0-9_])(read|mapfile|readarray|getopts|declare|local|typeset|readonly|export|unset)([^A-Za-z0-9_].*)?$' \
        | sed -E 's/^[^A-Za-z0-9_]?(read|mapfile|readarray|getopts|declare|local|typeset|readonly|export|unset)//' | grep -oE '[A-Za-z_][A-Za-z0-9_]*'
    } 2>/dev/null
  )${GUARD_NL}"
}

# consulta em lista NOME<TAB>valor. Seta _GV; retorna 0 achou, 1 nao achou.
_guard_lookup() {
  local name="$1" list="$2" l
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    if [ "${l%%"$GUARD_TAB"*}" = "$name" ]; then _GV="${l#*"$GUARD_TAB"}"; return 0; fi
  done <<< "$list"
  return 1
}

_guard_is_poisoned() {
  case "$GUARD_NL$GUARD_POISON" in *"$GUARD_NL$1$GUARD_NL"*) return 0 ;; esac
  return 1
}

# PURA: troca $X/${X} pelo valor conhecido (D3/D5). Espelha Expand-GuardVariable. Resultado em _GE.
guard_expand() {
  local rest="${1-}" out="" m name pre rep re='\$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)'
  if [[ $rest != *'$'* ]] || [ "$GUARD_POISON" = '*' ]; then _GE="$rest"; return 0; fi
  # PID/aleatorio so acrescentam digitos (DESTRUCTIVE_GUARD_AFROUXA). Espelha o Replace do .ps1.
  local re_pid='^(.*)\$(RANDOM|BASHPID|PPID)([^A-Za-z0-9_].*)?$'
  rest="${rest//\$\$/0}"; rest="${rest//\$\{RANDOM\}/0}"; rest="${rest//\$\{BASHPID\}/0}"; rest="${rest//\$\{PPID\}/0}"
  while [[ $rest =~ $re_pid ]]; do rest="${BASH_REMATCH[1]}0${BASH_REMATCH[3]}"; done
  if [[ $rest != *'$'* ]]; then _GE="$rest"; return 0; fi
  # `${X:?}` e' `${X}` que nunca chega vazio.
  local re_req='^(.*[$][{][A-Za-z_][A-Za-z0-9_]*):[?][^}]*[}](.*)$'
  while [[ $rest =~ $re_req ]]; do rest="${BASH_REMATCH[1]}"'}'"${BASH_REMATCH[2]}"; done
  while [[ $rest =~ $re ]]; do
    m="${BASH_REMATCH[0]}"; name="${BASH_REMATCH[1]}"; name="${name#\{}"; name="${name%\}}"
    pre="${rest%%"$m"*}"
    rep="$m"
    if ! _guard_is_poisoned "$name"; then
      if _guard_lookup "$name" "$GUARD_VARS"; then
        [ "$_GV" != "$GUARD_UNK" ] && rep="$_GV"
      elif _guard_lookup "$name" "$GUARD_ENVVARS" && [ -n "$_GV" ]; then
        rep="$_GV"
      fi
    fi
    out="${out}${pre}${rep}"
    rest="${rest#*"$m"}"
  done
  _GE="${out}${rest}"
}

_guard_set_var() {
  local name="$1" val="$2" l new=""
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    [ "${l%%"$GUARD_TAB"*}" = "$name" ] && continue
    new="${new}${l}${GUARD_NL}"
  done <<< "$GUARD_VARS"
  GUARD_VARS="${new}${name}${GUARD_TAB}${val}${GUARD_NL}"
}

# PURA: o segmento e' um `git` que apaga trabalho nao-commitado (working-tree/stash)? Espelha Test-IsDestructiveGit (J6).
# $2=1: ha comando interno. O `-fd"` que fecha a string dele ja foi decidido na pasta certa, e aqui nao conta.
is_destructive_git() {
  local seg="${1-}" tok sub="" stage=0 skipval=0
  local has_force=0 has_dry=0 has_staged=0 has_worktree=0 has_ddash=0 has_dot=0 has_broad=0 stash_first="" bt
  [[ $seg =~ $_GUARD_RE_GIT ]] || return 1
  for tok in $seg; do
    case "$stage" in
      0) [ "$tok" = "git" ] && stage=1 ;;
      1)
        # `git -C X clean -fdx`: o X nao e' o subcomando. Espelha o $skipVal do .ps1.
        if [ "$skipval" -eq 1 ]; then skipval=0; continue; fi
        case "$tok" in -C|-c|--git-dir|--work-tree|--namespace|--config-env) skipval=1; continue ;; esac
        case "$tok" in -*) : ;; *) sub="$tok"; stage=2 ;; esac ;;   # flags globais ignoradas
      2)
        case "$tok" in
          --force)        has_force=1 ;;
          --dry-run)      has_dry=1 ;;
          --staged|-S)    has_staged=1 ;;
          --worktree|-W)  has_worktree=1 ;;
          --)             has_ddash=1 ;;
          .)              has_dot=1 ;;
          -[A-Za-z]*)
            if [ "${2:-0}" -eq 1 ]; then case "$tok" in *\"|*\') continue ;; esac; fi
            case "$tok" in *f*) has_force=1 ;; esac
            case "$tok" in *n*) has_dry=1 ;; esac
            ;;
        esac
        # pathspec AMPLO (`.`, `..`, glob, diretorio, `:/`)? Espelha Test-IsBroadPathspec.
        bt="${tok//\"/}"; bt="${bt//\'/}"
        case "$bt" in
          --pathspec-from-file*) has_broad=1 ;;
          -*) : ;;
          .|..|*'*'*|*'?'*|*'['*|*/|*\\|:*|*'$'*|*'`'*|*'{'*|/*|'~'*|[A-Za-z]:*) has_broad=1 ;;
        esac
        if [ -z "$stash_first" ]; then
          case "$tok" in -*) : ;; *) stash_first="$tok" ;; esac
        fi
        ;;
    esac
  done
  [ -n "$sub" ] || return 1
  case " $seg " in *[[:space:]]xargs[[:space:]]*) has_broad=1 ;; esac   # `... | xargs git checkout --`
  case "$sub" in
    clean)    [ "$has_force" -eq 1 ] && [ "$has_dry" -eq 0 ] && return 0 ;;
    restore)  { [ "$has_staged" -eq 0 ] || [ "$has_worktree" -eq 1 ]; } && [ "$has_broad" -eq 1 ] && return 0 ;;
    checkout) { [ "$has_ddash" -eq 1 ] || [ "$has_dot" -eq 1 ]; } && [ "$has_broad" -eq 1 ] && return 0 ;;
    stash)    { [ "$stash_first" = "drop" ] || [ "$stash_first" = "clear" ]; } && return 0 ;;
  esac
  return 1
}

# PURA: `git worktree remove` com --force -> 0 e o alvo em _GW ('' = ilegivel). Espelha Get-ForcedWorktreeTarget.
# Sem --force o proprio git recusa worktree com mudanca; com ele, o nao-commitado some (2026-12-24).
guard_forced_worktree() {
  local tok args force=1 alvo="" re_f='^(--force|-f+)$' re_q="[\"'\$\`~*?{]"
  local re='(^|[[:space:]])git([[:space:]]+(-[Cc]|--git-dir|--work-tree|--namespace|--config-env)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+worktree[[:space:]]+remove[[:space:]]+(.+)$'
  _GW=""
  [[ ${1-} =~ $re ]] || return 1
  args="${BASH_REMATCH[4]}"
  for tok in $args; do
    if [[ $tok =~ $re_f ]]; then force=0; continue; fi
    case "$tok" in -*) continue ;; esac
    [ -n "$alvo" ] && continue
    while [[ $tok == *')' ]]; do tok="${tok%)}"; done
    alvo="$tok"
  done
  [ "$force" -eq 0 ] || return 1
  case "$alvo" in
    \"*\") alvo="${alvo#\"}"; alvo="${alvo%\"}" ;;
    \'*\') alvo="${alvo#\'}"; alvo="${alvo%\'}" ;;
  esac
  [[ $alvo =~ $re_q ]] || _GW="$alvo"     # aspas partidas (espaco no caminho), variavel, glob
  return 0
}

# I/O (so leitura): o worktree esta limpo? Duvida (nao existe, git falhou) = 1. Espelha Test-WorktreeIsClean.
guard_worktree_is_clean() {
  local base="${1-}" t="${2-}" out
  [ -n "$t" ] || return 1
  t="${t//\\//}"
  case "$t" in
    /*|[A-Za-z]:*) guard_norm_path "$t"; t="$_GP" ;;
    *) [ -n "$base" ] || return 1; t="${base%/}/$t" ;;
  esac
  # Prefixo nao vazio = pasta dentro de OUTRO repositorio: o status nao falaria deste worktree.
  out="$(git -C "$t" rev-parse --show-prefix 2>/dev/null)" || return 1
  [ -z "$out" ] || return 1
  out="$(git -C "$t" status --porcelain --untracked-files=normal 2>/dev/null)" || return 1
  [ -z "$out" ]
}

# PURA: o segmento e' um `chmod` recursivo com modo perigoso? Espelha Test-IsRiskyChmod.
is_risky_chmod() {
  local seg="${1-}" tok has_rec=0 has_mode=0
  [[ $seg =~ $_GUARD_RE_CHMOD ]] || return 1
  for tok in $seg; do
    case "$tok" in
      --recursive) has_rec=1 ;;
      -*R*) has_rec=1 ;;
    esac
    case "$tok" in
      777|666|000|a+rwx) has_mode=1 ;;
    esac
  done
  [ "$has_rec" -eq 1 ] && [ "$has_mode" -eq 1 ]
}

# PURA: `git checkout`/`switch` que descarta o working tree por FLAG (`-f`, `--force`,
# `--discard-changes`)? Espelha Test-IsForcedGit (GUARD_EQUIVALENTES_DESTRUTIVOS).
is_forced_git() {
  local tok args forced=1 ddash=0 re_f='^(--force|--discard-changes|-[qldm]?f[A-Za-z]*)$'
  local re='(^|[[:space:]])git([[:space:]]+(-[Cc]|--git-dir|--work-tree|--namespace|--config-env)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+(checkout|switch)[[:space:]]+(.+)$'
  [[ ${1-} =~ $re ]] || return 1
  args="${BASH_REMATCH[5]}"
  for tok in $args; do
    [ "$ddash" -eq 1 ] && return 1          # ha caminho depois do `--`
    if [ "$tok" = "--" ]; then ddash=1; continue; fi
    tok="${tok//\"/}"; tok="${tok//\'/}"
    [[ $tok =~ $re_f ]] && forced=0         # `-bfix`/`-cfix`: o `f` e' o nome da branch
  done
  return "$forced"
}

# PURA: `chmod` recursivo com modo IGUAL a 777/666/000 em outra grafia (`0777`, `ugo+rwx`, `a=rw`)?
# Espelha Test-IsEquivalentChmod (GUARD_EQUIVALENTES_DESTRUTIVOS).
is_equivalent_chmod() {
  local tok args rec=0 mode="" who op perm re='(^|[[:space:]])chmod[[:space:]]+(.+)$'
  local re_r='^(--recursive|-[A-Za-z]*R[A-Za-z]*)$' re_o='^0*(777|666|0)$' re_s='^([ugoa]+)([-+=])([rwx]*)$'
  [[ ${1-} =~ $re ]] || return 1
  args="${BASH_REMATCH[2]}"
  for tok in $args; do
    if [[ $tok =~ $re_r ]]; then rec=1; continue; fi
    case "$tok" in -*) ;; *) [ -n "$mode" ] || mode="$tok" ;; esac
  done
  [ "$rec" -eq 1 ] || return 1
  [[ $mode =~ $re_o ]] && return 0
  [[ $mode =~ $re_s ]] || return 1
  who="${BASH_REMATCH[1]}"; op="${BASH_REMATCH[2]}"; perm="${BASH_REMATCH[3]}"
  case "$who" in *a*) ;; *) case "$who" in *u*) ;; *) return 1 ;; esac
    case "$who" in *g*) ;; *) return 1 ;; esac
    case "$who" in *o*) ;; *) return 1 ;; esac ;;
  esac
  [ "$op" = "=" ] && [ -z "$perm" ] && return 0
  case "$perm" in *r*) ;; *) return 1 ;; esac
  case "$perm" in *w*) ;; *) return 1 ;; esac
  case "$perm" in *x*) return 0 ;; esac
  [ "$op" = "=" ]
}

# PURA: alguma das formas acima e' COMANDO de fato (fora de aspas, heredoc e comentario)? Espelha
# Test-HasEquivalentForm. O filtro em regex evita os forks do split no comando comum.
has_equivalent_form() {
  local v="${1-}" seg
  local re_chmod='[Cc][Hh][Mm][Oo][Dd]'
  local re_g="(checkout|switch)[[:space:]]([^;&|$GUARD_NL]*[[:space:]])?[\"']?(-[qldm]?f|--force|--discard-changes)"
  local re_c="$re_chmod[[:space:]]([^;&|$GUARD_NL]*[[:space:]])?(0+|0*(777|666)|[ugoa]+[-+=][rwx]*)([[:space:]]|\$)"
  [[ $v =~ $re_g ]] || [[ $v =~ $re_c ]] || return 1
  while IFS= read -r seg; do
    guard_norm_segment "$seg" 1; seg="$_GS"
    if is_forced_git "$seg" || is_equivalent_chmod "$seg"; then return 0; fi
  done <<< "$(split_command_segment "$(printf '%s\n' "$v" | LC_ALL=C sed -E 's/(^|[[:space:]])#.*$//')")"
  return 1
}

# PURA: alvos de um `chmod` (nao-flag depois do MODO), 1 por linha. Espelha Get-ChmodTarget.
chmod_targets() {
  local seg="${1-}" tok seen=0 mode=0 skip=0
  for tok in $seg; do
    if [ "$seen" -eq 0 ]; then [ "$tok" = "chmod" ] && seen=1; continue; fi
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$tok" in -*) continue ;; esac
    if _guard_is_redirect "$tok"; then _guard_redirect_bare "$tok" && skip=1; continue; fi
    if [ "$mode" -eq 0 ]; then mode=1; continue; fi
    printf '%s\n' "$tok"
  done
}

# PURA: alvo de chmod arriscado? Igual ao rm, mais o proprio cwd (`.`). Espelha Test-IsRiskyChmodTarget.
is_risky_chmod_target() {
  local t="${1-}"
  t="${t//\"/}"; t="${t//\'/}"; t="${t//\\//}"
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  case "$t" in .|./) return 0 ;; esac
  is_risky_target "${1-}"
}

# PURA: alguma parte do comando EXECUTA uma string como codigo? Espelha Test-RunsStringAsCode.
guard_pipes_to_shell() {      # `| sh`, `| sudo bash`: o que chega pelo pipe e' codigo
  guard_grep_i "${1-}" '\|[[:space:]]*(sudo[[:space:]]+)?(sh|bash|zsh|ksh|dash|pwsh|powershell)([^[:alnum:]_.-]|$)'
}
runs_string_as_code() {
  local c="${1-}"
  [[ $c != *[![:space:]]* ]] && return 1
  guard_grep_i "$c" '(^|[[:space:];&|(])(eval|source)[[:space:]]' && return 0
  guard_grep_i "$c" '\b(sh|bash|zsh|ksh|dash|pwsh|powershell|python[0-9.]*|node|perl|ruby)\b[^|;&]*[[:space:]]-(c|command|e|ne|pe)\b' && return 0
  # `run.sh <<'EOF'` escreve um ARQUIVO .sh, nao executa um shell (GUARD_MENOS_PEDIDOS): `.`/`-`/alnum antes nao conta.
  guard_grep_i "$c" '(^|[^[:alnum:]_.-])(sh|bash|zsh|ksh|dash|pwsh|powershell)[[:space:]]*<<' && return 0
  guard_grep_i "$c" "\b(iex|invoke-expression)([[:space:]]*[(\"\`\$]|[[:space:]]+')" && return 0
  # Corpo de heredoc ENTREGUE a um shell por pipe (`cat <<EOF | bash`) ou a outra maquina (`ssh h <<EOF`)
  # tambem executa (GUARD_MENOS_PEDIDOS). Espelha os dois ultimos -match do .ps1.
  guard_pipes_to_shell "$c" && return 0
  guard_grep_i "$c" '(^|[^[:alnum:]_.-])(ssh|wsl)([^<]*)<<' && return 0
  return 1
}

# PURA: o comando sem o CORPO dos heredocs -> _GH. Espelha Remove-GuardHeredocBody (GUARD_MENOS_PEDIDOS).
# Aspas ficam (o alvo do `rm` mora nelas). So vale quando nada executa o corpo como codigo.
# Remove corpo, terminador E o operador `<<TAG` da abertura (operador orfao cegaria a 2a passada).
remove_heredoc_bodies() {
  local c="${1-}" line out="" tag="" q op pre piece fw body i n j end ok
  local re='(^|[^<])<<-?[[:space:]]*(["'"'"']?)([A-Za-z0-9_]+)(["'"'"']?)([[:space:]]|[;|&)<>]|$)'
  local -a lines ehmsg=0 rest
  case "$c" in *'<<'*) ;; *) _GH="$c"; return 0 ;; esac
  c="${c//$'\r'/}"
  lines=()
  while IFS= read -r line || [ -n "$line" ]; do lines[${#lines[@]}]="$line"; done <<< "$c"
  n=${#lines[@]}; i=0
  while [ "$i" -lt "$n" ]; do
    line="${lines[$i]}"
    if [[ $line =~ $re ]] && [ "${BASH_REMATCH[2]}" = "${BASH_REMATCH[4]}" ]; then
      q="${BASH_REMATCH[2]}"; tag="${BASH_REMATCH[3]}"
      # prefixo ate o `<<` que casou (nao o 1o `<<` da linha, que pode ser um `<<<`)
      pre="${line%%"${BASH_REMATCH[0]}"*}${BASH_REMATCH[1]}"
      ehmsg=0
      piece="$(printf '%s' "$pre" | sed -E 's/.*(&&|\|\||;|\||\$\(|\(|`)//')"
      piece="${piece#"${piece%%[![:space:]]*}"}"
      while [[ $piece =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+(.*)$ ]]; do piece="${BASH_REMATCH[1]}"; done
      fw="${piece%%[[:space:]]*}"; fw="${fw//\"/}"; fw="${fw//\'/}"; fw="${fw##*[\/]}"
      fw="$(printf '%s' "$fw" | tr 'A-Z' 'a-z')"; fw="${fw%.exe}"
      case "$fw" in cat|tee|git|gh|python|python3|py|node|jq) ehmsg=1 ;; esac
      rest="${line#*"${BASH_REMATCH[0]}"}"
      case "$rest" in *'|'*) ehmsg=0 ;; esac
      end=-1; j=$((i+1))
      while [ "$j" -lt "$n" ]; do
        body="${lines[$j]}"; body="${body#"${body%%[![:space:]]*}"}"; body="${body%"${body##*[![:space:]]}"}"
        if [ "$body" = "$tag" ]; then end=$j; break; fi
        j=$((j+1))
      done
      ok=0
      if [ "$end" -gt 0 ] && [ "$ehmsg" -eq 1 ]; then
        body=""; j=$((i+1))
        while [ "$j" -lt "$end" ]; do body="${body}${lines[$j]}${GUARD_NL}"; j=$((j+1)); done
        if [ -n "$q" ]; then ok=1
        else case "$body" in *'$('*|*'`'*) ok=0 ;; *) ok=1 ;; esac
        fi
      fi
      if [ "$ok" -eq 1 ]; then
        # tira o operador `<<[-]QTAGQ` da linha de abertura
        local opq="<<${q}${tag}${q}" opd="<<-${q}${tag}${q}"
        case "$line" in
          *"$opd"*) line="${line/"$opd"/}" ;;
          *"$opq"*) line="${line/"$opq"/}" ;;
          *) line="${line/"<< ${q}${tag}${q}"/}" ;;
        esac
        out="${out}${line}${GUARD_NL}"
        i=$((end+1)); continue
      fi
    fi
    out="${out}${line}${GUARD_NL}"
    i=$((i+1))
  done
  _GH="${out%$GUARD_NL}"
}

# PURA: o comando sem o que e so TEXTO (aspas e corpo de heredoc) -> _GQ. Espelha Remove-GuardQuotedText.
# Le da esquerda para a direita, como o shell: `\"` solto nao abre aspas, aspa de um tipo dentro da outra e' texto,
# e comentario sai (`#>` fecha comentario de bloco do PowerShell: o que vem depois executa).
remove_quoted_text() {
  local c="${1-}" tag="" line out="" nl=$'\n' s
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$tag" ]; then
      s="${line#"${line%%[![:space:]]*}"}"; [ "${s%"${s##*[![:space:]]}"}" = "$tag" ] && tag=""
      continue
    fi
    out+="$line$nl"
    if [[ "$line" =~ (^|[^<])\<\<-?[[:space:]]*[\'\"]?([A-Za-z_][A-Za-z0-9_]*)[\'\"]? ]]; then tag="${BASH_REMATCH[2]}"; fi
  done <<< "$c"
  local a=$'\001'
  # Sem aspa, `\` nem `#` o sed nao muda nada; o `$( )` abaixo so tiraria as quebras do fim.
  case "$out" in
    *[\\\"\'#$a]*) ;;
    *) while [[ $out == *"$nl" ]]; do out="${out%"$nl"}"; done; _GQ="$out"; return 0 ;;
  esac
  _GQ="$(printf '%s' "$out" | tr '\n' '\001' | sed -E "s/(\\\\.)|(')[^']*(')|(\")([^\"\\]|\\\\.)*(\")|(^|[[:space:];&|($a])#([^>$a][^$a]*|\$)/\1\2\3\4\6\7/g" | tr '\001' '\n')"
}

# PURA: o comando baixa um script e o executa direto no shell? Espelha Test-IsDownloadToShell.
# Interpretador com script INLINE (`python -c`, `node -e`, `perl -ne`, `python -m`) le o download
# como DADO, nao o executa (DESTRUCTIVE_GUARD_AFROUXA, 2026-10-17). Shell sempre pede.
is_download_to_shell() {
  # O grep le linha a linha: junta o que o shell continua na de baixo (`\` ou `|` no fim).
  local m it fl v="${1-}" fim="\\$GUARD_NL"
  v="${v//"$fim"/ }"; fim="|$GUARD_NL"; v="${v//"$fim"/| }"
  case "$v" in *[Cc][Uu][Rr][Ll]*'|'*|*[Ww][Gg][Ee][Tt]*'|'*|*[Ff][Ee][Tt][Cc][Hh]*'|'*|*[![:ascii:]]*) ;; *) return 1 ;; esac
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    m="${m##*|}"; m="${m#"${m%%[![:space:]]*}"}"
    case "$m" in [Ss][Uu][Dd][Oo][[:space:]]*) m="${m#????}"; m="${m#"${m%%[![:space:]]*}"}" ;; esac
    it="${m%%[[:space:]]*}"; fl=""
    [ "$it" != "$m" ] && { fl="${m#"$it"}"; fl="${fl#"${fl%%[![:space:]]*}"}"; }
    _guard_lower "$it"; it="$_GL"; _guard_lower "$fl"; fl="$_GL"
    case "$it" in sh|bash|zsh|ksh|dash|pwsh|powershell) return 0 ;; esac
    case " $fl" in *[[:space:]]-c|*[[:space:]]-e|*[[:space:]]-m|*[[:space:]]-ne|*[[:space:]]-pe|*.py|*.js|*.mjs|*.cjs|*.pl|*.rb) continue ;; esac
    return 0
  done <<< "$(printf '%s' "$v" | grep -oiE '\b(curl|wget|fetch)\b[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(sh|bash|zsh|ksh|dash|pwsh|powershell|python[0-9.]*|perl|ruby|node)\b(([[:space:]]+-([IsSuBEOqv]+|[XW][[:space:]]*[^[:space:]|;&]+))*[[:space:]]+(-(c|e|m|ne|pe)|[^[:space:]|;&"'"'"'-][^[:space:]|;&"'"'"']*\.(py|[cm]?js|pl|rb))\b)?')"
  return 1
}

# PURA: o segmento e' um `Remove-Item` recursivo do PowerShell? Espelha Test-IsDestructiveRemoveItem.
# Case globs em vez de `tr` para minuscula: fork por segmento e' caro no MSYS.
is_destructive_remove_item() {
  local seg="${1-}" kind tok
  [[ $seg != *[![:space:]]* ]] && return 1
  # shellcheck disable=SC2086  # word splitting e' a tokenizacao (noglob ligado pela decisao)
  set -- $seg
  [ $# -ge 2 ] || return 1
  case "$1" in
    [Rr][Ee][Mm][Oo][Vv][Ee]-[Ii][Tt][Ee][Mm]|[Rr][Ii]|[Dd][Ee][Ll]|[Ee][Rr][Aa][Ss][Ee]|[Rr][Dd]|[Rr][Mm][Dd][Ii][Rr]) kind=ps ;;
    [Rr][Mm]) kind=rm ;;
    *) return 1 ;;
  esac
  shift
  for tok in "$@"; do
    case "$tok" in *:\$[Tt][Rr][Uu][Ee]) tok="${tok%:*}" ;; esac
    case "$tok" in
      -[Rr][Ee][Cc]|-[Rr][Ee][Cc][Uu]|-[Rr][Ee][Cc][Uu][Rr]|-[Rr][Ee][Cc][Uu][Rr][Ss]|-[Rr][Ee][Cc][Uu][Rr][Ss][Ee]) return 0 ;;
      -[Rr]|-[Rr][Ee]) [ "$kind" = ps ] && return 0 ;;
    esac
  done
  return 1
}

# PURA: alvos de um `Remove-Item`, 1 por linha (virgula abre a lista). Espelha Get-RemoveItemTarget.
remove_item_targets() {
  local seg="${1-}" tok skip=0
  # shellcheck disable=SC2086
  set -- $seg
  shift
  for tok in "$@"; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$tok" in
      -[Ff][Ii][Ll]*|-[Ii][Nn][Cc]*|-[Ee][Xx][Cc]*|-[Cc][Rr]*|-[Ss][Tt]*) skip=1; continue ;;
      -*) continue ;;
    esac
    printf '%s\n' "${tok//,/$GUARD_NL}"
  done
}

# PURA: download executado pelo PowerShell (`iwr … | iex`, `iex (irm …)`)? Espelha Test-IsPowerShellDownloadExec.
is_powershell_download_exec() {
  guard_grep_i "${1-}" '\b(iex|invoke-expression)\b' || return 1
  printf '%s' "${1-}" | grep -qiE '\b(iwr|irm|invoke-webrequest|invoke-restmethod|downloadstring|curl|wget)\b'
}

# PURA: argumento de `cd`/`git -C` -> dir absoluto normalizado em _GD ('' = incerto). Espelha Resolve-GuardDir.
guard_resolve_dir() {
  local a="${1-}" from="${2-}" n
  _GD=""
  [[ $a == *[![:space:]]* ]] || return 0
  guard_expand "$a"; a="$_GE"
  a="${a#"${a%%[![:space:]]*}"}"; a="${a%"${a##*[![:space:]]}"}"
  while [[ $a == *')' ]]; do a="${a%)}"; done
  a="${a//\"/}"; a="${a//\'/}"
  case "$a" in ''|-) return 0 ;; esac
  case "$a" in *'$'*|*'`'*|*'~'*|*..*) return 0 ;; esac
  guard_norm_path "$a"; n="$_GP"
  case "$n" in /*|[A-Z]:/*) _GD="$n"; return 0 ;; esac
  [ -n "$from" ] || return 0
  case "$n" in .|'') _GD="$from"; return 0 ;; esac
  n="${n#./}"
  guard_norm_path "$from/$n"; _GD="$_GP"
}

# PURA: o dir esta ESTRITAMENTE dentro de um TEMP (so os temps, nunca o cwd)? Preserva GUARD_ROOTS.
_guard_under_temp() {
  local d="${1-}" save="$GUARD_ROOTS" ready="${GUARD_ROOTS_READY-0}" rc IFS="$GUARD_NL"
  [ -n "$d" ] || return 1
  # shellcheck disable=SC2086  # a lista de temps e' separada por linha de proposito
  guard_safe_roots "" "${GUARD_CTX_HOME-}" ${GUARD_CTX_TEMPS-}
  guard_under_root "$d"; rc=$?
  GUARD_ROOTS="$save"; GUARD_ROOTS_READY="$ready"
  return "$rc"
}

# /etc, /var e /tmp do macOS sao symlinks para /private/…: a mesma pasta nas duas grafias. Resultado em _GP.
_guard_strip_private() {
  case "${1-}" in
    /private/etc|/private/etc/*|/private/var|/private/var/*|/private/tmp|/private/tmp/*) _GP="${1#/private}" ;;
    *) _GP="${1-}" ;;
  esac
}

# PURA: apagar isto e' estrago CONFIRMADO? So com GUARD_CONFIRMED_ONLY=1 (bypassPermissions/auto), e so
# para alvo que ja deu "arriscado". Espelha Test-IsCriticalTarget (GUARD_IGNORA_O_MODO): raiz, 1o nivel,
# home e filho direto, pasta de sistema, a cwd ou acima, `$X/` e `$X/*`. Le GUARD_CTX_CWD/GUARD_CTX_HOME.
guard_is_critical_target() {
  local t="${1-}" b n k h
  local re_br='^\$\{([Ee][Nn][Vv]:)?([A-Za-z_][A-Za-z0-9_]*)(:\?[^}]*)?\}(.*)$' re_env='^\$[Ee][Nn][Vv]:(.*)$'
  local re_home='^\$([Hh][Oo][Mm][Ee]|[Uu][Ss][Ee][Rr][Pp][Rr][Oo][Ff][Ii][Ll][Ee])(/.*)?$'
  local re_var='^\$[A-Za-z_][A-Za-z0-9_]*(.*)$' re_tail='^/*[.]?[*]*$'
  local re_dot='^([.]/+|([.][.]/+)+)?([.][.]?/*|[.]?[*]+|[.][.]?/+[.]?[*]+)?$' re_glob='^(.*[^/])?/+[.]?[*]+$'
  local re_til='^~[^/]*(/[^/]+)?$' re_abs='^(/|[A-Za-z]:)' re_top='^(/|[A-Z]:/)[^/]*$'
  # No macOS: apps, dados do sistema em /var e, na raiz e no 1o nivel, disco externo e a home de outro usuario.
  local re_sys='^/((etc|usr|bin|sbin|lib|lib32|lib64|boot|dev|proc|sys|System|Library|Applications)/|var/(db|root)(/|$)|(Volumes|Users|home)/[^/]+(/[^/]+)?$)'
  local re_win='^[a-z]:/(windows|program files|program files [(]x86[)]|programdata)/'
  t="${t//\"/}"; t="${t//\'/}"; t="${t//\\//}"
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  if [[ $t =~ $re_br ]]; then t="\$${BASH_REMATCH[2]}${BASH_REMATCH[4]}"
  elif [[ $t =~ $re_env ]]; then t="\$${BASH_REMATCH[1]}"; fi
  if [[ $t =~ $re_home ]]; then t="~${BASH_REMATCH[2]}"; fi
  if [[ $t =~ $re_var ]]; then
    b="${BASH_REMATCH[1]}"
    if [ -z "$b" ]; then guard_pure_var "$t" && return 1; return 0; fi
    [[ $b =~ $re_tail ]]; return $?
  fi
  [[ $t =~ $re_dot ]] && return 0
  b="$t"
  if [[ $b =~ $re_glob ]]; then b="${BASH_REMATCH[1]}"; fi
  while [ "${#b}" -gt 1 ] && [[ $b == */ ]]; do b="${b%/}"; done
  case "$b" in
    '~'*) [[ $b =~ $re_til ]]; return $? ;;
    ''|/|[A-Za-z]:) return 0 ;;
  esac
  [[ $b =~ $re_abs ]] || return 1
  guard_norm_path "$b"; _guard_strip_private "$_GP"; n="$_GP"
  [[ $n =~ $re_top ]] && return 0
  guard_path_key "$n"; k="$_GK"
  if [ "${GUARD_SEM_CAIXA:-0}" = 1 ]; then _guard_lower "$re_sys"; re_sys="$_GL"; n="$k"; fi
  [[ $n =~ $re_sys ]] && return 0
  [[ $k =~ $re_win ]] && return 0
  if [ -n "${GUARD_CTX_HOME-}" ]; then
    guard_norm_path "$GUARD_CTX_HOME"; _guard_strip_private "$_GP"; guard_path_key "$_GP"; h="$_GK"
    case "$h/" in "$k/"*) return 0 ;; esac
    [ "${k%/*}" = "$h" ] && return 0
  fi
  if [ -n "${GUARD_CTX_CWD-}" ]; then
    guard_norm_path "$GUARD_CTX_CWD"; _guard_strip_private "$_GP"; guard_path_key "$_GP"
    case "$_GK/" in "$k/"*) return 0 ;; esac
  fi
  return 1
}

# Este alvo arriscado pergunta? Fora de bypassPermissions/auto, sempre.
_guard_asks_for() { [ "${GUARD_CONFIRMED_ONLY:-0}" != 1 ] || guard_is_critical_target "$1"; }

# PURA: os corpos de `bash -c "..."`/`eval '...'` em GUARD_BODIES, cada um com o que veio antes. Espelha
# Get-GuardShellCBody (GUARD_CEGO_EM_SHELL_C, 2026-12-24): a aspa colada (`"rm`) escondia o comando.
# `\` + quebra de linha tambem separa palavra: `bash \`, `  -c "rm -rf /etc"` na linha de baixo.
_GUARD_ESP="([[:space:]]|\\\\$GUARD_NL)"
_GUARD_SHELL_C='((^|[[:space:];&|(/\])((ba|z|k|da)?sh|[Pp]wsh|[Pp]ower[Ss]hell)(\.exe)?('"$_GUARD_ESP"'+-[^[:space:]]+([[:space:]]+[^-[:space:]\][^[:space:]]*)?)*'"$_GUARD_ESP"'+-[A-Za-z]*[cC]([oO][mM][mM][aA][nN][dD])?'"$_GUARD_ESP"'*|(^|[[:space:];&|(])eval'"$_GUARD_ESP"'+)[$]?'
_guard_odd_backslash() {   # termina em numero impar de `\`?
  local t="${1##*[!\\]}"
  [ $(( ${#t} % 2 )) -eq 1 ]
}
guard_shell_c_bodies() {
  local rest="${1-}" out="" pre="" p q body s closed antes
  local re_com='(^|[^\])[[:space:];&|(]#([^>'"$GUARD_NL"'][^'"$GUARD_NL"']*)?$'
  local re_end="${_GUARD_SHELL_C}\$" re_box='(^|[[:space:];&|(/])(docker|podman|nerdctl|kubectl)[[:space:]][^;&|'"$GUARD_NL"']*$'
  local re_perigo='([rR][mM]|[cC][hH][mM][oO][dD]|[gG][iI][tT]|[cC][uU][rR][lL]|[wW][gG][eE][tT]|[fF][eE][tT][cC][hH]|[iI][eE][xX]|[eE][xX][pP][rR][eE][sS][sS][iI][oO][nN]|[rR][eE][mM][oO][vV][eE]-[iI][tT][eE][mM]|[rR][iI]|[dD][eE][lL]|[eE][rR][aA][sS][eE]|[rR][dD]|[sS][hH]|[eE][vV][aA][lL])'
  # GUARD_CORPOS = quantos `-c "..."`; GUARD_SOLTO=1 se algum ficou sem analise completa: conteiner, heredoc
  # no corpo ou comando que e' o valor de uma variavel (`bash -c "$X"`).
  local re_solto='<<|(^|['"$GUARD_NL"';&|(]|(^|[^[:alnum:]_])(exec|eval|sudo|env|command|then|do|else)[[:space:]]|[[:space:]]-l?c[[:space:]])[[:space:]]*"?[$]'
  GUARD_BODIES=(); GUARD_CORPOS=0; GUARD_SOLTO=0
  while :; do
    p="${rest%%[\"\']*}"
    [ "$p" != "$rest" ] || break
    # Aspa dentro de comentario e' texto: pula ate' o fim da linha.
    s="$p"; [ -n "$out$pre" ] || s="$GUARD_NL$p"
    if [[ $s =~ $re_com ]]; then
      s="${rest:${#p}}"; [[ $s == *"$GUARD_NL"* ]] || break
      p="$p${s%%"$GUARD_NL"*}"; pre="$pre$p"; rest="${rest:${#p}}"; continue
    fi
    pre="$pre$p"; q="${rest:${#p}:1}"; rest="${rest:$(( ${#p} + 1 ))}"
    if _guard_odd_backslash "$p"; then pre="$pre$q"; continue; fi
    body=""; closed=0
    while :; do
      s="${rest%%"$q"*}"
      if [ "$s" = "$rest" ]; then break; fi
      rest="${rest:$(( ${#s} + 1 ))}"; body="$body$s"
      if [ "$q" = '"' ] && _guard_odd_backslash "$s"; then body="$body$q"; continue; fi
      closed=1; break
    done
    [ "$closed" -eq 1 ] || break      # aspa sem par
    if [[ $pre =~ $re_end ]]; then
      antes="$out${pre%"${BASH_REMATCH[0]}"}"; GUARD_CORPOS=$((GUARD_CORPOS + 1))
      if [[ $antes =~ $re_box ]]; then GUARD_SOLTO=1
      else
        out="$out$pre$q$body$q"; pre=""
        if [ "$q" = '"' ]; then
          s='\"'; body="${body//"$s"/\"}"; s='\$'; body="${body//"$s"/\$}"
          s='\`'; body="${body//"$s"/\`}"; s='\\'; body="${body//"$s"/\\}"
        fi
        [[ $body =~ $re_solto ]] && GUARD_SOLTO=1
        [[ $body =~ $re_perigo ]] || continue      # sem estas palavras, nada no corpo pode pedir
        if [[ $antes == *[![:space:]]* ]]; then
          antes="$(printf '%s' "$antes" | sed -E 's/(^|[[:blank:](])(rm|chmod|git|[Rr]emove-[Ii]tem|ri|del|erase|rd|rmdir|curl|wget|fetch)([[:space:]]|$)/\1:\3/g')"
        fi
        GUARD_BODIES[${#GUARD_BODIES[@]}]="$antes$GUARD_NL$body"
        continue
      fi
    fi
    out="$out$pre$q$body$q"; pre=""
  done
}

# PURA: `export A=1 B="$S/x"` vira um export por nome. Espelha Split-GuardExport. Le e grava _GA.
guard_split_export() {
  case "$_GA" in *export[[:space:]]*) ;; *) return 0 ;; esac
  _GA="$(printf '%s\n' "$_GA" | sed -E -e ':a' -e "s/(^|[;&|(])([[:blank:]]*)export[[:blank:]]+([A-Za-z_][A-Za-z0-9_]*=(\"[^\"]*\"|'[^']*'|[^[:space:]\"'\`;&|()]*))[[:blank:]]+([A-Za-z_][A-Za-z0-9_]*=)/\1\2export \3; export \5/" -e 'ta')"
}

# PURA: comando -> decisao. Echoa o motivo (stdout) e retorna 0 p/ ASK, 1 p/ pass. Espelha Get-DestructiveDecision.
# Contexto OPCIONAL (GUARD_RM_ESCOPO, D1): $2=cwd $3=home $4=TEMP/TMP/TMPDIR do hook (NOME<TAB>valor
# por linha) $5..=temps. Sem contexto, nenhuma raiz segura: todo absoluto e' `ask`.
# noglob so' durante a decisao: impede que `*` nos loops `for tok in $seg` expanda p/ arquivos do cwd.
# Salva/restaura na mao — `local -` e' bash >= 4.4, e o macOS traz 3.2.
get_destructive_decision() {
  local had_noglob=0 rc
  case $- in *f*) had_noglob=1 ;; esac
  set -f
  _destructive_decision "$@"; rc=$?
  [ "$had_noglob" -eq 1 ] || set +f
  return "$rc"
}

_destructive_decision() {
  local cmd="${1-}" cwd="${2-}" home="${3-}" envvars="${4-}" seg t r names v raw analise temp0="" need=0 equiv=0 wtremove=0
  local alt=0 interno=0 nseg ncorpos=0 solto=0
  local re_rm='(^|[[:space:]])([Rr][Mm]|[Cc][Hh][Mm][Oo][Dd])([[:space:]]|$)' re_git='(^|[[:space:]])[Gg][Ii][Tt]([[:space:]]|$)' re_gsub='(^|[[:space:]])(clean|restore|checkout|stash)([[:space:]]|$)'
  local re_wt='(^|[^A-Za-z0-9_])worktree[[:space:]]+remove[[:space:]]'
  local re_cd='^[[:space:]]*(\(?)[[:space:]]*cd([[:space:]]+([^[:space:]]+))?[[:space:]]*$'
  local re_gitc='(^|[[:space:]])git[[:space:]]+-C[[:space:]]+([^[:space:]]+)'
  local curdir="" substack="" dir sv risky
  [[ $cmd != *[![:space:]]* ]] && return 1
  local re_shc="${_GUARD_SHELL_C}[\"']"
  local dlview="$cmd" codigo=0 base="$cmd"
  # GUARD_MENOS_PEDIDOS: `eval `/`source ` em PROSA (heredoc, commit message) nao e' codigo: confirma no
  # texto SEM aspas/heredoc. O que de fato executa (`bash -c "..."`, `bash <<EOF`, `iex "..."`) segue visivel.
  remove_quoted_text "$cmd"
  # O `-c` tem de sobrar no texto SEM aspas/heredoc: ali ele e' comando, e nao citacao.
  if [[ $_GQ =~ $re_shc ]]; then
    guard_shell_c_bodies "$cmd"
    ncorpos="$GUARD_CORPOS"; solto="$GUARD_SOLTO"      # a chamada recursiva reescreve os dois
    if [ "${#GUARD_BODIES[@]}" -gt 0 ]; then
      interno=1
      local -a bodies; bodies=("${GUARD_BODIES[@]}")
      for t in "${bodies[@]}"; do _destructive_decision "$t" "${@:2}" && return 0; done
      remove_quoted_text "$cmd"
    fi
  fi
  # Se o unico codigo em string e' o `-c "..."` ja julgado acima, o resto do comando e' lido como texto: gravar um
  # arquivo que CITA `curl | sh` e chamar `bash -c "ls"` nao e' download executado.
  local resto="$_GQ"
  if [ "$ncorpos" -gt 0 ] && [ "$solto" -eq 0 ]; then
    local semc="$_GQ" nq=0 troca=' : "' re_hd=' : "[^'"$GUARD_NL"']*<<'
    while [ "$nq" -le "$ncorpos" ] && [[ $semc =~ $re_shc ]]; do semc="${semc/"${BASH_REMATCH[0]}"/$troca}"; nq=$((nq + 1)); done
    if [ "$nq" -eq "$ncorpos" ] && ! [[ $semc =~ $re_hd ]] && ! guard_pipes_to_shell "$_GQ"; then resto="$semc"; fi
  fi
  if runs_string_as_code "$cmd" && runs_string_as_code "$resto"; then codigo=1; else dlview="$_GQ"; fi
  if [ "$codigo" -eq 0 ]; then remove_heredoc_bodies "$cmd"; base="$_GH"; fi
  if is_download_to_shell "$dlview"; then
    printf '%s' 'Download de script executado direto no shell (curl/wget | sh). Confirmacao exigida.'
    return 0
  fi
  if is_powershell_download_exec "$dlview"; then
    printf '%s' 'Download de script executado direto no PowerShell (iwr/irm | iex). Confirmacao exigida.'
    return 0
  fi
  shift 4 2>/dev/null || shift $#
  [ $# -gt 0 ] && temp0="${1-}"
  GUARD_CTX_CWD="$cwd"; GUARD_CTX_HOME="$home"; GUARD_CTX_TEMPS=""
  for t in "$@"; do GUARD_CTX_TEMPS="${GUARD_CTX_TEMPS}${t}${GUARD_NL}"; done
  GUARD_ROOTS=""; GUARD_ROOTS_READY=0
  GUARD_ENVVARS=""
  while IFS= read -r t; do
    case "${t%%"$GUARD_TAB"*}" in TEMP|TMP|TMPDIR) [ -n "${t#*"$GUARD_TAB"}" ] && GUARD_ENVVARS="${GUARD_ENVVARS}${t}${GUARD_NL}" ;; esac
  done <<< "$envvars"
  GUARD_VARS=""; GUARD_POISON=""; analise="$base"
  if [ -n "$cwd" ]; then guard_norm_path "$cwd"; case "$_GP" in /*|[A-Z]:/*) curdir="$_GP" ;; esac; fi
  guard_has_alt_form "$dlview" && alt=1
  has_equivalent_form "$dlview" && equiv=1
  [[ $dlview =~ $re_wt ]] && wtremove=1
  # Variavel so importa para alvo de `rm`: sem `$` ou sem `rm`, nada disso muda a decisao (e o
  # heredoc marcado nao muda a deteccao de rm/git/chmod) -- pula o trabalho caro.
  # cd/git so pagam a analise com git destrutivo possivel (+150-250 ms medido). Espelha o $need do .ps1.
  if [[ $base == *'$'* ]] && { [ "$equiv" -eq 1 ] || [ "$alt" -eq 1 ] || [[ $base =~ $re_rm ]] || { [[ $base =~ $re_git ]] && [[ $base =~ $re_gsub ]]; }; }; then
    need=1
    guard_analysis_text "$base"; guard_split_export; analise="$_GA"
    guard_poisoned_names "$analise"
  fi
  while IFS= read -r seg; do
    # Atribuicao limpa ANTES do rm: registra o valor (a ultima vence — D4/D5).
    if [ "$need" -eq 1 ] && guard_literal_assignment "$seg"; then
      v="$GUARD_UNK"
      if guard_is_mktemp "$ASG_RAW"; then
        if [ -n "$temp0" ]; then guard_norm_path "$temp0"; v="$_GP/mktemp.XXXXXX"; fi
      else
        raw="$ASG_RAW"
        case "$raw" in
          \"*\") raw="${raw#\"}"; raw="${raw%\"}"; guard_expand "$raw"; raw="$_GE" ;;
          \'*\') raw="${raw#\'}"; raw="${raw%\'}" ;;
          *) guard_expand "$raw"; raw="$_GE" ;;
        esac
        case "$raw" in *'$'*|*'`'*|*'('*) ;; *) v="$raw" ;; esac
      fi
      _guard_set_var "$ASG_NAME" "$v"
      continue
    fi
    # `cd X` / `( cd X`: diretorio efetivo; o subshell restaura no `)` que o fecha.
    if [[ $seg =~ $re_cd ]]; then
      sv="${BASH_REMATCH[1]}"
      [ -n "$sv" ] && substack="${curdir}${GUARD_TAB}${substack}"
      guard_resolve_dir "${BASH_REMATCH[3]}" "$curdir"; curdir="$_GD"
      if [ -n "$substack" ]; then
        case "${seg%"${seg##*[![:space:]]}"}" in *')') curdir="${substack%%"$GUARD_TAB"*}"; substack="${substack#*"$GUARD_TAB"}" ;; esac
      fi
      continue
    fi
    # O `)` do subshell continua lido de $seg.
    guard_norm_segment "$seg" "$alt"; nseg="$_GS"
    if is_destructive_rm "$nseg"; then
      names=""
      while IFS= read -r t; do
        [ -n "$t" ] || continue
        guard_expand "$t"; r="$_GE"
        # GUARD_MENOS_PEDIDOS: `rm -rf "$X"` com X que o comando nunca define (env/argumento) passa.
        if guard_pure_var "$r" && ! guard_name_defined "$analise" "$_GPV"; then continue; fi
        if is_risky_target "$r" && _guard_asks_for "$r"; then
          # D11: mostra o que sera apagado de fato quando houve substituicao.
          if [ "$r" != "$t" ]; then t="$t (= $r)"; fi
          names="${names:+$names, }$t"
        fi
      done <<< "$(rm_targets "$nseg")"
      if [ -n "$names" ]; then
        printf 'Comando destrutivo (rm recursivo de alvo arriscado): %s. Confirmacao exigida.' "$names"
        return 0
      fi
    fi
    if is_destructive_remove_item "$nseg"; then
      names=""
      while IFS= read -r t; do
        [ -n "$t" ] || continue
        is_risky_target "$t" && _guard_asks_for "$t" && names="${names:+$names, }$t"
      done <<< "$(remove_item_targets "$nseg")"
      if [ -n "$names" ]; then
        printf 'Comando destrutivo (Remove-Item recursivo de alvo arriscado): %s. Confirmacao exigida.' "$names"
        return 0
      fi
    fi
    if is_risky_chmod "$nseg" || { [ "$equiv" -eq 1 ] && is_equivalent_chmod "$nseg"; }; then
      risky=0
      while IFS= read -r t; do
        [ -n "$t" ] || continue
        guard_expand "$t"
        t="$_GE"; if is_risky_chmod_target "$t" && _guard_asks_for "$t"; then risky=1; break; fi
      done <<< "$(chmod_targets "$nseg")"
      if [ "$risky" -eq 1 ]; then
        printf '%s' 'Permissao recursiva perigosa (chmod -R 777/666/000). Confirmacao exigida.'
        return 0
      fi
    fi
    if is_destructive_git "$nseg" "$interno" || { [ "$equiv" -eq 1 ] && is_forced_git "$nseg"; }; then
      dir="$curdir"
      if [[ $nseg =~ $re_gitc ]]; then guard_resolve_dir "${BASH_REMATCH[2]}" "$curdir"; dir="$_GD"; fi
      if ! _guard_under_temp "$dir"; then
        printf '%s' 'Git destrutivo de working-tree/stash (clean -f / restore / checkout -- ou -f / switch -f / stash drop). Confirmacao exigida.'
        return 0
      fi
    fi
    if [ "$wtremove" -eq 1 ] && guard_forced_worktree "$nseg"; then
      dir="$curdir"
      if [[ $nseg =~ $re_gitc ]]; then guard_resolve_dir "${BASH_REMATCH[2]}" "$curdir"; dir="$_GD"; fi
      guard_resolve_dir "$_GW" "$dir"
      if ! _guard_under_temp "$_GD" && ! guard_worktree_is_clean "$dir" "$_GW"; then
        printf '%s' 'git worktree remove --force com trabalho nao commitado (ou estado desconhecido). Confirmacao exigida.'
        return 0
      fi
    fi
    if [ -n "$substack" ] && guard_closes_subshell "$seg"; then curdir="${substack%%"$GUARD_TAB"*}"; substack="${substack#*"$GUARD_TAB"}"; fi
  done <<< "$(split_command_segment "$analise")"
  return 1
}
