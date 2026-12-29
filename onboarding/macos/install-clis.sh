#!/usr/bin/env bash
# install-clis.sh (macOS) — instala as dependências do ambiente dev/dados. Idempotente. Equivalente do
# onboarding/linux/install-clis.sh e do onboarding/windows/install-clis.ps1. Dois caminhos:
#   Apple Silicon: Homebrew, chamado só se faltar alguma ferramenta que venha dele (pede sudo).
#   Intel:         binário oficial de cada projeto em ~/.local, sem Homebrew e sem sudo (o porquê
#                  está em official-binaries.sh). NO_BREW=1 usa este caminho também no Apple Silicon.
# Nos dois, o PowerShell vem do tarball oficial para ~/.local.
#
# Pode ser executado direto ou via onboarding/macos/apply.sh. Honra:
#   --check     só relata o que falta (não instala/escreve)
#   --dry-run   mostra cada ação, sem executar
#   --upgrade   atualiza o que este instalador pôs em ~/.local; o que veio de outro lugar fica como está
# Variáveis de ambiente equivalentes: CHECK=1 / DRYRUN=1 / UPGRADE=1. NONINTERACTIVE=1 nunca pede senha.
#
# Validado nos runners arm64 macos-15 e macos-26 do GitHub Actions e num Mac físico Intel (macOS 26,
# 2026-12-24, onboarding/tests/e2e-macos-local.sh). O runner já traz Homebrew, git, gh, node, jq, yq e
# pwsh — então a INSTALAÇÃO DO HOMEBREW do zero não é exercida lá, nem o sudo_prime (o sudo do runner
# não pede senha). Declarado, não esquecido.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../posix/lib.sh
. "$SCRIPT_DIR/../posix/lib.sh"
# shellcheck source=official-binaries.sh
. "$SCRIPT_DIR/official-binaries.sh"

# --- modo (args ou env) ---------------------------------------------------
CHECK="${CHECK:-0}"
DRYRUN="${DRYRUN:-0}"
UPGRADE="${UPGRADE:-0}"
for arg in "$@"; do
  case "$arg" in
    --check)   CHECK=1 ;;
    --dry-run) DRYRUN=1 ;;
    --upgrade) UPGRADE=1 ;;
  esac
done

# sudo só quando não-root e disponível (quem precisa dele aqui é o instalador do Homebrew).
SUDO=""
if [ "$(id -u)" -ne 0 ] && have sudo; then SUDO="sudo"; fi

export HOMEBREW_NO_ENV_HINTS=1

# Intel não tem mais bottle no Homebrew: vai de binário oficial. O `sysctl` separa o Intel de verdade
# do Apple Silicon rodando sob Rosetta, onde `uname -m` também diz x86_64.
if [ -z "${NO_BREW:-}" ]; then
  if [ "$(uname -m)" = "x86_64" ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != "1" ]; then
    NO_BREW=1
  else
    NO_BREW=0
  fi
fi

# Prefixo padrão do Homebrew por arquitetura (doc do Homebrew): Apple Silicon usa /opt/homebrew;
# Intel usa /usr/local. Nenhum dos dois entra no PATH de um processo novo sem `brew shellenv`.
brew_prefix() {
  case "$(uname -m)" in
    arm64) echo /opt/homebrew ;;
    *)     echo /usr/local ;;
  esac
}

# Carrega o brew no PATH DESTE processo, se ele existir no prefixo padrão.
load_brew() {
  local b
  b="$(brew_prefix)/bin/brew"
  if [ -x "$b" ]; then eval "$("$b" shellenv)"; fi
}

# Autentica o sudo UMA vez, antes de tudo, e mantém a credencial viva até o fim do A1.
# Por quê: com NONINTERACTIVE=1 o instalador do Homebrew só chama `sudo -n` e ABORTA sem credencial
# em cache ("Need sudo access on macOS"); a instalação das Command Line Tools pode passar dos 5 min do
# timestamp do sudo. O teste é o TERMINAL DE CONTROLE
# (/dev/tty), não o stdin: no `curl … | bash` do bootstrap o stdin é o pipe (`[ -t 0 ]` falso), mas o
# sudo pede a senha no /dev/tty mesmo assim. Keep-alive no molde do mathiasbynens/dotfiles (.macos),
# com saída em /dev/null — senão o `$(…)` de quem captura a saída esperaria o loop.
# Sem terminal e sem cache (CI sem NOPASSWD), não pede nada: quem precisar de sudo falha visível.
SUDO_KEEPALIVE_PID=""
sudo_prime() {
  { [ -n "$SUDO" ] && [ "$CHECK" != "1" ] && [ "$DRYRUN" != "1" ]; } || return 0
  if ! sudo -n true 2>/dev/null; then
    [ "${NONINTERACTIVE:-0}" != "1" ] || return 0
    ( : </dev/tty ) 2>/dev/null || return 0
    step INFO "o Homebrew precisa de sudo — informe a senha de administrador"
    sudo -v </dev/tty || { step INFO "sudo não autenticado — o que depende dele vai falhar"; return 0; }
  fi
  ( while sudo -n true 2>/dev/null; do sleep 60; kill -0 "$$" 2>/dev/null || exit 0; done ) >/dev/null 2>&1 &
  SUDO_KEEPALIVE_PID=$!
  trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT
}

