#!/usr/bin/env bash
# Hook PreToolUse (matcher Bash) — guard de SEGREDOS em modo "ask". ESPELHO SHELL de secret-guard.ps1.
#
# Irmao do destructive-guard.sh; usado quando NAO ha `pwsh`. Em cada Bash:
#   - comando le/exfiltra arquivo de segredo (.env/*.pem/secrets/…)        -> "ask"
#   - `git commit` que levaria segredo de ALTA confianca (staged, mais o que `git add`, `commit -a`
#     e `commit <arquivo>` do mesmo comando trazem)                         -> "ask"
#   - `git push`  cujo diff a ENVIAR contem segredo de ALTA confianca       -> "ask"
#   - commit/push que nao deu para verificar (pasta nao resolvida, git com erro, prazo estourado)
#                                                                           -> "ask" com o motivo
#   - qualquer outro caso                                                   -> PASSTHROUGH (exit 0)
#
# O hook roda ANTES do comando, na pasta da sessao: ele le o comando e segue `cd`, `pushd`, `git -C`,
# subshell e variavel atribuida ali. O que o comando ainda vai criar escapa daqui (e' do pre-commit).
#
# NUNCA usa "deny": so pede confirmacao. A rede deterministica (pre-commit/managed policy) e' a
# camada de bloqueio real. Fail-safe ASSIMETRICO (igual ao .ps1). Sem `jq`, sem a lib ou sem
# `grep -E` funcional -> passthrough COM aviso por systemMessage, 1x/dia (_sdd_ask_degraded).
#
# Deteccao vem da lib UNICA lib/secret-patterns.sh (sourced). Paridade .ps1 x .sh — inclusive sob
# userland BSD (macOS) — verificada por tools/tests/secret-guard-sh.Tests.ps1.
#
# PORTABILIDADE (macOS): so' ERE (`grep -E`). O grep BSD nao tem `-P`; com o erro engolido por
# 2>/dev/null, este guard ficava inerte no macOS sem pwsh (medido no runner macos-15, 2026-09-10).

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
[ -f "$HERE/lib/secret-patterns.sh" ] && . "$HERE/lib/secret-patterns.sh"
# So a leitura do comando (guard_command_list, guard_norm_segment). Sem ela, o guard olha o texto cru.
# shellcheck source=/dev/null
if [ -f "$HERE/lib/destructive-patterns.sh" ]; then . "$HERE/lib/destructive-patterns.sh"
else
  guard_command_list() { _GC=("${1-}"); }
  guard_has_alt_form() { return 1; }
  guard_norm_segment() { _GS="${1-}"; }
fi

# PURA: monta o JSON da decisao. Espelha New-HookDecisionJson.
emit_decision() {
  jq -nc --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:$d,permissionDecisionReason:$r},systemMessage:$r}'
}

# PURA: segmentos do comando e do que `bash -c "…"`/`eval "…"` executam, 1 por linha -> _SEGS, com o nome
# do comando normalizado (`(cat`, `/usr/bin/git`, `\cat`, `GIT`). Espelha Get-SecretGuardSegment.
secret_guard_segments() {
  local c seg alt
  [ "${_SEGS_DE-}" = "${1-}" ] && return 0      # leitura, commit e push perguntam pelo mesmo comando
  _SEGS=""; _SEGS_DE="${1-}"
  guard_command_list "${1-}"
  for c in "${_GC[@]}"; do
    alt=0
    if guard_has_alt_form "$c"; then
      # Citado entre aspas ou em heredoc nao e' comando: confirma no texto sem eles.
      remove_quoted_text "$c"; guard_has_alt_form "$_GQ" && alt=1
    fi
    while IFS= read -r seg; do
      guard_norm_segment "$seg" "$alt"; _SEGS="$_SEGS$_GS"$'\n'
    done <<< "$(printf '%s' "$c" | tr -d '\r' | sed -E 's/&&|\|\||;|\|/\n/g')"
  done
  _SEGS="${_SEGS%$'\n'}"                         # senao cada laco gasta um grep numa linha vazia
}

# PURA: o comando e' um `git <…> <sub>`? Espelha Test-IsGitSubcommand (sub e' alnum: commit/push).
is_git_subcommand() {
  local cmd="${1-}" sub="${2-}" seg
  [[ $cmd != *[![:space:]]* ]] && return 1
  secret_guard_segments "$cmd"
  while IFS= read -r seg; do
    case "$seg" in *git*"$sub"*) ;; *) continue ;; esac   # sem fork: heredoc longo tem centenas de linhas
    printf '%s' "$seg" | grep -qE "(^|[[:space:]])git[[:space:]]+([^[:space:]]+[[:space:]]+)*${sub}([[:space:]]|$)" && return 0
  done <<< "$_SEGS"
  return 1
}

# PURA: o comando le/exfiltra um arquivo de segredo? Espelha Test-IsSecretRead.
is_secret_read() {
  local cmd="${1-}" seg tok t
  [[ $cmd != *[![:space:]]* ]] && return 1
  command -v is_secret_file_path >/dev/null 2>&1 || return 1
  local readers='(cat|type|gc|Get-Content|bat|less|more|head|tail|strings|nl)'
  secret_guard_segments "$cmd"
  while IFS= read -r seg; do
    for tok in $seg; do
      t="${tok#[\"\']}"; t="${t%[\"\']}"
      [ -n "$t" ] || continue
      case "$t" in -*) continue ;; esac
      is_secret_file_path "$t" && return 0
    done
  done <<< "$(printf '%s\n' "$_SEGS" | grep -iE "(^|[[:space:]])${readers}[[:space:]]")"   # um grep so, e nao um por linha
  return 1
}

