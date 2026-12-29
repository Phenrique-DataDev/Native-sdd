#!/usr/bin/env bash
# lib.sh (POSIX) — helpers compartilhados pelos install-clis.sh de Linux e macOS. Sourced; ao carregar
# só define funções e variáveis (sem efeito colateral). Espelha o Write-Step/summary do lado Windows.
#
# Contrato com quem faz source: CHECK, DRYRUN e SUDO definidos (ou vazios) antes de chamar as funções
# — o `run` honra DRYRUN; o instalador de tarball usa ${SUDO:-}.
# Portável para bash 3.2 (o do macOS): sem arrays associativos, `local -`, mapfile nem ${x,,}.

step() { printf '[%-7s] %s\n' "$1" "$2"; }
have() { command -v "$1" >/dev/null 2>&1; }

# Executa respeitando --dry-run (em check nunca chega aqui).
run() {
  if [ "${DRYRUN:-0}" = "1" ]; then step DRY "$*"; return 0; fi
  "$@"
}

# --- contadores p/ summary ------------------------------------------------
N_INSTALLED=0; N_SKIPPED=0; N_WARN=0; N_FAILED=0; FAILURES=""
mark_installed() { N_INSTALLED=$((N_INSTALLED+1)); }
mark_skipped()   { N_SKIPPED=$((N_SKIPPED+1)); }
mark_warn()      { N_WARN=$((N_WARN+1)); }
mark_failed()    { N_FAILED=$((N_FAILED+1)); FAILURES="${FAILURES}${FAILURES:+, }$1"; }

# Imprime o SUMMARY do A1; devolve 1 se algo falhou.
print_a1_summary() {
  echo ''
  echo '──────────── A1 SUMMARY ────────────'
  printf '  Instalado : %s\n' "$N_INSTALLED"
  printf '  Pulado    : %s\n' "$N_SKIPPED"
  [ "$N_WARN" -gt 0 ]   && printf '  Avisos    : %s\n' "$N_WARN"
  printf '  Falhou    : %s\n' "$N_FAILED"
  [ "$N_FAILED" -gt 0 ] && printf '  Falhas    : %s\n' "$FAILURES"
  echo '────────────────────────────────────'
  [ "$N_FAILED" -gt 0 ] && return 1 || return 0
}

# Arquitetura normalizada (amd64/arm64). O Linux diz `aarch64`; o macOS diz `arm64`.
arch_norm() {
  case "$(uname -m)" in
    x86_64)        echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *)             uname -m ;;
  esac
}

# SHA-256 de um arquivo, em minúsculas (sha256sum no Linux, shasum no macOS).
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi \
    | awk '{ print tolower($1) }'
}

# curl com limite: desiste se não conectar em 20 s ou se a rede passar 60 s abaixo de 1 KB/s. Sem isto,
# um servidor que para no meio deixava o instalador esperando para sempre.
curl_lim() { curl --connect-timeout 20 --speed-limit 1024 --speed-time 60 "$@"; }

# Tag da última release estável, pelo redirect de /releases/latest. Não usa a API do GitHub, que sem
# token aceita 60 chamadas por hora por IP. Vazio (rc=1) se a rede falhar ou não houver tag na URL.
# uso: github_latest_tag <dono/repo>
github_latest_tag() {
  local url
  url="$(curl_lim -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" 2>/dev/null)" || return 1
  case "$url" in
    */releases/tag/?*) printf '%s\n' "${url##*/}" ;;
    *) return 1 ;;
  esac
}

# SHA-256 de <nome> num arquivo de somas. Aceita os formatos dos projetos que instalamos:
#   "<hash>  <nome>", "<hash> *<nome>" (PowerShell: UTF-16 com CRLF) e "SHA256 (<nome>) = <hash>" (yq).
# uso: sum_for <arquivo-de-somas> <nome>
sum_for() {
  LC_ALL=C tr -d '\000\r' < "$1" | LC_ALL=C sed "s/^$(printf '\377\376')//" | LC_ALL=C awk -v n="$2" '
    $1 == "SHA256" && $2 == "(" n ")" { h = $4 }
    { f = $2; sub(/^\*/, "", f) }
    NF == 2 && f == n && length($1) == 64 { h = $1 }
    END { if (h == "") exit 1; print tolower(h) }'
}