# Preguiçoso: quem chama é o ensure_formula, na primeira ferramenta que falta. Com tudo já no PATH (por
# mise, asdf ou outro gerenciador) o Homebrew não é instalado nem a senha pedida.
BREW_TRIED=0
ensure_brew() {
  if [ "$BREW_TRIED" = "1" ]; then return 0; fi
  BREW_TRIED=1
  load_brew
  if ! have brew; then sudo_prime; fi
  if have brew; then step SKIP "Homebrew já instalado ($(brew --prefix))"; mark_skipped; return 0; fi
  step RUN "instalando Homebrew (script oficial; instala as Command Line Tools se faltarem)"
  # NONINTERACTIVE=1 dispensa as confirmações, mas NÃO a senha: a credencial vem do sudo_prime.
  if run /bin/bash -c 'NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'; then
    load_brew
    if [ "$DRYRUN" = "1" ] || have brew; then step OK "Homebrew"; mark_installed; return 0; fi
  fi
  step FAIL "Homebrew"
  step INFO "instale à mão (https://brew.sh) e rode de novo — as demais deps dependem dele"
  mark_failed brew
}

# Command Line Tools da Apple: git e python3. O instalador do Homebrew as traz; sem ele, pede ao macOS.
# A instalação é uma janela do sistema e segue em paralelo, então aqui só dá para pedir e avisar.
ensure_clt() {
  if have_clt; then step SKIP "Command Line Tools já instaladas"; mark_skipped; return 0; fi
  if have_real git && have_real python3; then step SKIP "git e python3 já instalados"; mark_skipped; return 0; fi
  if [ "$CHECK" = "1" ]; then step INFO "Command Line Tools faltando (git e python3)"; return 0; fi
  step RUN "pedindo ao macOS as Command Line Tools (git e python3)"
  if run xcode-select --install && [ "$DRYRUN" = "1" ]; then return 0; fi
  step FAIL "Command Line Tools: conclua a instalação na janela do macOS e rode de novo"
  mark_failed command-line-tools
}