# PURA: extrai as linhas ADICIONADAS de um diff unificado (stdin). Espelha Get-AddedLine: so o
# cabecalho `+++ b/...` cai fora; conteudo que comeca com `++` continua valendo.
added_lines() {
  LC_ALL=C sed -E -e '/^[^+]/d' -e '/^$/d' -e '/^[+][+][+] ("?b\/|\/dev\/null)/d' -e 's/^[+]//'
}

# Leitor de comando de shell + interpretacao: em que pasta cada git commit/push roda e o que o
# commit vai levar. Espelha Get-ShellEvent + Invoke-ShellEvent do .ps1, na mesma ordem. Em awk POSIX
# porque ler caractere a caractere em bash custa segundos num comando com heredoc grande.
# stdin = comando; ENVIRON: GUARD_PS (1 = tool PowerShell), GUARD_BASE (pasta da sessao).
# Saida, 1 linha por operacao, campos separados por \037 e listas por \036:
#   add  | dir | arvore inteira | novos | ignorados | arquivos
#   commit | dir | arvore inteira | arquivos          push | dir | nada | motivo | remoto | refs
# dir = "P:<caminho>" ou "W:<por que nao deu para saber>".
# Marcadores de expansao: \001NOME\002 = variavel, \003 = desconhecido, \004 = pasta atual.
IFS= read -r -d '' _GIT_OPS_AWK <<'AWK' || true
function ch(i) { return substr(T, i, 1) }
function emit(kind, words) { EN++; EK[EN] = kind; EW[EN] = words }
function mark(inner) {
  gsub(/^[ \t\n]+|[ \t\n]+$/, "", inner)
  if (inner ~ /^pwd( -[LPW])?$/ || inner == "git rev-parse --show-toplevel") return "\004"
  return "\003"
}
function name_at(i,   s) {
  s = i
  if (PS && tolower(substr(T, i, 4)) == "env:") i += 4
  if (ch(i) !~ /[A-Za-z_]/) return ""
  while (i <= L && ch(i) ~ /[A-Za-z0-9_]/) i++
  return substr(T, s, i - s)
}
function dollar(   n, s, e, v) {
  n = ch(I + 1)
  if (n == "(") {
    s = I + 2; I = s; emit("open", ""); block(")"); emit("close", "")
    return mark(substr(T, s, I - 1 - s))
  }
  if (n == "{") {
    e = index(substr(T, I), "}")
    if (!e) { I = L + 1; return "\003" }
    v = substr(T, I + 2, e - 3); I += e
    if (v ~ /^(env:)?[A-Za-z_][A-Za-z0-9_]*$/) return "\001" v "\002"
    return "\003"
  }
  v = name_at(I + 1)
  if (v != "") { I += 1 + length(v); return "\001" v "\002" }
  if (n == "" || n ~ /[ \t\n"'\/\\.,:)]/) { I++; return "$" }
  I += 2; return "\003"
}
function backtick(   e, inner, t, l, i) {
  e = I + 1
  while (e <= L && ch(e) != "`") { if (ch(e) == "\\") e++; e++ }
  inner = substr(T, I + 1, e - I - 1); i = e + 1
  emit("open", ""); t = T; l = L; T = inner; L = length(T); I = 1; block(""); T = t; L = l; I = i; emit("close", "")
  return mark(inner)
}
function dquote(   out, c, n) {
  out = ""
  while (I <= L) {
    c = ch(I); n = ch(I + 1)
    if (c == "\"") { if (PS && n == "\"") { out = out "\""; I += 2; continue } I++; return out }
    if (c == "$") { out = out dollar(); continue }
    if (c == "`") {
      if (!PS) { out = out backtick(); continue }
      if (n != "\n") out = out n
      I += 2; continue
    }
    if (c == "\\" && !PS) {
      if (n == "\"" || n == "$" || n == "`" || n == "\\") { out = out n; I += 2; continue }
      if (n == "\n") { I += 2; continue }
    }
    out = out c; I++
  }
  return out
}
# Estado da palavra em curso: locais de block(), por isso o empilhamento abaixo e explicito.
function endword() { if (has) { if (redir) redir = 0; else { words = words (nw++ ? "\036" : "") cur } cur = ""; has = 0 } }
function endcmd() { endword(); redir = 0; if (nw) emit("cmd", words); words = ""; nw = 0 }
function block(close_,   o_has, o_redir, o_words, o_nw, o_cur, c, n, e, s, x, nh, hd, ht, h, line, q) {
  o_has = has; o_redir = redir; o_words = words; o_nw = nw; o_cur = cur
  has = 0; redir = 0; words = ""; nw = 0; cur = ""; nh = 0
  while (I <= L) {
    c = ch(I); n = ch(I + 1)
    if (index(PLAIN, c) == 0) { cur = cur c; has = 1; I++; continue }
    if (c == "\n") {
      endcmd(); I++
      for (h = 1; h <= nh; h++) while (I <= L) {
        e = index(substr(T, I), "\n"); if (!e) e = L - I + 2
        line = substr(T, I, e - 1); I += e
        if (hd[h]) sub(/^\t+/, "", line)
        if (line == ht[h]) break
      }
      nh = 0; continue
    }
    if (c == " " || c == "\t") { endword(); I++; continue }
    if (c == "'") {
      has = 1; I++
      while (I <= L) {
        if (ch(I) == "'") { if (PS && ch(I + 1) == "'") { cur = cur "'"; I += 2; continue } break }
        cur = cur ch(I); I++
      }
      I++; continue
    }
    if (c == "\"") { I++; x = dquote(); cur = cur x; has = 1; continue }
    if (c == "$") {
      if (!PS && n == "'") {
        I += 2
        while (I <= L && ch(I) != "'") { if (ch(I) == "\\") { cur = cur ch(I); I++ } cur = cur ch(I); I++ }
        I++
      } else { x = dollar(); cur = cur x }
      has = 1; continue
    }
    if (c == "`") {
      if (PS) { if (n != "\n") { cur = cur n; has = 1 } I += 2 } else { x = backtick(); cur = cur x; has = 1 }
      continue
    }
    if (c == "\\") {
      if (PS) { cur = cur c; has = 1; I++ } else { if (n != "\n") { cur = cur n; has = 1 } I += 2 }
      continue
    }
    if (c == "~") {
      cur = cur ((!has && (n == "" || n ~ /[\/\\ \t\n;&|)]/)) ? "\001HOME\002" : "~"); has = 1; I++; continue
    }
    if (c == "#") {
      if (has) { cur = cur c; I++ } else { e = index(substr(T, I), "\n"); I = e ? I + e - 1 : L + 1 }
      continue
    }
    if (c == "@") {   # so chega aqui no PowerShell: here-string ou HEAD@{1}
      if (!has && (n == "'" || n == "\"") && substr(T, I + 2) ~ /^[ \t]*\n/) {
        s = I + 1 + index(substr(T, I + 2), "\n"); e = index(substr(T, s), "\n" n "@")
        if (e) { cur = cur substr(T, s + 1, e - 2); I = s + e + 2; has = 1; continue }
      }
      if (has && n == "{") { e = index(substr(T, I), "}"); if (!e) e = L - I + 1; cur = cur substr(T, I, e); I += e }
      else { cur = cur c; I++ }
      has = 1; continue
    }
    if (c == "<") {
      endword()
      if (!PS && n == "<" && ch(I + 2) != "<") {
        I += 2; nh++; hd[nh] = 0
        if (ch(I) == "-") { hd[nh] = 1; I++ }
        while (ch(I) == " " || ch(I) == "\t") I++
        if (ch(I) == "\\") I++
        q = ch(I); s = ""
        if (q == "'" || q == "\"") { I++; while (I <= L && ch(I) != q) { s = s ch(I); I++ } I++ }
        else while (I <= L && ch(I) !~ /[ \t\n;&|<>()]/) { s = s ch(I); I++ }
        ht[nh] = s; continue
      }
      while (ch(I) == "<") I++
      if (ch(I) == "&") I++
      if (ch(I) != "(") redir = 1
      continue
    }
    if (c == ">") {
      if (has && cur ~ /^[0-9]$/) { cur = ""; has = 0 }
      endword()
      while (ch(I) == ">") I++
      if (ch(I) == "&" || ch(I) == "|") I++
      redir = 1; continue
    }
    if (c == "(") { endcmd(); I++; emit("open", ""); block(")"); emit("close", ""); continue }
    if (c == ")") { endcmd(); I++; if (close_ == ")") break; continue }
    if (c == "&" && n == ">") { endword(); I++; continue }
    endcmd(); I++   # ; | & e, no PowerShell, { }
  }
  endcmd()
  has = o_has; redir = o_redir; words = o_words; nw = o_nw; cur = o_cur
}
function parse(text, ps,   t, l, i, p, pl) {
  t = T; l = L; i = I; p = PS; pl = PLAIN
  T = text; gsub(/\r/, "", T); L = length(T); I = 1; PS = ps
  PLAIN = " \t\n'\"\\`$#<>|&;()~" (PS ? "{}@" : "")
  block("")
  T = t; L = l; I = i; PS = p; PLAIN = pl
}

function vkey(n) { return VPS ? tolower(n) : n }
function expand(w,   out, i, j, n, v) {
  if (index(w, "\003")) return "\003"
  out = ""
  while (match(w, /[\001\004]/)) {
    out = out substr(w, 1, RSTART - 1); i = RSTART
    if (substr(w, i, 1) == "\004") { n = "PWD"; w = substr(w, i + 1) }
    else { w = substr(w, i + 1); j = index(w, "\002"); n = substr(w, 1, j - 1); w = substr(w, j + 1) }
    if (n == "PWD") v = (cwd ~ /^P:/) ? substr(cwd, 3) : ""
    else if (vkey(n) in VARS) v = VARS[vkey(n)]
    else { sub(/^[Ee][Nn][Vv]:/, "", n); v = (n in ENVIRON) ? ENVIRON[n] : "" }
    if (v == "" || v == "\003") return "\003"
    out = out v
  }
  return out w
}
function godir(base, arg) {
  if (arg == "\003") return "W:a pasta vem de variavel ou subcomando que o guard nao resolve"
  if (arg == "") return base
  if (VPS) gsub(/\\/, "/", arg)
  if (arg ~ /^\// || arg ~ /^[A-Za-z]:[\/\\]/) return "P:" arg
  if (base ~ /^W:/) return base
  return base "/" arg
}
function source_(w) {
  while (match(w, /\001[^\002]*\002/)) w = substr(w, 1, RSTART - 1) "${" substr(w, RSTART + 1, RLENGTH - 2) "}" substr(w, RSTART + RLENGTH)
  gsub(/\004/, "$PWD", w); gsub(/\003/, "$?", w)
  return w
}
function lst(l, v) { return (l == "") ? v : l "\036" v }
function out(s) { gsub(/\n/, " ", s); print s }
function op_add(W, a, n, dir,   k, w, all, unt, ign, skip, end, paths) {
  all = 0; unt = 1; ign = 0; skip = 0; end = 0; paths = ""
  for (k = a; k <= n; k++) {
    w = W[k]
    if (w == "\003") { all = 1; continue }
    if (!end && w == "--") { end = 1; continue }
    if (!end && w ~ /^--/) {
      if (w ~ /^--(update|patch|interactive|edit|renormalize|refresh)$/) unt = 0
      else if (w == "--force") ign = 1
      else if (w == "--dry-run") skip = 1
      else if (w ~ /^--pathspec-from-file/) all = 1
      continue
    }
    if (!end && w ~ /^-[A-Za-z]/) { if (w ~ /[upei]/) unt = 0; if (w ~ /f/) ign = 1; if (w ~ /n/) skip = 1; continue }
    paths = lst(paths, w)
  }
  if (paths == "") all = 1
  if (!skip) out("add\037" dir "\037" all "\037" unt "\037" ign "\037" paths)
}
function op_commit(W, a, n, dir,   k, w, all, skip, end, paths, j, c) {
  all = 0; skip = 0; end = 0; paths = ""
  for (k = a; k <= n; k++) {
    w = W[k]
    if (skip) { skip = 0; continue }
    if (w == "\003") { all = 1; continue }
    if (end) { paths = lst(paths, w); continue }
    if (w == "--") { end = 1; continue }
    if (w ~ /^--/) {
      if (w ~ /^--(all|interactive|patch)$/ || w ~ /^--pathspec-from-file/) all = 1
      if (w ~ /^--(message|file|author|date|template|reuse-message|reedit-message|fixup|squash|cleanup|trailer|pathspec-from-file)$/) skip = 1
      continue
    }
    if (w ~ /^-[A-Za-z]/) {
      for (j = 2; j <= length(w); j++) {
        c = substr(w, j, 1)
        if (c == "a" || c == "p") all = 1
        if (index("mFCct", c)) { skip = (j == length(w)); break }
        if (index("uS", c)) break
      }
      continue
    }
    paths = lst(paths, w)
  }
  out("commit\037" dir "\037" all "\037" paths)
}
function op_push(W, a, n, dir,   k, w, skip, del, np, P, remote, refs, why, src, nr) {
  skip = 0; del = 0; np = 0; remote = "origin"; refs = ""; why = ""; nr = 0
  for (k = a; k <= n; k++) {
    w = W[k]
    if (skip) { skip = 0; continue }
    if (w == "\003") { P[++np] = ""; continue }
    if (w == "-d" || w == "--delete") { del = 1; continue }
    if (w ~ /^--(all|mirror|branches)$/) { why = "o push com " w " envia mais de um ramo"; continue }
    if (w ~ /^(-o|--push-option|--receive-pack|--exec|--repo)$/) { skip = 1; continue }
    if (w ~ /^-/) continue
    P[++np] = w
  }
  if (np && P[1] != "") remote = P[1]
  for (k = 2; k <= np; k++) {
    src = P[k]; sub(/^[+]/, "", src); sub(/:.*$/, "", src)
    if (P[k] != "" && src == "") continue
    refs = lst(refs, (src != "" && src != "tag") ? src : "HEAD"); nr++
  }
  if (np > 1 && !nr) del = 1
  if (refs == "") refs = "HEAD"
  out("push\037" dir "\037" del "\037" why "\037" remote "\037" refs)
}
function interpret(from, to, depth,   e, n, R, W, k, i, j, m, custom, nm, v, name, at, inner, sp, S1, S2, S3, a, b, prev, target, found, dir, lo) {
  sp = 0
  for (e = from; e <= to; e++) {
    if (EK[e] == "open") { sp++; S1[sp] = cwd; S2[sp] = old; S3[sp] = stack; continue }
    if (EK[e] == "close") { cwd = S1[sp]; old = S2[sp]; stack = S3[sp]; sp--; continue }
    n = split(EW[e], R, "\036"); k = 1; custom = 0
    while (k <= n) {
      if (R[k] ~ /^(export|declare|local|readonly)$/) { k++; continue }
      if (R[k] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || R[k] ~ /^\001[^\002]+\002=/) {
        i = index(R[k], "="); nm = substr(R[k], 1, i - 1); gsub(/[\001\002]/, "", nm)
        v = expand(substr(R[k], i + 1)); VARS[vkey(nm)] = v
        if (nm ~ /^GIT_(DIR|WORK_TREE|INDEX_FILE)$/) custom = 1
        k++; continue
      }
      if (R[k] ~ /^\001[^\002]+\002$/ && k < n && R[k + 1] == "=") {
        nm = R[k]; gsub(/[\001\002]/, "", nm)
        v = (n == k + 2) ? expand(R[k + 2]) : "\003"; VARS[vkey(nm)] = v
        k += 2; continue
      }
      if (R[k] ~ /^(then|do|else|elif|if|while|until|!|[{]|[}]|time|command|builtin|exec|nohup)$/) { k++; continue }
      break
    }
    if (k > n) continue
    m = 0; for (i = k; i <= n; i++) W[++m] = expand(R[i])
    if (W[1] == "\003") continue
    name = W[1]; sub(/^.*[\/\\]/, "", name); name = tolower(name); sub(/[.]exe$/, "", name)
    if (name ~ /^(env|sudo|timeout|nice|xargs|stdbuf|winpty|rtk)$/) {
      at = 0
      for (i = 2; i <= m; i++) if (W[i] ~ /^(.*[\/\\])?git([.]exe)?$/) { at = i; break }
      if (!at) continue
      for (i = at; i <= m; i++) W[i - at + 1] = W[i]
      m = m - at + 1; name = "git"
    }
    if (depth < 3 && name ~ /^(bash|sh|zsh|dash|eval|pwsh|powershell)$/) {
      inner = ""; at = 0
      if (name == "eval") at = 1
      else for (i = 2; i < m; i++) { lo = tolower(W[i]); if (lo ~ /^-([a-z]*c|command)$/) { at = i; break } }
      if (at) {
        inner = R[k + at]
        if (name == "eval" || name ~ /^p/) for (i = k + at + 1; i <= n; i++) inner = inner " " R[i]
        a = EN + 1; b = cwd; prev = old; target = stack
        parse(source_(inner), name ~ /^p/)
        interpret(a, EN, depth + 1)
        if (name != "eval") { cwd = b; old = prev; stack = target }
      }
      continue
    }
    if (name ~ /^(cd|chdir|pushd|set-location|sl|push-location)$/) {
      found = 0; target = ""
      for (i = 2; i <= m; i++) { if (W[i] ~ /^-./) continue; target = W[i]; found = 1; break }
      prev = cwd
      if (name ~ /^push/) stack = prev "\036" stack
      if (!found) { if (name !~ /location|^pushd$|^sl$/) cwd = godir(prev, expand("\001HOME\002")) }
      else if (target == "-") cwd = (old != "") ? old : godir(prev, "\003")
      else cwd = godir(prev, target)
      old = prev; continue
    }
    if (name == "popd" || name == "pop-location") {
      i = index(stack, "\036")
      if (i) { cwd = substr(stack, 1, i - 1); stack = substr(stack, i + 1) } else cwd = godir(cwd, "\003")
      continue
    }
    if (name != "git") continue
    dir = cwd; j = 2
    while (j <= m) {
      if (W[j] == "\003") break
      if (W[j] == "-C") { if (j < m) dir = godir(dir, W[j + 1]); j += 2; continue }
      if (W[j] == "-c") { j += 2; continue }
      if (W[j] ~ /^--(git-dir|work-tree)=/) { custom = 1; j++; continue }
      if (W[j] ~ /^--(git-dir|work-tree)$/) { custom = 1; j += 2; continue }
      if (W[j] ~ /^-/) { j++; continue }
      break
    }
    if (j > m) continue
    if (custom) dir = "W:o comando troca o repositorio por --git-dir, --work-tree ou GIT_*"
    if (W[j] == "add" || W[j] == "stage") op_add(W, j + 1, m, dir)
    else if (W[j] == "commit") op_commit(W, j + 1, m, dir)
    else if (W[j] == "push") op_push(W, j + 1, m, dir)
  }
}
{ TEXT = TEXT (NR > 1 ? "\n" : "") $0 }
END {
  VPS = (ENVIRON["GUARD_PS"] == "1"); cwd = "P:" ENVIRON["GUARD_BASE"]; old = ""; stack = ""
  parse(TEXT, VPS); interpret(1, EN, 0)
}
AWK

git_operations() {
  printf '%s' "$1" | GUARD_PS="${2:-0}" GUARD_BASE="${3:-$PWD}" LC_ALL=C awk "$_GIT_OPS_AWK"
}

# --- I/O (read-only): git ----------------------------------------------------------------------
# Orcamento do guard inteiro. O hook tem timeout de 120 s, e hook que estoura libera o comando em
# silencio: aqui o prazo vence antes e vira "ask". A variavel so consegue encurtar (testes).
_GUARD_BUDGET_MS=6000
_EMPTY_TREE='4b825dc642cb6eb9a060e54bf8d69288fbee4904'
_DIFF=(diff --unified=0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --submodule=short --ignore-submodules=dirty)

# autoRefreshIndex=false + GIT_OPTIONAL_LOCKS=0: o diff nao pode regravar o index do usuario.
_g() { ( cd "$1" 2>/dev/null && shift && GIT_OPTIONAL_LOCKS=0 git -c diff.autoRefreshIndex=false -c core.quotepath=off "$@" 2>/dev/null </dev/null ); }

# As funcoes abaixo poem o motivo em _WHY e devolvem 2 quando nao da para verificar; 1 = achou
# segredo (nomes em _NAMES); 0 = limpo.
_unverified() { _WHY="$1"; return 2; }

_union() {
  local e u=''
  for e in "${_SECRET_PATTERNS_HIGH[@]}"; do u="${u:+$u|}(${e##*|||})"; done
  printf '%s' "$u"
}

# scan_file <arquivo> <1 = diff>. Num diff, o texto cru e' superconjunto das linhas adicionadas.
scan_file() {
  local rc hits
  LC_ALL=C grep -aqE -e "$_UNION" "$1" 2>/dev/null; rc=$?
  [ "$rc" -eq 1 ] && return 0
  [ "$rc" -eq 0 ] || { _unverified 'o motor de busca falhou'; return 2; }
  if [ "${2:-0}" = 1 ]; then hits="$(added_lines < "$1" | LC_ALL=C grep -aE -e "$_UNION")"
  else hits="$(LC_ALL=C grep -aE -e "$_UNION" "$1")"; fi
  [ -z "$hits" ] && return 0
  _NAMES="$(find_secret_match "$hits")" || { _unverified 'o motor de busca falhou'; return 2; }
  [ -z "$_NAMES" ] || return 1
}

# Disco contra o ultimo commit. Repositorio sem commit compara com a arvore vazia.
scan_worktree() {
  local dir="$1"; shift
  if ! _g "$dir" "${_DIFF[@]}" HEAD -- "$@" > "$_TMP/diff"; then
    if _g "$dir" rev-parse --quiet --verify HEAD >/dev/null || ! _g "$dir" "${_DIFF[@]}" "$_EMPTY_TREE" -- "$@" > "$_TMP/diff"; then
      _unverified "o git diff falhou em '$dir'"; return 2
    fi
  fi
  scan_file "$_TMP/diff" 1
}

scan_staged() {
  _g "$1" "${_DIFF[@]}" --cached -- > "$_TMP/diff" || { _unverified "o git diff falhou em '$1'"; return 2; }
  scan_file "$_TMP/diff" 1
}

# scan_untracked <dir> <arvore inteira> <ignorados> [arquivos...]
scan_untracked() {
  local dir="$1" all="$2" ign="$3" f; shift 3
  local -a a=(ls-files --others -z)
  [ "$ign" = 1 ] || a+=(--exclude-standard)
  a+=(--)
  if [ "$all" = 1 ]; then a+=(:/); else a+=("$@"); fi
  _g "$dir" "${a[@]}" > "$_TMP/ls" || { _unverified "o git ls-files falhou em '$dir'"; return 2; }
  # 'pasta/' = repositorio aninhado; de link o git grava so o caminho.
  while IFS= read -r -d '' f; do
    case "$f" in */) continue ;; esac
    [ -h "$dir/$f" ] || printf '%s\0' "$f"
  done < "$_TMP/ls" > "$_TMP/novos"
  [ -s "$_TMP/novos" ] || return 0
  # -I pula binario, como o git diff.
  ( cd "$dir" && xargs -0 sh -c 'LC_ALL=C grep -IhE -e "$0" -- "$@"; [ $? -lt 2 ]' "$_UNION" < "$_TMP/novos" ) > "$_TMP/hits" 2>/dev/null ||
    { _unverified "nao foi possivel ler os arquivos novos em '$dir'"; return 2; }
  scan_file "$_TMP/hits"
}

# scan_push <dir> <ref> <remoto>
scan_push() {
  local dir="$1" src="$2" base="refs/remotes/$3" up='@{upstream}' b refs
  # Ref criada pelo proprio comando ainda nao existe: ela nasce do HEAD.
  if [ "$src" != HEAD ]; then
    if _g "$dir" rev-parse --quiet --verify "$src^{commit}" >/dev/null; then up="$src@{upstream}"; else src=HEAD; fi
  fi
  if _g "$dir" "${_DIFF[@]}" "$up...$src" -- > "$_TMP/diff"; then scan_file "$_TMP/diff" 1; return; fi
  if ! _g "$dir" rev-parse --quiet --verify "$src" >/dev/null; then
    _g "$dir" rev-parse --git-dir >/dev/null && return 0   # sem commit nenhum: nada a enviar
    _unverified "'$dir' nao e um repositorio git"; return 2
  fi
  # Sem upstream: compara com o ramo padrao do remoto; sem ele, o push leva o historico inteiro.
  refs="$(_g "$dir" for-each-ref '--format=%(refname)' "$base/HEAD" "$base/main" "$base/master")"
  for b in "$base/HEAD" "$base/main" "$base/master"; do
    case $'\n'"$refs"$'\n' in *$'\n'"$b"$'\n'*) ;; *) continue ;; esac
    if _g "$dir" "${_DIFF[@]}" "$b...$src" -- > "$_TMP/diff"; then scan_file "$_TMP/diff" 1; return; fi
  done
  _g "$dir" "${_DIFF[@]}" "$_EMPTY_TREE" "$src" -- > "$_TMP/diff" || { _unverified "o git diff falhou em '$dir'"; return 2; }
  scan_file "$_TMP/diff" 1
}

