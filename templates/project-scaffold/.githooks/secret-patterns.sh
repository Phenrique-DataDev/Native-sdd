#!/usr/bin/env bash
# Fonte UNICA (shell) de deteccao de segredos — espelho fiel de lib/secret-patterns.ps1.
#
# Apenas padroes de confianca HIGH (o uso do secret-guard em commit/push e' MinConfidence High).
# Sem efeitos colaterais ao ser sourced: so define funcoes (sem prompts, sem I/O).
#
# PORTABILIDADE (macOS): os regex sao ERE (`grep -E`), NAO PCRE. O grep do macOS e' BSD ("BSD grep,
# GNU compatible 2.6.0-FreeBSD", medido no runner macos-15 em 2026-09-10) e nao tem `-P`; com o erro
# engolido, o find_secret_match devolvia ZERO achados e o guard liberava tudo em silencio.
# Traducao do dialeto .NET do .ps1:  (?:…) -> (…)  ·  \s -> [[:space:]]  ·  \+ -> [+]
# O `\b` fica como esta': o grep BSD o aceita em -E (medido no mesmo runner).
#
# Paridade com o .ps1 — inclusive sob userland BSD — verificada por tools/tests/secret-guard-sh.Tests.ps1.

# Catalogo HIGH: cada item "Nome|||REGEX" (mesma ordem/semantica do Get-SecretPattern .ps1).
_SECRET_PATTERNS_HIGH=(
  "AWS Access Key ID|||\b(AKIA|ASIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA)[A-Z0-9]{16}\b"
  "GitHub token|||\bgh[pousr]_[A-Za-z0-9]{36,}\b"
  "GitHub fine-grained|||\bgithub_pat_[A-Za-z0-9_]{40,}\b"
  "Google API key|||\bAIza[0-9A-Za-z_-]{35}\b"
  "Slack token|||\bxox[abeprs]-[0-9]+-[0-9A-Za-z-]{10,}\b"
  "Private key block|||-----BEGIN (RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----"
  "JWT|||\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"
  "Stripe secret key|||\b[sr]k_live_[A-Za-z0-9]{16,}\b"
  "OpenAI/Anthropic key|||\bsk-(ant-)?[A-Za-z0-9_-]{20,}\b"
  "Azure storage key|||\bAccountKey=[A-Za-z0-9+/]{40,}={0,2}"
  "GitLab token|||\bgl((pat|dt|rt|ptt|agent|oas|soat|cbt|ffct|ft)-[0-9A-Za-z_-]{20,}|imt-[0-9A-Za-z_-]{25}([^0-9A-Za-z_-]|$))"
  "npm token|||\bnpm_[A-Za-z0-9]{36}\b"
  "PyPI token|||\bpypi-AgE[A-Za-z0-9_-]{50,}"
  "SendGrid key|||\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}"
  "Hugging Face token|||\bhf_[A-Za-z0-9]{34}\b"
  "Databricks token|||\bdapi[a-f0-9]{32}\b"
  "DigitalOcean token|||\bdo[opr]_v1_[a-f0-9]{64}\b"
  "HashiCorp Vault token|||\bhv[sb]\.[A-Za-z0-9_-]{24,}"
  "Groq/xAI key|||\b(gsk_[A-Za-z0-9]{52}|xai-[A-Za-z0-9_]{80})\b"
  "Google OAuth secret|||\bGOCSPX-[A-Za-z0-9_-]{28}"
  "Supabase key|||\bsb(_secret_[A-Za-z0-9_-]{20,}|p_[a-z0-9]{40}\b)"
  "Stripe webhook secret|||\bwhsec_[A-Za-z0-9+/]{32,}"
  "Slack app token|||\bxapp-[0-9]-[A-Z0-9]+-[0-9]+-[A-Za-z0-9]{20,}"
  "Telegram bot token|||\b[0-9]{8,10}:AA[A-Za-z0-9_-]{33}"
  "Slack/Discord webhook|||\b(hooks\.slack\.com/(services|workflows|triggers)/[A-Za-z0-9+/]{43,}|discord(app)?\.com/api/webhooks/[0-9]{17,20}/[A-Za-z0-9_-]{60,})"
  "Shopify token|||\bshp(at|ca|pa|ss)_[a-fA-F0-9]{32}\b"
  "Square token|||\bsq0(atp|csp)-[A-Za-z0-9_-]{22,}"
  "Atlassian token|||\bAT(ATT3[A-Za-z0-9_=-]{186}|CTT3xFfG[A-Za-z0-9+/=_-]{60,})"
  "Notion token|||\bntn_[0-9]{11}[A-Za-z0-9]{35}\b"
  "Linear API key|||\blin_api_[A-Za-z0-9]{40}\b"
  "Postman API key|||\bPMAK-[a-f0-9]{24}-[a-f0-9]{34}\b"
  "Figma token|||\bfigd_[A-Za-z0-9_-]{38,}"
  "Sentry token|||\bsntry(s_eyJ[A-Za-z0-9+/]{40,}={0,2}_[A-Za-z0-9+/]{43}|u_[a-f0-9]{64}\b)"
  "Grafana token|||\bgl(sa_[A-Za-z0-9]{32}_[A-Fa-f0-9]{8}\b|c_[A-Za-z0-9+/]{32,})"
  "New Relic user key|||\bNRAK-[A-Z0-9]{27}\b"
  "Docker Hub token|||\bdckr_(pat_[A-Za-z0-9_-]{27}|oat_[A-Za-z0-9_-]{32})"
  "RubyGems key|||\brubygems_[a-f0-9]{48}\b"
  "Cloudflare token|||\b(cf([ua]t|k)_[A-Za-z0-9]{40}[a-f0-9]{8}|v1\.0-[a-f0-9]{24}-[a-f0-9]{146})\b"
  "Vercel token|||\bvc[piak]_[A-Za-z0-9_-]{56}([^A-Za-z0-9_-]|$)"
  "Heroku key|||\bHRKU-AA[A-Za-z0-9_-]{58}"
  "Fly.io token|||\b(fo1_[A-Za-z0-9_-]{43}|fm(1[ar]|2)_[A-Za-z0-9+/]{100,})"
  "Tailscale key|||\btskey-([a-z]+-)?[A-Za-z0-9]{6,}-[A-Za-z0-9]{20,}"
  "Brevo key|||\bxkeysib-[a-f0-9]{64}-[A-Za-z0-9]{16}\b"
  "Pulumi token|||\bpul-[a-f0-9]{40}\b"
  "Doppler token|||\bdp\.(pt|ct|sa|scim|audit|st(\.[a-z0-9_-]{2,35})?)\.[A-Za-z0-9]{40,44}\b"
  "PlanetScale credential|||\bpscale_(tkn|oauth|pw)_[A-Za-z0-9_=.-]{32,}"
  "Neon API key|||\bnapi_[A-Za-z0-9]{64}\b"
  "Azure AD client secret|||[A-Za-z0-9_~.]{3}[0-9]Q~[A-Za-z0-9_~.-]{31,}"
  "AWS Bedrock key|||\bABSK[A-Za-z0-9+/]{109,}={0,2}"
  "Perplexity/Replicate key|||\b(pplx-[A-Za-z0-9]{48}\b|r8_[A-Za-z0-9_-]{37}([^A-Za-z0-9_-]|$))"
  "1Password service token|||\bops_eyJ[A-Za-z0-9+/]{200,}"
  "age secret key|||\bAGE-SECRET-KEY-1[A-Z0-9]{58}\b"
  "DB conn string w/ password|||\b(postgres(ql)?|mysql|mariadb|mongodb|rediss?|amqps?|clickhouses?|snowflake|mssql)([+][a-z0-9_]+)?://[^:@/[:space:]]*:(%[0-9A-Fa-f]{2}|[^@/[:space:]%\${<*#])[^@/[:space:]]*@"
)