# Com --upgrade, diz se a ferramenta que já existe deve ser reinstalada: só se foi este instalador que a
# pôs lá e há versão mais nova, que fica em $LATEST. Senão imprime o SKIP e devolve 1.
# uso: wants_upgrade <cmd> <nome-da-pasta> <comando-que-dá-a-versão-mais-nova…>
LATEST=""
wants_upgrade() {
  local cmd="$1" name="$2" cur; shift 2
  LATEST=""
  if [ "$UPGRADE" != "1" ]; then step SKIP "$cmd já instalado"; mark_skipped; return 1; fi
  if ! cur="$(official_installed "$cmd" "$name")"; then
    step SKIP "$cmd não foi instalado por aqui ($(command -v "$cmd")) — atualize por onde o instalou"
    mark_skipped; return 1
  fi
  if ! LATEST="$("$@")"; then
    step WARN "$cmd: não consegui consultar a versão mais nova — fica a $cur"; mark_warn; return 1
  fi
  # `sort -V`: a release marcada como "latest" pode ser a correção de uma linha antiga; nunca rebaixa.
  if [ "$cur" = "$LATEST" ] || [ "$(printf '%s\n' "${cur#v}" "${LATEST#v}" | sort -V | tail -1)" = "${cur#v}" ]; then
    step SKIP "$cmd já está na mais nova ($cur)"; mark_skipped; return 1
  fi
  step INFO "$cmd: $cur -> $LATEST"
}

# Instala uma ferramenta pelo binário oficial do projeto, em ~/.local. uso: ensure_official <cmd>
ensure_official() {
  local cmd="$1" ver=""
  if have "$cmd"; then
    wants_upgrade "$cmd" "$cmd" official_latest "$cmd" || return 0
    ver="$LATEST"
  fi
  if [ "$CHECK" = "1" ]; then [ -n "$ver" ] || step INFO "$cmd faltando"; return 0; fi
  step RUN "instalando $cmd (binário oficial, em ~/.local)"
  if [ "$DRYRUN" = "1" ]; then step DRY "baixar $cmd, conferir o SHA-256 e ligar em ~/.local/bin"; return 0; fi
  if { [ -n "$ver" ] || ver="$(official_latest "$cmd")"; } && official_install "$cmd" "$ver" && have "$cmd"; then
    official_prune "$cmd" "$ver"
    step OK "$cmd"; mark_installed
  else step FAIL "$cmd"; mark_failed "$cmd"; fi
}

# Instala uma ferramenta por fórmula do Homebrew. Idempotente (pula o que o PATH já resolve).
# uso: ensure_formula <cmd> <formula>
ensure_formula() {
  local cmd="$1" f="$2"
  if have_real "$cmd"; then step SKIP "$cmd já instalado"; mark_skipped; return 0; fi
  if [ "$CHECK" = "1" ]; then step INFO "$cmd faltando"; return 0; fi
  ensure_brew
  if ! have brew && [ "$DRYRUN" != "1" ]; then
    step FAIL "$cmd: Homebrew indisponível"; mark_failed "$cmd"; return 0
  fi
  step RUN "instalando $cmd (brew install $f)"
  if run brew install "$f"; then step OK "$cmd"; mark_installed
  else step FAIL "$cmd ($f)"; mark_failed "$cmd"; fi
}

# PowerShell 7: runtime do framework. Tarball oficial — o método "binary archive" da doc da Microsoft,
# mas em ~/.local em vez de /usr/local (2026-12-24): dispensa sudo, funciona em conta sem admin e onde
# o /usr/local/bin não é legível pelo usuário (visto num Mac real, modo 700). Nada se perde: o app
# aberto pelo Dock não tem nenhum dos dois no PATH.
# A fórmula `powershell` do brew TEM bottle no arm64 (7.6.6, conferido na API do Homebrew em
# 2026-09-11), mas não no Intel, e puxa `dotnet`: trocar custaria dois caminhos. Fica o tarball, que
# serve aos dois (PWSH_VIA_BREW_NO_ARM64, gate 3/5 — o "compila do fonte" daqui estava desatualizado).
ensure_pwsh() {
  local ver=""
  if have pwsh; then
    wants_upgrade pwsh powershell pwsh_latest_strict || return 0
    ver="$LATEST"
  fi
  if [ "$CHECK" = "1" ]; then [ -n "$ver" ] || step INFO "PowerShell 7 faltando"; return 0; fi
  if [ -z "$ver" ] && [ "$DRYRUN" != "1" ]; then ver="$(pwsh_latest_version)"; fi
  step RUN "instalando PowerShell 7 (tarball oficial osx-$(arch_norm | sed 's/amd64/x64/'))"
  if SUDO="" posix_install_pwsh_tarball osx "$NSDD_SHARE/powershell/${ver:-7}" "$NSDD_BIN" "$ver" \
     && { [ "$DRYRUN" = "1" ] || have pwsh; }; then
    if [ "$DRYRUN" != "1" ]; then official_prune powershell "$ver"; fi
    step OK "PowerShell 7"; mark_installed
  else
    step FAIL "PowerShell 7"; mark_failed pwsh
  fi
}

# Claude Code: script oficial (a doc cobre macOS). Instala em ~/.local/bin.
ensure_claude() {
  if have claude; then step SKIP "Claude Code já instalado"; mark_skipped; return 0; fi
  if [ "$CHECK" = "1" ]; then step INFO "Claude Code faltando"; return 0; fi
  step RUN "instalando Claude Code (script oficial)"
  # pipefail: sem ele, um curl que falha entrega entrada vazia ao bash, que sai 0, e o passo dizia OK.
  if run bash -c "set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash" \
     && { [ "$DRYRUN" = "1" ] || have claude; }; then
    step OK "Claude Code"; mark_installed
  else step FAIL "Claude Code"; mark_failed claude-code; fi
}

# --- execução -------------------------------------------------------------
main() {
  if [ "$(uname -s)" != "Darwin" ]; then
    step FAIL "este instalador é do macOS (uname: $(uname -s)) — use onboarding/install.sh"
    return 2
  fi
  # Terminal sob Rosetta num Apple Silicon: `uname -m` diz x86_64 para tudo que roda daqui, e o Homebrew
  # e os binários viriam na arquitetura errada. Recomeça como arm64.
  if [ "$(uname -m)" = x86_64 ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] \
     && arch -arm64 /usr/bin/true 2>/dev/null; then
    step INFO "terminal sob Rosetta: recomeçando como arm64"
    exec arch -arm64 /bin/bash "$SCRIPT_DIR/install-clis.sh" "$@"
  fi
  step INFO "macOS $(sw_vers -productVersion 2>/dev/null || echo ?) | arch: $(uname -m) | sudo: ${SUDO:-(root)}"

  # O que os métodos oficiais instalam fica aqui; sem isto a conferência pós-instalação não acha.
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
  load_brew

  if [ "$NO_BREW" = "1" ]; then
    step INFO "Dependências (binários oficiais em ~/.local, sem Homebrew):"
    ensure_clt
    local t
    for t in rg jq gh node yq uv; do ensure_official "$t"; done
  else
    step INFO "Dependências:"
    ensure_formula git     git
    ensure_formula python3 python
    ensure_formula rg      ripgrep
    ensure_formula jq      jq
    ensure_formula gh      gh
    # node: a fórmula do brew é a current, não a LTS. node@<LTS> é keg-only (fora do PATH sem link
    # manual), e qualquer versão recente serve ao que o onboarding instala (INST-09, 2026-10-15).
    ensure_formula node    node
    ensure_formula yq      yq
    ensure_formula uv      uv
  fi
  ensure_pwsh

  step INFO "Claude Code:"
  ensure_claude

  print_a1_summary
}

main "$@"