# "P:<pasta>" -> _DIR; "W:<motivo>" ou pasta inexistente -> 2.
_dir() {
  case "$1" in W:*) _unverified "${1#W:}"; return 2 ;; esac
  _DIR="${1#P:}"
  case "$_DIR" in [A-Za-z]:*) command -v cygpath >/dev/null 2>&1 && _DIR="$(cygpath -u -- "$_DIR")" ;; esac
  [ -d "$_DIR" ] || { _unverified "a pasta '$_DIR' ainda nao existe"; return 2; }
}

_list() { _L=(); [ -z "$1" ] || IFS=$'\036' read -r -a _L <<< "$1"; }

# scan_commit <dir> <arvore inteira> <arquivos>, com os `git add` anteriores em _ADDS.
scan_commit() {
  local whole="$2" a d all unt ign paths dir
  _dir "$1" || return 2
  dir="$_DIR"
  for a in ${_ADDS[@]+"${_ADDS[@]}"}; do
    IFS=$'\037' read -r _ d all unt ign paths <<< "$a"
    # O diff da arvore inteira contra o HEAD ja cobre o que esta no index.
    [ "$all" = 1 ] && _dir "$d" && [ "$_DIR" = "$dir" ] && whole=1
  done
  if [ "$whole" = 1 ]; then scan_worktree "$dir" || return; else scan_staged "$dir" || return; fi
  _list "$3"
  if [ "${#_L[@]}" -gt 0 ] && [ "$whole" != 1 ]; then scan_worktree "$dir" "${_L[@]}" || return; fi
  for a in ${_ADDS[@]+"${_ADDS[@]}"}; do
    IFS=$'\037' read -r _ d all unt ign paths <<< "$a"
    _dir "$d" || return 2
    _list "$paths"; [ "$all" = 1 ] && _L=()
    if [ "$whole" != 1 ] || [ "$_DIR" != "$dir" ]; then scan_worktree "$_DIR" ${_L[@]+"${_L[@]}"} || return; fi
    if [ "$unt" = 1 ]; then scan_untracked "$_DIR" "$all" "$ign" ${_L[@]+"${_L[@]}"} || return; fi
  done
}