# Baixa <url> para <destino> e confere com a soma publicada pelo próprio projeto. Falha fechado: sem
# soma, ou com soma diferente, apaga o arquivo e devolve 1. A soma vem da mesma origem do arquivo:
# pega download truncado ou trocado no caminho, não uma release comprometida na origem.
# uso: fetch_verified <url> <url-das-somas> <destino>
fetch_verified() {
  local url="$1" sums="$2" out="$3" name want got
  name="${url##*/}"
  if ! curl_lim -fsSL --retry 2 "$url" -o "$out"; then step FAIL "download falhou: $url"; return 1; fi
  if ! curl_lim -fsSL --retry 2 "$sums" -o "$out.sums" || ! want="$(sum_for "$out.sums" "$name")"; then
    step FAIL "sem SHA-256 publicado para $name — não instalado"; rm -f "$out" "$out.sums"; return 1
  fi
  rm -f "$out.sums"
  got="$(sha256_of "$out")"
  if [ "$got" != "$want" ]; then
    step FAIL "SHA-256 de $name não confere (esperado $want, veio $got) — não instalado"
    rm -f "$out"; return 1
  fi
  step INFO "$name: SHA-256 conferido"
}

# Última versão estável do PowerShell, ou rc=1 se não deu para saber. É a que o --upgrade usa: com o
# fallback, uma consulta que falha rebaixaria quem já está numa versão mais nova que a fixa.
pwsh_latest_strict() {
  local v
  v="$(github_latest_tag PowerShell/PowerShell)" || return 1
  v="${v#v}"
  printf '%s' "$v" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' || return 1
  echo "$v"
}

# Última versão estável do PowerShell. Sem rede para o redirect, cai numa LTS conhecida: a 7.6, que
# tem suporte até nov/2028 (a 7.4 daqui saiu de suporte em nov/2026).
PWSH_FALLBACK_VERSION="7.6.11"
pwsh_latest_version() {
  if pwsh_latest_strict; then return 0; fi
  # stderr: o stdout desta função é a versão.
  step WARN "não consegui consultar a última versão do PowerShell — usando a $PWSH_FALLBACK_VERSION" >&2
  echo "$PWSH_FALLBACK_VERSION"
}

# O programa executa nesta máquina? Soma certa não garante: um projeto pode passar a exigir um sistema
# mais novo. Chamado ANTES de trocar o link, para a versão que funcionava continuar valendo.
runs_here() {
  if DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 "$1" --version >/dev/null 2>&1; then return 0; fi
  step FAIL "${1##*/}: o binário baixado não executa neste sistema"
  return 1
}

# PowerShell 7 pelo tarball oficial do GitHub — o método "binary archive" da doc da Microsoft, igual
# em Linux e macOS; muda só a plataforma do asset (linux|osx).
# uso: posix_install_pwsh_tarball <linux|osx> <dir-destino> <dir-do-link> [<versão>]
# Encadeado com &&: se um passo falha, NÃO segue criando link para um binário que não existe.
posix_install_pwsh_tarball() {
  local plat="$1" dest="$2" linkdir="$3" ver="${4:-}" a
  # Em dry-run não consulta a rede (usa o fallback só p/ exibir o comando).
  if [ -z "$ver" ]; then
    if [ "${DRYRUN:-0}" = "1" ]; then ver="$PWSH_FALLBACK_VERSION"; else ver="$(pwsh_latest_version)"; fi
  fi
  a="$(arch_norm)"
  case "$a" in
    amd64) a=x64 ;;
    arm64) a=arm64 ;;
    *) step FAIL "pwsh: arquitetura '$a' sem build oficial (a Microsoft publica só x64/arm64)"; return 1 ;;
  esac
  local base="https://github.com/PowerShell/PowerShell/releases/download/v${ver}"
  local asset="powershell-${ver}-${plat}-${a}.tar.gz" tmp
  if [ "${DRYRUN:-0}" = "1" ]; then
    step DRY "baixar o PowerShell mais recente (ex.: $asset), conferir o SHA-256 e extrair em $dest"
    step DRY "ln -sf $dest/pwsh $linkdir/pwsh"
    return 0
  fi
  tmp="$(mktemp -d)" || return 1
  fetch_verified "$base/$asset" "$base/hashes.sha256" "$tmp/$asset" \
    && ${SUDO:-} mkdir -p "$dest" "$linkdir" \
    && ${SUDO:-} tar -xzf "$tmp/$asset" -C "$dest" \
    && ${SUDO:-} chmod +x "$dest/pwsh" \
    && runs_here "$dest/pwsh" \
    && ${SUDO:-} ln -sf "$dest/pwsh" "$linkdir/pwsh"
  local rc=$?
  rm -rf "$tmp"
  return $rc
}
