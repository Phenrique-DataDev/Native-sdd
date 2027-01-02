#!/usr/bin/env bash
# bootstrap.sh — bootstrap remoto do Native-SDD (Linux e macOS): baixa a última release (tag) do espelho
# público e delega ao onboarding/install.sh, sem exigir repo clonado nem git/gh (só bash + curl + tar).
#
# Release, não main (com main, qualquer push mudava o que o usuário executava): resolve a tag por
# api.github.com/repos/<owner>/<repo>/releases/latest (lida com sed, sem jq), baixa o asset
# native-sdd-<tag>.tar.gz e confere o sha256 contra o digest da API antes de extrair. A main é opt-in:
# `--ref main` (ou `--ref=main`), consumido aqui e removido antes do repasse ao install.sh. Se a API falhar
# (rate limit de 60/h anônimo, rede, espelho sem release), FALHA citando o `--ref main`, sem cair na main
# em silêncio.
#
# Único script do onboarding pensado para rodar SEM nada em disco (curl <raw>/bootstrap.sh | bash):
# owner/repo ficam fixos no espelho público (trocar o destino exige editar este arquivo, nunca um parâmetro).
#
# O conteúdo é MOVIDO do diretório temporário para um cache permanente em ~/.claude/.native-sdd-src ANTES de
# delegar ao install.sh: o shim do shell (nsp/sddcheck) aponta para a pasta de onde rodou, e apontaria para um
# temporário apagado.
#
# Sem flags:  curl -fsSL https://raw.githubusercontent.com/Phenrique-DataDev/Native-sdd/vX.Y.Z/onboarding/bootstrap.sh | bash
# Com flags:  curl -fsSL <mesma url> | bash -s -- --check
# Branch main: curl -fsSL <mesma url> | bash -s -- --ref main   (combina com os demais flags)
#
# Erros propagam (set -euo pipefail): falha de download/extração é fatal. O temporário é removido no trap EXIT.
#
# Limite aceito: duas instâncias em paralelo podem colidir no cache permanente (sem lock).
set -euo pipefail

step() { printf '[%-7s] %s\n' "$1" "$2"; }

# Sugestão por gerenciador de pacotes, para o erro ser acionável: imagens minimalistas (ubuntu:24.04,
# debian:12-slim) vêm sem `curl`.
suggest_install() {
    # macOS traz curl e tar (bsdtar, que aceita --strip-components) de fábrica; o brew é só a dica.
    if command -v brew >/dev/null 2>&1; then echo "brew install $1"
    elif command -v apt-get >/dev/null 2>&1; then echo "apt-get install -y $1"
    elif command -v dnf >/dev/null 2>&1; then echo "dnf install -y $1"
    elif command -v yum >/dev/null 2>&1; then echo "yum install -y $1"
    elif command -v pacman >/dev/null 2>&1; then echo "pacman -Sy --noconfirm $1"
    elif command -v apk >/dev/null 2>&1; then echo "apk add $1"
    elif command -v zypper >/dev/null 2>&1; then echo "zypper install -y $1"
    else echo "instale $1 com o gerenciador de pacotes da sua distro"
    fi
}

for cmd in curl tar; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        step FAIL "'$cmd' nao encontrado — pre-requisito deste bootstrap (bash + curl + tar)"
        step INFO "tente: $(suggest_install "$cmd")"
        exit 1
    fi
done

echo ''
echo '╔══════════════════════════════════════════╗'
echo '║   Bootstrap remoto · Native-SDD           ║'
echo '╚══════════════════════════════════════════╝'

# --ref é do bootstrap, não do install.sh: sai da lista antes do repasse. A expansão "${args[@]+...}" mais
# abaixo é porque o bash 3.2 do macOS acusa array vazio como não definido sob set -u.
ref=''
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --ref)
      if [ $# -lt 2 ]; then step FAIL '--ref exige um valor (ex.: --ref main)'; exit 1; fi
      ref="$2"; shift 2 ;;
    --ref=*) ref="${1#--ref=}"; shift ;;
    *) args+=("$1"); shift ;;
  esac
done
if [ -n "$ref" ] && ! printf '%s' "$ref" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._/-]*$'; then
  step FAIL "--ref com valor invalido: '$ref' (ex.: --ref main)"
  exit 1
fi

owner='Phenrique-DataDev'
repo='Native-sdd'
if [ -n "$ref" ]; then
  url="https://codeload.github.com/$owner/$repo/tar.gz/refs/heads/$ref"
  step INFO "ref: branch $ref (opt-in --ref; conteudo nao versionado por release)"
