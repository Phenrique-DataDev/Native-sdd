<#
.SYNOPSIS
    Fonte ÚNICA de detecção de segredos (lib compartilhada).

.DESCRIPTION
    Funções PURAS de deteccao de segredos, dot-sourceaveis e testaveis. É a fonte de
    verdade consumida por:
      - secret-guard.ps1   (hook PreToolUse do Claude Code — modo "ask")     [global]
      - .githooks/secret-scan.ps1 (git pre-commit — bloqueia o commit)        [scaffold]

    NÃO tem efeitos colaterais ao carregar (só define funções). Sem prompts, sem I/O.

    Confidence:
      - 'High'   : padrao especifico de credencial (AKIA…, gh?_…, BEGIN PRIVATE KEY…). Baixo
                   falso-positivo -> serve para BLOQUEAR (pre-commit).
      - 'Medium' : atribuicao generica (api_key = "…"). Mais ruidoso -> serve para AVISAR
                   (hook "ask"), nao para bloquear.

    Redacao: as amostras devolvidas sao MASCARADAS (nunca o segredo cru) para nao vazar em
    logs/saida do hook.

    Compativel com Windows PowerShell 5.1+ e PowerShell 7+ (sem ternario).
#>

Set-StrictMode -Version Latest

# --- PURA: catalogo de padroes de credencial --------------------------------------------------
function Get-SecretPattern {
    # Cada item: Name (rotulo), Regex (case-sensitive salvo (?i)), Confidence (High|Medium) e Hint:
    # trechos literais, separados por espaco, dos quais TODO texto que casa contem ao menos um. A regex
    # so' roda se um deles aparece, entao Hint errado e' segredo que passa. Vazio = roda sempre.
    @(
        [pscustomobject]@{ Name = 'AWS Access Key ID';   Confidence = 'High';   Hint = 'AKIA ASIA AGPA AIDA AROA AIPA ANPA ANVA'; Regex = '\b(?:AKIA|ASIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA)[A-Z0-9]{16}\b' }
        [pscustomobject]@{ Name = 'GitHub token';        Confidence = 'High';   Hint = 'ghp_ gho_ ghu_ ghs_ ghr_'; Regex = '\bgh[pousr]_[A-Za-z0-9]{36,}\b' }
        [pscustomobject]@{ Name = 'GitHub fine-grained'; Confidence = 'High';   Hint = 'github_pat_'; Regex = '\bgithub_pat_[A-Za-z0-9_]{40,}\b' }
        [pscustomobject]@{ Name = 'Google API key';      Confidence = 'High';   Hint = 'AIza'; Regex = '\bAIza[0-9A-Za-z_\-]{35}\b' }
        [pscustomobject]@{ Name = 'Slack token';         Confidence = 'High';   Hint = 'xox'; Regex = '\bxox[abeprs]-[0-9]+-[0-9A-Za-z-]{10,}\b' }
        [pscustomobject]@{ Name = 'Private key block';   Confidence = 'High';   Hint = 'KEY-----'; Regex = '-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----' }
        [pscustomobject]@{ Name = 'JWT';                 Confidence = 'High';   Hint = 'eyJ'; Regex = '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b' }
        [pscustomobject]@{ Name = 'Stripe secret key';   Confidence = 'High';   Hint = 'k_live_'; Regex = '\b[sr]k_live_[A-Za-z0-9]{16,}\b' }
        [pscustomobject]@{ Name = 'OpenAI/Anthropic key'; Confidence = 'High';  Hint = 'sk-'; Regex = '\bsk-(?:ant-)?[A-Za-z0-9_\-]{20,}\b' }
        [pscustomobject]@{ Name = 'Azure storage key';   Confidence = 'High';   Hint = 'AccountKey='; Regex = '\bAccountKey=[A-Za-z0-9+/]{40,}={0,2}' }
        [pscustomobject]@{ Name = 'GitLab token'; Confidence = 'High'; Hint = 'glpat- gldt- glrt- glptt- glagent- gloas- glsoat- glcbt- glffct- glft- glimt-'; Regex = '\bgl(?:(?:pat|dt|rt|ptt|agent|oas|soat|cbt|ffct|ft)-[0-9A-Za-z_-]{20,}|imt-[0-9A-Za-z_-]{25}(?:[^0-9A-Za-z_-]|$))' }
        [pscustomobject]@{ Name = 'npm token'; Confidence = 'High'; Hint = 'npm_'; Regex = '\bnpm_[A-Za-z0-9]{36}\b' }
        [pscustomobject]@{ Name = 'PyPI token'; Confidence = 'High'; Hint = 'pypi-AgE'; Regex = '\bpypi-AgE[A-Za-z0-9_-]{50,}' }
        [pscustomobject]@{ Name = 'SendGrid key'; Confidence = 'High'; Hint = 'SG.'; Regex = '\bSG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}' }
        [pscustomobject]@{ Name = 'Hugging Face token'; Confidence = 'High'; Hint = 'hf_'; Regex = '\bhf_[A-Za-z0-9]{34}\b' }
        [pscustomobject]@{ Name = 'Databricks token'; Confidence = 'High'; Hint = 'dapi'; Regex = '\bdapi[a-f0-9]{32}\b' }
        [pscustomobject]@{ Name = 'DigitalOcean token'; Confidence = 'High'; Hint = '_v1_'; Regex = '\bdo[opr]_v1_[a-f0-9]{64}\b' }
        [pscustomobject]@{ Name = 'HashiCorp Vault token'; Confidence = 'High'; Hint = 'hvs. hvb.'; Regex = '\bhv[sb]\.[A-Za-z0-9_-]{24,}' }
        [pscustomobject]@{ Name = 'Groq/xAI key'; Confidence = 'High'; Hint = 'gsk_ xai-'; Regex = '\b(?:gsk_[A-Za-z0-9]{52}|xai-[A-Za-z0-9_]{80})\b' }
        [pscustomobject]@{ Name = 'Google OAuth secret'; Confidence = 'High'; Hint = 'GOCSPX-'; Regex = '\bGOCSPX-[A-Za-z0-9_-]{28}' }
        [pscustomobject]@{ Name = 'Supabase key'; Confidence = 'High'; Hint = 'sb_secret_ sbp_'; Regex = '\bsb(?:_secret_[A-Za-z0-9_-]{20,}|p_[a-z0-9]{40}\b)' }
        [pscustomobject]@{ Name = 'Stripe webhook secret'; Confidence = 'High'; Hint = 'whsec_'; Regex = '\bwhsec_[A-Za-z0-9+/]{32,}' }
        [pscustomobject]@{ Name = 'Slack app token'; Confidence = 'High'; Hint = 'xapp-'; Regex = '\bxapp-[0-9]-[A-Z0-9]+-[0-9]+-[A-Za-z0-9]{20,}' }
        [pscustomobject]@{ Name = 'Telegram bot token'; Confidence = 'High'; Hint = ':AA'; Regex = '\b[0-9]{8,10}:AA[A-Za-z0-9_-]{33}' }
        [pscustomobject]@{ Name = 'Slack/Discord webhook'; Confidence = 'High'; Hint = 'hooks.slack.com/ /api/webhooks/'; Regex = '\b(?:hooks\.slack\.com/(?:services|workflows|triggers)/[A-Za-z0-9+/]{43,}|discord(?:app)?\.com/api/webhooks/[0-9]{17,20}/[A-Za-z0-9_-]{60,})' }
        [pscustomobject]@{ Name = 'Shopify token'; Confidence = 'High'; Hint = 'shpat_ shpca_ shppa_ shpss_'; Regex = '\bshp(?:at|ca|pa|ss)_[a-fA-F0-9]{32}\b' }
        [pscustomobject]@{ Name = 'Square token'; Confidence = 'High'; Hint = 'sq0atp- sq0csp-'; Regex = '\bsq0(?:atp|csp)-[A-Za-z0-9_-]{22,}' }
        [pscustomobject]@{ Name = 'Atlassian token'; Confidence = 'High'; Hint = 'ATATT3 ATCTT3'; Regex = '\bAT(?:ATT3[A-Za-z0-9_=-]{186}|CTT3xFfG[A-Za-z0-9+/=_-]{60,})' }
        [pscustomobject]@{ Name = 'Notion token'; Confidence = 'High'; Hint = 'ntn_'; Regex = '\bntn_[0-9]{11}[A-Za-z0-9]{35}\b' }
        [pscustomobject]@{ Name = 'Linear API key'; Confidence = 'High'; Hint = 'lin_api_'; Regex = '\blin_api_[A-Za-z0-9]{40}\b' }
        [pscustomobject]@{ Name = 'Postman API key'; Confidence = 'High'; Hint = 'PMAK-'; Regex = '\bPMAK-[a-f0-9]{24}-[a-f0-9]{34}\b' }
        [pscustomobject]@{ Name = 'Figma token'; Confidence = 'High'; Hint = 'figd_'; Regex = '\bfigd_[A-Za-z0-9_-]{38,}' }
        [pscustomobject]@{ Name = 'Sentry token'; Confidence = 'High'; Hint = 'sntrys_eyJ sntryu_'; Regex = '\bsntry(?:s_eyJ[A-Za-z0-9+/]{40,}={0,2}_[A-Za-z0-9+/]{43}|u_[a-f0-9]{64}\b)' }
        [pscustomobject]@{ Name = 'Grafana token'; Confidence = 'High'; Hint = 'glsa_ glc_'; Regex = '\bgl(?:sa_[A-Za-z0-9]{32}_[A-Fa-f0-9]{8}\b|c_[A-Za-z0-9+/]{32,})' }
        [pscustomobject]@{ Name = 'New Relic user key'; Confidence = 'High'; Hint = 'NRAK-'; Regex = '\bNRAK-[A-Z0-9]{27}\b' }
        [pscustomobject]@{ Name = 'Docker Hub token'; Confidence = 'High'; Hint = 'dckr_pat_ dckr_oat_'; Regex = '\bdckr_(?:pat_[A-Za-z0-9_-]{27}|oat_[A-Za-z0-9_-]{32})' }
        [pscustomobject]@{ Name = 'RubyGems key'; Confidence = 'High'; Hint = 'rubygems_'; Regex = '\brubygems_[a-f0-9]{48}\b' }
        [pscustomobject]@{ Name = 'Cloudflare token'; Confidence = 'High'; Hint = 'cfut_ cfat_ cfk_ v1.0-'; Regex = '\b(?:cf(?:[ua]t|k)_[A-Za-z0-9]{40}[a-f0-9]{8}|v1\.0-[a-f0-9]{24}-[a-f0-9]{146})\b' }
        [pscustomobject]@{ Name = 'Vercel token'; Confidence = 'High'; Hint = 'vcp_ vci_ vca_ vck_'; Regex = '\bvc[piak]_[A-Za-z0-9_-]{56}(?:[^A-Za-z0-9_-]|$)' }
        [pscustomobject]@{ Name = 'Heroku key'; Confidence = 'High'; Hint = 'HRKU-AA'; Regex = '\bHRKU-AA[A-Za-z0-9_-]{58}' }
        [pscustomobject]@{ Name = 'Fly.io token'; Confidence = 'High'; Hint = 'fo1_ fm1a_ fm1r_ fm2_'; Regex = '\b(?:fo1_[A-Za-z0-9_-]{43}|fm(?:1[ar]|2)_[A-Za-z0-9+/]{100,})' }
        [pscustomobject]@{ Name = 'Tailscale key'; Confidence = 'High'; Hint = 'tskey-'; Regex = '\btskey-(?:[a-z]+-)?[A-Za-z0-9]{6,}-[A-Za-z0-9]{20,}' }
        [pscustomobject]@{ Name = 'Brevo key'; Confidence = 'High'; Hint = 'xkeysib-'; Regex = '\bxkeysib-[a-f0-9]{64}-[A-Za-z0-9]{16}\b' }
        [pscustomobject]@{ Name = 'Pulumi token'; Confidence = 'High'; Hint = 'pul-'; Regex = '\bpul-[a-f0-9]{40}\b' }
        [pscustomobject]@{ Name = 'Doppler token'; Confidence = 'High'; Hint = 'dp.'; Regex = '\bdp\.(?:pt|ct|sa|scim|audit|st(?:\.[a-z0-9_-]{2,35})?)\.[A-Za-z0-9]{40,44}\b' }
        [pscustomobject]@{ Name = 'PlanetScale credential'; Confidence = 'High'; Hint = 'pscale_'; Regex = '\bpscale_(?:tkn|oauth|pw)_[A-Za-z0-9_=.-]{32,}' }
        [pscustomobject]@{ Name = 'Neon API key'; Confidence = 'High'; Hint = 'napi_'; Regex = '\bnapi_[A-Za-z0-9]{64}\b' }
        [pscustomobject]@{ Name = 'Azure AD client secret'; Confidence = 'High'; Hint = 'Q~'; Regex = '[A-Za-z0-9_~.]{3}[0-9]Q~[A-Za-z0-9_~.-]{31,}' }
        [pscustomobject]@{ Name = 'AWS Bedrock key'; Confidence = 'High'; Hint = 'ABSK'; Regex = '\bABSK[A-Za-z0-9+/]{109,}={0,2}' }
        [pscustomobject]@{ Name = 'Perplexity/Replicate key'; Confidence = 'High'; Hint = 'pplx- r8_'; Regex = '\b(?:pplx-[A-Za-z0-9]{48}\b|r8_[A-Za-z0-9_-]{37}(?:[^A-Za-z0-9_-]|$))' }
        [pscustomobject]@{ Name = '1Password service token'; Confidence = 'High'; Hint = 'ops_eyJ'; Regex = '\bops_eyJ[A-Za-z0-9+/]{200,}' }
        [pscustomobject]@{ Name = 'age secret key'; Confidence = 'High'; Hint = 'AGE-SECRET-KEY-1'; Regex = '\bAGE-SECRET-KEY-1[A-Z0-9]{58}\b' }
        # Formatos conferidos no gitleaks (MIT), no betterleaks (MIT) e no trufflehog. Senha que comeca por ${ { < * # ou %s e'
        # interpolacao ou exemplo, nao credencial.
        [pscustomobject]@{ Name = 'DB conn string w/ password'; Confidence = 'High'; Hint = '://'; Regex = '\b(?:postgres(?:ql)?|mysql|mariadb|mongodb|rediss?|amqps?|clickhouses?|snowflake|mssql)(?:\+[a-z0-9_]+)?://[^:@/\s]*:(?:%[0-9A-Fa-f]{2}|[^@/\s%${<*#])[^@/\s]*@' }
        [pscustomobject]@{ Name = 'Generic secret assignment'; Confidence = 'Medium'; Hint = ''; Regex = '(?i)(?:api[_-]?key|secret|token|password|passwd|pwd|client[_-]?secret|access[_-]?key)\s*[:=]\s*["'']?[A-Za-z0-9/+_\-]{16,}' }
    )
}

