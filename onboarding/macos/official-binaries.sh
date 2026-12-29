#!/usr/bin/env bash
# official-binaries.sh (macOS) — dependências pelo binário oficial de cada projeto, sem Homebrew e sem
# sudo. Sourced pelo install-clis.sh, depois do posix/lib.sh; ao carregar só define funções.
#
# Por que existe (2026-12-24): o Homebrew parou de publicar bottles para macOS Intel em set/2026 e
# deixa de rodar em Intel em ou depois de set/2027 (docs.brew.sh/Support-Tiers). Num Mac Intel,
# `brew install node gh python …` compila do código-fonte. Os projetos seguem publicando darwin x64.
#
# Tudo vai para o HOME: o programa em ~/.local/share/native-sdd/<nome>/<versão> e o link em
# ~/.local/bin, que o bloco do ~/.zprofile já põe no PATH. Todo download é conferido contra o SHA-256
# publicado pelo projeto (fetch_verified, falha fechado).

NSDD_BIN="${HOME}/.local/bin"
NSDD_SHARE="${HOME}/.local/share/native-sdd"

# As Command Line Tools estão instaladas? Sem elas, /usr/bin/git e /usr/bin/python3 são stubs que só
# abrem a janela de instalação: `command -v` os acha, mas eles não funcionam.
have_clt() { xcode-select -p >/dev/null 2>&1; }

# Como o `have`, mas não conta o stub da Apple como ferramenta instalada.
have_real() {
  local p
  p="$(command -v "$1" 2>/dev/null)" || return 1
  case "$p" in
    /usr/bin/git|/usr/bin/python3) have_clt ;;
    *) return 0 ;;
  esac
}

# Versão da LTS mais nova do Node que tenha tarball para esta arquitetura (ex.: v26.15.1), pelo índice
# oficial. A arquitetura entra na escolha porque as prévias do Node 27 já saem sem darwin x64: "a
# última LTS" quebraria no Intel quando a 27 virar LTS (previsto para out/2027).
node_lts_version() {
  local idx want
  want="osx-$(arch_norm | sed 's/amd64/x64/')-tar"
  idx="$(curl_lim -fsSL https://nodejs.org/dist/index.tab 2>/dev/null)" || return 1
  printf '%s\n' "$idx" | awk -F '\t' -v want="$want" '
    NR == 1 { for (i = 1; i <= NF; i++) { if ($i == "lts") c = i; if ($i == "files") f = i }; next }
    c && f && $c != "-" && index("," $f ",", "," want ",") && !v { v = $1 }
    END { if (v == "") exit 1; print v }'
}

# Baixa, confere e extrai um pacote numa pasta nova; só troca a versão instalada depois que deu certo.
# uso: official_unpack <nome> <versão> <url> <url-das-somas>   (deixa o caminho em $UNPACKED)
UNPACKED=""
official_unpack() {
  local name="$1" ver="$2" url="$3" sums="$4" tmp dest file
  dest="$NSDD_SHARE/$name/$ver"; file="${url##*/}"
  tmp="$(mktemp -d)" || return 1
  if ! fetch_verified "$url" "$sums" "$tmp/$file"; then rm -rf "$tmp"; return 1; fi
  mkdir -p "$tmp/x" "$NSDD_SHARE/$name" "$NSDD_BIN" || { rm -rf "$tmp"; return 1; }
  case "$file" in
    *.tar.gz|*.zip) tar -xf "$tmp/$file" -C "$tmp/x" --strip-components 1 ;;   # o tar do macOS lê zip
    *)              cp "$tmp/$file" "$tmp/x/$name" && chmod +x "$tmp/x/$name" ;;
  esac || { step FAIL "$name: não consegui extrair $file"; rm -rf "$tmp"; return 1; }
  rm -rf "$dest" && mv "$tmp/x" "$dest" || { rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
  UNPACKED="$dest"
}

# Liga binários da pasta instalada no ~/.local/bin. Confere todos, e se o primeiro executa, antes do
# primeiro link: ou troca o conjunto, ou não troca nada. uso: official_link <pasta> <rel> [<rel>…]
official_link() {
  local dir="$1" rel; shift
  for rel in "$@"; do
    [ -x "$dir/$rel" ] || { step FAIL "binário esperado não veio no pacote: $rel"; return 1; }
  done
  runs_here "$dir/$1" || return 1
  for rel in "$@"; do
    ln -sf "$dir/$rel" "$NSDD_BIN/${rel##*/}" || return 1
  done
}