# PURA: mascara um trecho p/ exibir sem vazar (4 chars + ate' 8 '*'). Espelha Get-MaskedSample.
mask_sample() {
  local v
  v="$(printf '%s' "${1-}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  local n=${#v}
  if [ "$n" -le 4 ]; then printf '%*s' "$n" '' | tr ' ' '*'; return; fi
  local stars=$(( n - 4 ))
  [ "$stars" -gt 8 ] && stars=8
  printf '%s%s' "${v:0:4}" "$(printf '%*s' "$stars" '' | tr ' ' '*')"
}

# PURA: o path aponta p/ um arquivo de segredo (env/chave)? Espelha Test-IsSecretFilePath.
# Sem diferenca de caixa, como no .ps1: .ENV e chave.PEM sao o mesmo arquivo no Windows e no macOS.
is_secret_file_path() {
  local rc=0 ligado=1
  shopt -q nocasematch || { ligado=0; shopt -s nocasematch; }
  _is_secret_file_path "${1-}" || rc=1
  [ "$ligado" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}
_is_secret_file_path() {
  # So' builtins, sem subprocesso: o secret-scan.sh chama isto por arquivo staged, e com printf|sed e
  # printf|grep um commit de 500 sprites levava 5,6 s no Linux (medido 2026-12-23).
  local p="${1-}"
  p="${p#"${p%%[![:space:]]*}"}"
  p="${p%"${p##*[![:space:]]}"}"
  [ -z "$p" ] && return 1
  p="${p//\\//}"
  case "${p##*/}" in
    .env.example|.env.sample|.env.template|.env.dist) return 1 ;;   # modelo versionado, sem valor real
    .env|.env.?*) return 0 ;;                                       # .env, .env.local…
    id_rsa|id_dsa|id_ecdsa|id_ed25519) return 0 ;;                  # chaves SSH
  esac
  case "$p" in
    *.pem|*.pfx|*.p12|*.key|*.keystore|*.jks) return 0 ;;           # material de chave
    secret/*|secrets/*|*/secret/*|*/secrets/*) return 0 ;;          # pasta secrets/
  esac
  return 1
}

# PURA: encontra segredos HIGH num texto -> imprime o NOME do padrao, 1 linha por match.
# Espelha Find-SecretMatch -MinConfidence High (uma linha por ocorrencia, ordem do catalogo).
# rc: 0 = varreu tudo (com ou sem achado) · 2 = o motor de regex FALHOU em algum padrao — o chamador
# decide (o secret-guard pede confirmacao). Nunca converte erro em "nenhum segredo".
find_secret_match() {
  local text="${1-}"
  [ -z "$text" ] && return 0
  local entry name regex bare out rc err=0 line union='' LC_ALL=C
  # Pre-filtro, como no .ps1: uma passada com os padroes alternados; so as linhas com achado seguem.
  # LC_ALL=C e -a: byte fora de UTF-8 nao pode fazer o grep tratar o texto como binario.
  for entry in "${_SECRET_PATTERNS_HIGH[@]}"; do union="${union:+$union|}(${entry##*|||})"; done
  text="$(printf '%s\n' "$text" | LC_ALL=C grep -aE -e "$union" 2>/dev/null)"; rc=$?
  [ "$rc" -eq 1 ] && return 0
  [ "$rc" -eq 0 ] || return 2
  for entry in "${_SECRET_PATTERNS_HIGH[@]}"; do
    name="${entry%%|||*}"
    regex="${entry##*|||}"
    # Descarta no proprio bash, sem subir processo: o padrao sem `\b` casa tudo que o original casa. So o
    # "nao casou" (1) pula; erro do motor (2) ou texto grande segue para o grep.
    if [ "${#text}" -le 65536 ]; then
      bare="${regex//\\b/}"; [[ $text =~ $bare ]]; [ $? -eq 1 ] && continue
    fi
    out="$(printf '%s\n' "$text" | LC_ALL=C grep -aoE -e "$regex" 2>/dev/null)"; rc=$?
    if [ "$rc" -gt 1 ]; then err=1; continue; fi
    [ -z "$out" ] && continue
    while IFS= read -r line; do printf '%s\n' "$name"; done <<< "$out"
  done
  [ "$err" -eq 0 ] || return 2
  return 0
}

# PURA: ha pelo menos um segredo HIGH no texto? Espelha Test-TextHasSecret.
# Motor de regex falhou -> trata como segredo (na duvida, confirmar; nunca liberar calado).
text_has_secret() {
  local out
  out="$(find_secret_match "${1-}")" || return 0
  [ -n "$out" ]
}