# --- PURA: mascara um trecho para exibir sem vazar (mantem 4 chars + ***) ----------------------
function Get-MaskedSample {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    $v = $Value.Trim()
    if ($v.Length -le 4) { return ('*' * $v.Length) }
    return ($v.Substring(0, 4) + ('*' * [Math]::Min(8, $v.Length - 4)))
}

# --- PURA: o path aponta para um arquivo de segredo (env/chave)? -------------------------------
function Test-IsSecretFilePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $p = $Path.Trim().Replace('\', '/')
    $leaf = ($p -split '/')[-1]
    if ($leaf -match '^\.env\.(?:example|sample|template|dist)$') { return $false }   # modelo versionado, sem valor real
    if ($leaf -match '^\.env(\..+)?$') { return $true }            # .env, .env.local, .env.prod…
    if ($leaf -match '^id_(rsa|dsa|ecdsa|ed25519)$') { return $true } # chaves SSH privadas
    if ($p -match '\.(pem|pfx|p12|key|keystore|jks)$') { return $true } # material de chave
    if ($p -match '(^|/)secrets?/') { return $true }               # pasta secrets/
    return $false
}

# --- PURA: uma passada de UM padrao (funcao propria para o teste contar as passadas) ----------
function Get-SecretRegexMatch {
    param([string]$Text, [string]$Regex)
    return , [regex]::Matches($Text, $Regex)
}