else
  # Padrão: a última release com tag. Falha da API é fatal — nunca cai na main em silêncio.
  api="https://api.github.com/repos/$owner/$repo/releases/latest"
  step INFO "consultando a ultima release em $api"
  # -S mostra o erro mesmo com -s; o 2>&1 leva o motivo (ex.: "error: 403") para a mensagem.
  if ! release_json="$(curl -fsSL "$api" 2>&1)"; then
    step FAIL "nao foi possivel consultar a ultima release (${release_json:-sem resposta})"
    step INFO 'para baixar o branch main em vez da release: ... | bash -s -- --ref main'
    exit 1
  fi
  # Here-string (não pipe): sem SIGPIPE sob pipefail quando o JSON é grande.
  tag="$(sed -n -E 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]+)".*/\1/p' <<<"$release_json")"
  tag="${tag%%$'\n'*}"
  if [ -z "$tag" ]; then
    step FAIL "a resposta de $api nao trouxe um tag_name valido"
    step INFO 'para baixar o branch main em vez da release: ... | bash -s -- --ref main'
    exit 1
  fi
  step INFO "release: $tag"
  # O asset native-sdd-<tag>.tar.gz é conferido contra o digest sha256 da API. Sem asset ou sem digest é
  # fatal: nunca cai no codeload sem verificação. Cobre corrupção/troca no download; NÃO cobre repositório
  # comprometido (o digest vem do mesmo GitHub). A API responde JSON indentado, um campo por linha.
  asset="native-sdd-$tag.tar.gz"
  asset_fields="$(awk -v want="$asset" '
    /"name"[[:space:]]*:/ { n = $0; sub(/.*"name"[[:space:]]*:[[:space:]]*"/, "", n); sub(/".*/, "", n); cur = (n == want) }
    cur && /"digest"[[:space:]]*:/ { d = $0; sub(/.*"digest"[[:space:]]*:[[:space:]]*"/, "", d); sub(/".*/, "", d); print "digest=" d }
    cur && /"browser_download_url"[[:space:]]*:/ { u = $0; sub(/.*"browser_download_url"[[:space:]]*:[[:space:]]*"/, "", u); sub(/".*/, "", u); print "url=" u }
  ' <<<"$release_json")"
  expected_sha="$(sed -n -E 's/^digest=sha256:([0-9a-fA-F]{64})$/\1/p' <<<"$asset_fields" | head -n 1 | tr 'A-F' 'a-f')"
  url="$(sed -n 's/^url=//p' <<<"$asset_fields" | head -n 1)"
  if [ -z "$expected_sha" ] || [ -z "$url" ]; then
    step FAIL "a release $tag nao tem o asset $asset com digest sha256 — sem hash para conferir"
    step INFO 'para baixar o branch main (sem verificacao): ... | bash -s -- --ref main'
    exit 1
  fi
  case "$url" in
    "https://github.com/$owner/$repo/releases/download/"*) ;;
    *) step FAIL "URL do asset fora de https://github.com/$owner/$repo/releases/download/: $url"; exit 1 ;;
  esac
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
permanent="$HOME/.claude/.native-sdd-src"

step INFO "baixando $url"
curl -fsSL "$url" -o "$tmp/native-sdd.tar.gz"

if [ -z "$ref" ]; then
  if command -v sha256sum >/dev/null 2>&1; then actual_sha="$(sha256sum "$tmp/native-sdd.tar.gz" | cut -d ' ' -f 1)"
  elif command -v shasum >/dev/null 2>&1; then actual_sha="$(shasum -a 256 "$tmp/native-sdd.tar.gz" | cut -d ' ' -f 1)"
  else
    step FAIL "nem sha256sum nem shasum encontrados — impossivel conferir o hash do asset"
    exit 1
  fi
  if [ "$actual_sha" != "$expected_sha" ]; then
    step FAIL "sha256 do asset nao confere (esperado $expected_sha, baixado $actual_sha) — download abortado, nada foi instalado"
    exit 1
  fi
  step INFO "sha256 conferido: $actual_sha"
fi

step INFO "extraindo em $tmp"
tar -xzf "$tmp/native-sdd.tar.gz" -C "$tmp" --strip-components=1
rm -f "$tmp/native-sdd.tar.gz"

# Sem isso, um tar sem a pasta-raiz esperada viraria um "No such file or directory" cru do bash.
if [ ! -f "$tmp/onboarding/install.sh" ]; then
  step FAIL "estrutura inesperada apos extrair o tarball — onboarding/install.sh nao encontrado em $tmp"
  exit 1
fi

# Move (não copia) para o cache permanente, substituindo a versão anterior (motivo no cabeçalho).
step INFO "persistindo em $permanent"
rm -rf "$permanent"
mkdir -p "$(dirname "$permanent")"
mv "$tmp" "$permanent"

step INFO 'delegando a onboarding/install.sh (args repassados)'
bash "$permanent/onboarding/install.sh" ${args[@]+"${args[@]}"}