# Roda em segundo plano (ver main). Grava em $_TMP: achado (motivo com segredo) e incerto.
verify_command() {
  local command="$1" ps="$2" base="$3" cited_commit="$4" cited_push="$5"
  local line op a b c d e rc seen=' ' ref
  _ADDS=(); _UNION="$(_union)"
  git_operations "$command" "$ps" "$base" > "$_TMP/ops" || { echo 'Nao foi possivel verificar segredos no diff. Confirmacao exigida.' > "$_TMP/incerto"; return; }
  while IFS= read -r line; do
    IFS=$'\037' read -r op a b c d e <<< "$line"
    _WHY=''; _NAMES=''; rc=0
    case "$op" in
      add) _ADDS+=("$line"); continue ;;
      commit) scan_commit "$a" "$b" "$c"; rc=$?; _ADDS=() ;;
      push)
        seen="$seen$op "
        [ "$b" = 1 ] && continue
        if ! _dir "$a"; then rc=2
        elif [ -n "$c" ]; then _unverified "$c"; rc=2
        else
          _list "$e"
          for ref in "${_L[@]}"; do scan_push "$_DIR" "$ref" "$d"; rc=$?; [ "$rc" -eq 0 ] || break; done
        fi ;;
      *) continue ;;
    esac
    seen="$seen$op "
    if [ "$rc" -eq 1 ]; then printf '%s\n' "$_NAMES" | format_secret_reason "O $op" > "$_TMP/achado"; return; fi
    [ "$rc" -eq 0 ] || echo "Nao foi possivel verificar segredos no $op: $_WHY. Confirmacao exigida." >> "$_TMP/incerto"
  done < "$_TMP/ops"
  # O texto cita git commit/push, mas nenhum comando reconhecido o executa (ex.: dentro de aspas,
  # ssh, script inline). Sem saber se roda, vale a varredura da pasta da sessao; erro aqui cala.
  _NAMES=''
  case "$seen" in *' commit '*) ;; *) [ "$cited_commit" = 1 ] && { scan_staged "$base"; [ $? -eq 1 ] && printf '%s\n' "$_NAMES" | format_secret_reason 'O commit' > "$_TMP/achado"; } ;; esac
  case "$seen" in *' push '*) ;; *) [ "$cited_push" = 1 ] && { scan_push "$base" HEAD origin; [ $? -eq 1 ] && printf '%s\n' "$_NAMES" | format_secret_reason 'O push' > "$_TMP/achado"; } ;; esac
  return 0
}