# --- PURA: encontra segredos num texto -> lista de achados (mascarados) ------------------------
function Find-SecretMatch {
    # -MinConfidence: 'High' ignora padroes 'Medium'. Default 'Medium' (pega tudo).
    param(
        [string]$Text,
        [ValidateSet('High', 'Medium')][string]$MinConfidence = 'Medium'
    )
    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrEmpty($Text)) { return , @($found.ToArray()) }
    $pats = @(Get-SecretPattern | Where-Object { $MinConfidence -ne 'High' -or $_.Confidence -eq 'High' })
    # Pre-filtro 1: busca literal do Hint, rapida em qualquer runtime. A uniao das regex sozinha nao
    # serve: com 26 padroes ela custava 9x as passadas separadas no macOS (CI, 2026-12-23), e no Windows
    # as separadas custavam 10x a uniao.
    $pats = @($pats | Where-Object {
            if (-not $_.Hint) { return $true }
            foreach ($h in ($_.Hint -split ' ')) { if ($Text.IndexOf($h, [System.StringComparison]::Ordinal) -ge 0) { return $true } }
            return $false
        })
    if ($pats.Count -eq 0) { return , @($found.ToArray()) }
    # Pre-filtro 2: UMA passada com os que sobraram. A uniao nao casa se, e so se, nenhum padrao casa.
    # Texto com achado segue para o laco abaixo, que monta a lista como sempre.
    $union = ($pats | ForEach-Object { "(?:$($_.Regex))" }) -join '|'
    try { if (-not [regex]::IsMatch($Text, $union)) { return , @($found.ToArray()) } }
    catch { }   # uniao defeituosa cai no laco, que isola o padrao ruim
    foreach ($pat in $pats) {
        try {
            $hits = Get-SecretRegexMatch -Text $Text -Regex $pat.Regex
        }
        catch { continue }   # padrao defeituoso nunca derruba o chamador
        foreach ($m in $hits) {
            $found.Add([pscustomobject]@{
                    Pattern    = $pat.Name
                    Confidence = $pat.Confidence
                    Sample     = (Get-MaskedSample $m.Value)
                })
        }
    }
    return , @($found.ToArray())
}

# --- PURA: ha pelo menos um segredo no texto? -------------------------------------------------
function Test-TextHasSecret {
    param(
        [string]$Text,
        [ValidateSet('High', 'Medium')][string]$MinConfidence = 'Medium'
    )
    return ((Find-SecretMatch -Text $Text -MinConfidence $MinConfidence).Count -gt 0)
}