# Versão mais recente publicada de uma ferramenta (a tag da release; no node, a LTS).
# uso: official_latest <rg|gh|node|yq|uv|jq>
official_latest() {
  case "$1" in
    rg)   github_latest_tag BurntSushi/ripgrep ;;
    uv)   github_latest_tag astral-sh/uv ;;
    gh)   github_latest_tag cli/cli ;;
    yq)   github_latest_tag mikefarah/yq ;;
    jq)   github_latest_tag jqlang/jq ;;
    node) node_lts_version ;;
    *)    return 1 ;;
  esac
}

# Versão instalada por este script (o nome da pasta); vazio com rc=1 se a ferramenta em uso veio de
# outro lugar (mise, Homebrew, sistema): essa não é nossa para atualizar.
# uso: official_installed <cmd> [<nome-da-pasta>]
official_installed() {
  local cmd="$1" name="${2:-$1}" alvo
  [ "$(command -v "$cmd" 2>/dev/null)" = "$NSDD_BIN/$cmd" ] || return 1
  alvo="$(readlink "$NSDD_BIN/$cmd")" || return 1
  case "$alvo" in "$NSDD_SHARE/$name/"*) ;; *) return 1 ;; esac
  alvo="${alvo#"$NSDD_SHARE/$name/"}"
  printf '%s\n' "${alvo%%/*}"
}

# Apaga as outras versões de uma ferramenta, depois que a nova entrou. uso: official_prune <nome> <versão>
official_prune() {
  local d
  for d in "$NSDD_SHARE/$1"/*; do
    if [ -d "$d" ] && [ "${d##*/}" != "$2" ]; then rm -rf "$d"; fi
  done
}

# uso: official_install <rg|gh|node|yq|uv|jq> <versão, de official_latest>
official_install() {
  local t="$1" tag="$2" ver="${2#v}" a gh="https://github.com" base
  a="$(uname -m)"; [ "$a" = arm64 ] && a=aarch64
  case "$t" in
    rg)
      base="$gh/BurntSushi/ripgrep/releases/download/$tag/ripgrep-$tag-$a-apple-darwin.tar.gz"
      official_unpack rg "$tag" "$base" "$base.sha256" && official_link "$UNPACKED" rg ;;
    uv)
      base="$gh/astral-sh/uv/releases/download/$tag/uv-$a-apple-darwin.tar.gz"
      official_unpack uv "$tag" "$base" "$base.sha256" && official_link "$UNPACKED" uv uvx ;;
    gh)
      base="$gh/cli/cli/releases/download/$tag"
      official_unpack gh "$tag" "$base/gh_${ver}_macOS_$(arch_norm).zip" "$base/gh_${ver}_checksums.txt" \
        && official_link "$UNPACKED" bin/gh ;;
    yq)
      base="$gh/mikefarah/yq/releases/download/$tag"
      official_unpack yq "$tag" "$base/yq_darwin_$(arch_norm)" "$base/checksums-bsd" \
        && official_link "$UNPACKED" yq ;;
    jq)
      base="$gh/jqlang/jq/releases/download/$tag"
      official_unpack jq "$tag" "$base/jq-macos-$(arch_norm)" "$base/sha256sum.txt" \
        && official_link "$UNPACKED" jq ;;
    node)
      base="https://nodejs.org/dist/$tag"
      official_unpack node "$tag" "$base/node-$tag-darwin-$(arch_norm | sed 's/amd64/x64/').tar.gz" "$base/SHASUMS256.txt" \
        || return 1
      # Antes do link: interrompido entre os dois, o node ficaria "instalado" sem o prefixo para sempre.
      # Sem isto o `npm install -g` põe o comando dentro da pasta da versão, fora do PATH. É o npmrc
      # embutido do npm desta pasta: não toca no ~/.npmrc, que continua mandando se existir.
      printf 'prefix=${HOME}/.local\n' >> "$UNPACKED/lib/node_modules/npm/npmrc" \
        && official_link "$UNPACKED" bin/node bin/npm bin/npx ;;
    *) return 1 ;;
  esac
}