# PURA: achados (nomes no stdin) -> texto curto do motivo. Espelha Format-SecretReason.
format_secret_reason() {
  local ctx="${1-}" names
  names="$(sort -u | paste -sd ',' - | sed 's/,/, /g')"
  [ -z "$names" ] && names='(indeterminado)'
  printf '%s contem possivel segredo (%s). Confirmacao exigida — revise antes de prosseguir.' "$ctx" "$names"
}

# Aviso unico (1x/dia, NUNCA bloqueia) quando a camada ASK degrada por dep ausente.
# Sem isso, a falta de jq/lib desliga o guard em SILENCIO (fail-OPEN) — Y4 do e2e.
# Sai como systemMessage no STDOUT: stderr de hook com exit 0 vai so para o debug log (sonda com
# claude -p, 2026-09-12), e o dispatcher repassa o systemMessage de saida sem decisao. JSON fixo por
# printf -- o jq pode ser justamente o que falta; $1 e' sempre um rotulo literal deste arquivo.
_sdd_ask_degraded() {
  local m="${TMPDIR:-/tmp}/.sdd-ask-degraded.secret.$(date +%Y%m%d 2>/dev/null)"
  [ -e "$m" ] && return 0
  printf '{"systemMessage":"[sdd] aviso: %s ausente - guards interativos (.sh) INATIVOS (passthrough: segredo). Instale para reativar a camada ASK."}\n' "'$1'"
  : > "$m" 2>/dev/null || true
}

main() {
  command -v jq >/dev/null 2>&1 || { _sdd_ask_degraded jq; exit 0; }
  command -v find_secret_match >/dev/null 2>&1 || { _sdd_ask_degraded 'lib de hooks'; exit 0; }   # lib ausente -> passthrough
  # Sem `grep -E` funcional toda deteccao daria "nao" — avisa em vez de fingir que verificou.
  printf 'x\n' | grep -qE 'x' 2>/dev/null || { _sdd_ask_degraded 'grep -E'; exit 0; }
  local raw; raw="$(cat)" || exit 0
  [[ $raw != *[![:space:]]* ]] && exit 0
  # Um jq so, campos separados por \x1f; o comando por ultimo, com o resto inteiro (ver destructive-guard.sh).
  local tool command base modo us=$'\037'
  raw="$(printf '%s' "$raw" | jq -r '[.tool_name, .permission_mode, .cwd, (.tool_input.command? // "")]
    | map(. // "" | tostring) | join("\u001f")' 2>/dev/null)" || exit 0
  # O jq do Windows grava CRLF, e `\` + CR + LF nao casa com a continuacao de linha dos detectores.
  case "$raw" in *$'\r\n'*) raw="${raw//$'\r\n'/$'\n'}" ;; esac
  tool="${raw%%"$us"*}"; raw="${raw#*"$us"}"
  modo="${raw%%"$us"*}"; raw="${raw#*"$us"}"
  base="${raw%%"$us"*}"; command="${raw#*"$us"}"
  case "$tool" in Bash|PowerShell) ;; *) exit 0 ;; esac   # PowerShell: tool nativa do Windows
  [[ $command != *[![:space:]]* ]] && exit 0

  # Leitura/exfiltracao de arquivo de segredo (independe de git) -> ask
  if is_secret_read "$command"; then
    emit_decision ask 'Comando le um arquivo de segredo (.env/chave). Confirmacao exigida.'
    exit 0
  fi

  local is_commit=0 is_push=0
  is_git_subcommand "$command" commit && is_commit=1
  is_git_subcommand "$command" push   && is_push=1
  { [ "$is_commit" -eq 0 ] && [ "$is_push" -eq 0 ]; } && exit 0   # nao relevante -> passthrough

  # Daqui e' relevante: erro = ask (fail-safe assimetrico) — inclusive erro do motor de regex.
  local ps=0 ms="$_GUARD_BUDGET_MS" pid wd reason
  [ "$tool" = PowerShell ] && ps=1
  { [ -n "$base" ] && [ -d "$base" ]; } || base="$PWD"
  case "${SDD_SECRET_GUARD_BUDGET_MS:-}" in ''|*[!0-9]*) ;; *) [ "$SDD_SECRET_GUARD_BUDGET_MS" -lt "$ms" ] && ms="$SDD_SECRET_GUARD_BUDGET_MS" ;; esac
  # bypassPermissions/auto: so segredo ACHADO interrompe; duvida passa. O pre-commit segue barrando.
  local duvida_passa=0
  case "$modo" in bypassPermissions|auto) duvida_passa=1 ;; esac
  _TMP="$(mktemp -d 2>/dev/null)" || { [ "$duvida_passa" -eq 1 ] && exit 0; emit_decision ask 'Nao foi possivel verificar segredos no diff. Confirmacao exigida.'; exit 0; }
  if [ "$ms" -eq 0 ]; then : > "$_TMP/prazo"
  else
    verify_command "$command" "$ps" "$base" "$is_commit" "$is_push" >/dev/null 2>&1 &
    pid=$!
    # Vigia: vencido o prazo, marca e derruba a verificacao. Sem os redirecionamentos, o `sleep`
    # seguraria o stdout do hook aberto e o harness esperaria por ele.
    ( sleep "$((ms / 1000)).$(printf '%03d' $((ms % 1000)))" & s=$!
      trap 'kill "$s" 2>/dev/null; exit 0' TERM
      wait "$s"; : > "$_TMP/prazo"; command -v pkill >/dev/null 2>&1 && pkill -P "$pid"; kill "$pid"
    ) >/dev/null 2>&1 </dev/null &
    wd=$!
    wait "$pid" 2>/dev/null
    [ $? -eq 0 ] || [ -e "$_TMP/prazo" ] || echo 'Nao foi possivel verificar segredos no diff. Confirmacao exigida.' >> "$_TMP/incerto"
    kill "$wd" 2>/dev/null
  fi
  if [ -e "$_TMP/prazo" ] && [ ! -s "$_TMP/achado" ]; then
    local alvo=commit; [ "$is_commit" -eq 1 ] || alvo=push
    echo "Nao foi possivel verificar segredos no $alvo: a varredura nao terminou no prazo do guard. Confirmacao exigida." >> "$_TMP/incerto"
  fi
  [ "$duvida_passa" -eq 1 ] && rm -f "$_TMP/incerto"
  reason="$(cat "$_TMP/achado" "$_TMP/incerto" 2>/dev/null | awk '!v[$0]++' | paste -sd ' ' -)"
  rm -rf "$_TMP" 2>/dev/null
  [ -n "$reason" ] && emit_decision ask "$reason"
  exit 0   # relevante mas sem segredo -> passthrough
}

# Guard: roda o fluxo so quando executado, nao quando sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main; fi
