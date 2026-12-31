# apply.ps1 — orquestrador Windows. Executa A1 (CLIs) + A2 (baseline ~/.claude).
# Normalmente chamado por ../install.ps1, mas pode rodar direto.
# Compatível com Windows PowerShell 5.1+ e PowerShell 7+.

[CmdletBinding()]
param(
    [switch]$SkipClis,
    [switch]$Check,
    [switch]$DryRun,
    [switch]$NonInteractive,
    [ValidateSet('Ask', 'Yes', 'No')][string]$ManagedPolicy = 'Ask',
    [switch]$ExtraPlugins,
    [string[]]$Themes = @(),
    [switch]$WithHerdr,
    [switch]$WithMods,
    [switch]$SetDefaultShell,
    [switch]$KeepRetired,
    [switch]$OverwriteCustom,
    [switch]$Force,
    [switch]$ProjectOnly,
    # Só para teste: o profile do pwsh sai de MyDocuments, que ignora $env:USERPROFILE redirecionado.
    [string]$ProfilePath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Carrega helpers e instalador de CLIs.
. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'install-clis.ps1')

# Raiz do repo = onboarding/.. (este arquivo está em onboarding/windows/).
$os          = Get-OnboardingOS
$userHome    = Get-UserHome -OS $os
$nativeHooks = ($os -eq 'Windows')   # reescrever hooks p/ pwsh só no Windows (J4)
$RepoRoot    = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
$SourceRoot  = Join-Path $RepoRoot 'templates/global-claude'
$DestRoot    = Join-Path $userHome '.claude'

$summary = New-InstallSummary
$watch   = [System.Diagnostics.Stopwatch]::StartNew()

$mode = if ($Check) { 'CHECK (sem alterações)' } elseif ($DryRun) { 'DRY-RUN (sem alterações)' } else { 'INSTALAÇÃO' }

# -ProjectOnly: CLIs + shim do nsp, sem escrever NADA em ~/.claude (quem já tem um montado não o perde).
# Flag que só existe para escrever lá dentro, ou no sistema, contradiz o pedido: recusa em vez de
# escolher em silêncio qual das duas vence. INSTALL_SEM_ESCOPO_SO_PROJETO.
if ($ProjectOnly) {
    $conflitos = @()
    if ($ExtraPlugins)    { $conflitos += '-ExtraPlugins' }
    if ($WithHerdr)       { $conflitos += '-WithHerdr' }
    if ($WithMods)        { $conflitos += '-WithMods' }
    if ($KeepRetired)     { $conflitos += '-KeepRetired' }
    if ($OverwriteCustom) { $conflitos += '-OverwriteCustom' }
    if ($ManagedPolicy -eq 'Yes') { $conflitos += '-ManagedPolicy Yes' }
    if ($conflitos.Count -gt 0) {
        Write-Step FAIL "-ProjectOnly não combina com $($conflitos -join ', '): essas flags escrevem em ~/.claude ou no sistema."
        exit 2
    }
}

# --- Preflight (informativo) ---------------------------------------------
Write-Host ''
Write-Step INFO "Modo: $mode | SkipClis: $SkipClis | ProjectOnly: $ProjectOnly"
Write-Step INFO "SO: $os | Home: $userHome"
Write-Step INFO "PowerShell: $($PSVersionTable.PSVersion) | ExecutionPolicy: $(Get-ExecutionPolicy)"
if (-not $SkipClis -and $os -eq 'Windows') {
    if (Test-CommandExists 'winget') {
        Write-Step OK   'winget disponível'
    } else {
        Write-Step WARN 'winget ausente — a etapa de CLIs vai falhar (instale o App Installer)'
    }
}
Write-Step INFO "Repo: $RepoRoot"
# O destino não segue a variável: há quem use duas contas com a segunda apontando para os hooks do
# ~/.claude, e mudar o destino calado quebraria esse arranjo. Só avisa.
if ($env:CLAUDE_CONFIG_DIR -and -not $ProjectOnly -and
    ($env:CLAUDE_CONFIG_DIR -replace '\\', '/').TrimEnd('/') -ne ($DestRoot -replace '\\', '/')) {
    Write-Step WARN "CLAUDE_CONFIG_DIR aponta para $env:CLAUDE_CONFIG_DIR, mas o baseline (guards, statusline, CLAUDE.md) vai para $DestRoot."
    Write-Step WARN '  Já o context7 e os plugins são registrados pelo claude, que segue a variável. Para um destino só, rode sem ela.'
    $summary.Warn++
}

# --- A0: idempotência versionada (DESIGN_INSTALADOR_UPDATE.md) -----------
# Compara a versão instalada (~/.claude/.native-sdd-version) com o VERSION do checkout atual.
# Sem rede: nunca consulta tags/releases remotas. -Check/-DryRun sempre relatam, nunca pulam
# por versão (só uma instalação REAL pode ser pulada). Addons opt-in (A2e/A2f/A2g) ficam fora
# deste gate — rodam sempre que a flag é passada, para não regredir "só quero ligar um addon". A managed
# policy pedida às claras (-ManagedPolicy Yes) segue a mesma regra: sem isso o -DryRun dizia "aplicaria" e a
# execução real pulava com rc=0 (MANAGED_POLICY_PEDIDA_E_PULADA).
$versionFile     = Join-Path $RepoRoot 'VERSION'
$currentVersion  = if (Test-Path -LiteralPath $versionFile -PathType Leaf) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { $null }
$installedMarker = Read-NativeSddVersionMarker -Path $DestRoot
$installedVersion = if ($installedMarker) { $installedMarker.InstalledVersion } else { $null }
$upToDate = (-not $Check) -and (-not $DryRun) -and (Test-NativeSddUpToDate -InstalledVersion $installedVersion -CurrentVersion $currentVersion -Force:$Force)

# Instalação anterior com -SkipClis: a versão bate, mas o A1 nunca rodou. Sem -SkipClis agora, refaz tudo, e
# não só o A1: o context7 também depende do `claude` que ele instala. Só no Windows: nos outros SOs o A1 é
# do lado bash, que passa -SkipClis sempre.
$clisPending = $os -eq 'Windows' -and $installedMarker -and $installedMarker.ClisSkipped
if ($upToDate -and $clisPending -and -not $SkipClis) {
    $upToDate = $false
    Write-Step INFO 'A instalação anterior usou -SkipClis: os CLIs ainda faltam, então a instalação roda de novo.'
}

if ($currentVersion) {
    $installedLabel = if ($installedVersion) { $installedVersion } else { '(nenhuma)' }
    Write-Step INFO "Versão instalada: $installedLabel | Versão do checkout: $currentVersion"
    if ($upToDate) {
        $puladas = if ($ManagedPolicy -eq 'Yes') { 'A1/A2/shim/context7' } else { 'A1/A2/shim/context7/managed policy' }
        Write-Step OK "já atualizado (v$currentVersion) — pulando $puladas; use -Force para refazer"
        if ($clisPending) { Write-Step INFO 'CLIs ainda pendentes: rode sem -SkipClis para instalá-los.' }

        # ...mas "a versão bate" não é "os arquivos estão lá". O manifest sabe o que entregamos;
        # conferir a EXISTÊNCIA custa um Test-Path por linha e transforma um verde mentiroso num
        # aviso acionável. Só avisa — reparar sozinho exigiria respeitar as classes de preservação,
        # e isso é outra fatia. Ver Get-MissingBaselineFile para o caso medido que originou isto.
        $sumidos = @(Get-MissingBaselineFile -Path $DestRoot)
        if ($sumidos.Count -gt 0) {
            Write-Step WARN "$($sumidos.Count) arquivo(s) do baseline sumiram do disco — rode com -Force para repor:"
            foreach ($s in $sumidos) { Write-Step WARN "  [faltando] $s" }
            $summary.Warn++
        }
    }
} else {
    Write-Step WARN 'VERSION não encontrado no checkout — idempotência versionada desativada nesta execução'
}
Write-Host ''

# --- A1: dependências / CLIs ---------------------------------------------
if ($upToDate) {
    Write-Step SKIP 'A1 (CLIs) pulado — já atualizado'
    $summary.Skipped++
}
elseif ($SkipClis) {
    Write-Step SKIP 'A1 (CLIs) pulado por -SkipClis'
    $summary.Skipped++
}
elseif ($os -ne 'Windows') {
    Write-Step SKIP "A1 (CLIs) pulado — em $os as dependências são instaladas por onboarding/install.sh"
    $summary.Skipped++
}
else {
    Invoke-InstallClis -Summary $summary -Check:$Check -DryRun:$DryRun
}

# --- A2: baseline ~/.claude (descoberta dinâmica) ------------------------
Write-Host ''
if ($upToDate) {
    Write-Step SKIP 'A2 (baseline ~/.claude) pulado — já atualizado'
    $summary.Skipped++
}
elseif ($ProjectOnly) {
    Write-Step SKIP 'A2 (baseline ~/.claude) pulado por -ProjectOnly — ~/.claude não é tocado'
    $summary.Skipped++
}
else {
    Write-Step INFO "Baseline ~/.claude (origem: templates\global-claude)"
    $map = Get-BaselineMap -SourceRoot $SourceRoot -DestRoot $DestRoot
    if (-not $map -or @($map).Count -eq 0) {
        Write-Step INFO 'Nenhum artefato de baseline encontrado no repo.'
    }
    else {
        # Lido ANTES de instalar: o manifest é o baseline da rodada anterior. $null = máquina
        # instalada antes desta feature -> Get-BaselineRetirementPlan devolve plano vazio (fail-safe).
        $baselineManifest = Read-BaselineManifest -Path $DestRoot

        # Proveniência dos .json (MERGE_ARRAYS): overlay como entregue na rodada anterior — é o
        # 3º braço do merge, que preserva hook custom do usuário sem quebrar a retirada de entrada.
        $jsonBaselineDir = Join-Path $DestRoot '.native-sdd-json-baseline'

        foreach ($item in $map) {
            Install-BaselineItem -Item $item -Summary $summary -HomePath $userHome -NativeHooks $nativeHooks -JsonBaselineDir $jsonBaselineDir -Manifest $baselineManifest -PreserveCustom -OverwriteCustom:$OverwriteCustom -Check:$Check -DryRun:$DryRun
        }

        # --- Retirada: o que ENTREGAMOS e o framework não entrega mais ------------------------
        if ($KeepRetired) {
            Write-Step SKIP 'baseline: retirada pulada (-KeepRetired)'
            $summary.Skipped++
        }
        else {
            $retirePlan = Get-BaselineRetirementPlan -Map $map -Manifest $baselineManifest -DestRoot $DestRoot
            if ($null -eq $baselineManifest) {
                # Primeira execução com manifest: nada é retirado, o baseline nasce agora. A partir
                # da PRÓXIMA execução a retirada funciona normalmente.
                Write-Step INFO 'baseline: sem manifest anterior — nada será retirado nesta rodada'
            }
            elseif (@($retirePlan).Count -gt 0) {
                Invoke-BaselineRetirement -Plan $retirePlan -Summary $summary -Check:$Check -DryRun:$DryRun
            }
        }

        # Manifest só é gravado quando a instalação REALMENTE aconteceu (mesma disciplina do
        # Write-NativeSddVersionMarker): em -Check/-DryRun nada é escrito no disco.
        if (-not $Check -and -not $DryRun) {
            # O que foi PRESERVADO não entra no manifest com o hash do disco — senão a
            # customização vira "foi isto que entregamos" e some na rodada seguinte.
            $preservados = @()
            if ($summary.ContainsKey('Preserved')) { $preservados = @($summary.Preserved) }
            Write-BaselineManifest -Path $DestRoot -Content (Get-BaselineManifestContent -Map $map -Previous $baselineManifest -Skip $preservados) -Summary $summary
        }
    }
}

# --- A2b: shim de conveniência (atalhos nsp/sddcheck) ---------------------
Write-Host ''
if ($upToDate) {
    Write-Step SKIP 'A2b (shim) pulado — já atualizado'
    $summary.Skipped++
}
elseif ($os -eq 'Windows') {
    Write-Step INFO 'Shim do profile (atalho New-SddProject / nsp)'
    # Profile do PowerShell 7 (CurrentUserAllHosts). Resolve MyDocuments via API
    # para respeitar redirecionamento do OneDrive; independe do host que roda o install.
    $pwshProfile = if ($ProfilePath) { $ProfilePath } else { Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell\profile.ps1' }
    Install-ProfileShim -ProfilePath $pwshProfile -RepoRoot $RepoRoot -Summary $summary -Check:$Check -DryRun:$DryRun
}
else {
    Write-Step INFO 'Shim de shell (atalhos nsp / sddcheck)'
    # bash sempre; zsh só se o usuário usa zsh (evita criar ~/.zshrc à toa).
    Install-BashShim -RcPath (Join-Path $userHome '.bashrc') -RepoRoot $RepoRoot -Summary $summary -Check:$Check -DryRun:$DryRun
    $zshDir = Get-ZshRcDir -UserHome $userHome
    $zshrc = Join-Path $zshDir '.zshrc'
    if ((Test-Path -LiteralPath $zshrc -PathType Leaf) -or (Test-CommandExists 'zsh')) {
        Install-BashShim -RcPath $zshrc -RepoRoot $RepoRoot -Summary $summary -Check:$Check -DryRun:$DryRun
    }
    # fish: sintaxe própria (Get-FishShimBlock); só se o usuário usa fish.
    $fishCfg = Join-Path $userHome '.config/fish/config.fish'
    if ((Test-Path -LiteralPath $fishCfg -PathType Leaf) -or (Test-CommandExists 'fish')) {
        Install-BashShim -RcPath $fishCfg -RepoRoot $RepoRoot -Block (Get-FishShimBlock -RepoRoot $RepoRoot) -Summary $summary -Check:$Check -DryRun:$DryRun
    }
    # macOS: o shim acima chama pwsh e o claude mora em ~/.local/bin, mas o brew não entra no PATH de
    # shell novo sem `brew shellenv`. Bloco próprio no ~/.zprofile (ver Get-BrewShellenvBlock).
    if ($os -eq 'macOS') {
        Install-BashShim -RcPath (Join-Path $zshDir '.zprofile') -RepoRoot $RepoRoot -Block (Get-BrewShellenvBlock) `
            -MarkerStart $script:BrewMarkerStart -MarkerEnd $script:BrewMarkerEnd -Label 'Homebrew/PATH' `
            -Summary $summary -Check:$Check -DryRun:$DryRun
        # Quem trocou o shell padrão para bash: o Terminal abre bash de login, que não lê o ~/.bashrc.
        if (($env:SHELL -split '/')[-1] -eq 'bash') {
            $loginRc = Get-BashLoginRc -UserHome $userHome
            Install-BashShim -RcPath $loginRc -RepoRoot $RepoRoot -Summary $summary -Check:$Check -DryRun:$DryRun
            Install-BashShim -RcPath $loginRc -RepoRoot $RepoRoot -Block (Get-BrewShellenvBlock) `
                -MarkerStart $script:BrewMarkerStart -MarkerEnd $script:BrewMarkerEnd -Label 'Homebrew/PATH' `
                -Summary $summary -Check:$Check -DryRun:$DryRun
        }
    }
}

# --- A2c: context7 MCP (opcional, NÃO bloqueante) ------------------------
# Registra o context7 user-scoped (transporte local npx). Qualquer falha vira WARN —
# nunca quebra A1/A2. Runtime degrada via docs-first (entrada 'unverified').
Write-Host ''
if ($upToDate) {
    Write-Step SKIP 'A2c (context7) pulado — já atualizado (se ele parou de subir, rode com --force)'
    $summary.Skipped++
}
elseif ($ProjectOnly) {
    # O registro do MCP é user-scoped: escreve na config do usuário, não no projeto.
    Write-Step SKIP 'A2c (context7) pulado por -ProjectOnly'
    $summary.Skipped++
}
else {
    Write-Step INFO 'context7 (MCP, opcional)'
    . (Join-Path $PSScriptRoot 'install-mcp.ps1')
    Invoke-Context7Setup -Summary $summary -Check:$Check -DryRun:$DryRun
}

# --- A2k: guards no Copilot e no Antigravity (NÃO bloqueante) --------------
# Os dois não leem o ~/.claude, então o guard de comando destrutivo não chegava a eles. Só grava
# para a CLI que está no PATH, e aponta para os guards que o A2 acabou de instalar no ~/.claude.
Write-Host ''
if ($upToDate) {
    Write-Step SKIP 'A2k (guards Copilot/Antigravity) pulado — já atualizado'
    $summary.Skipped++
}
elseif ($ProjectOnly) {
    # Os guards apontam para o ~/.claude, que o -ProjectOnly não monta.
    Write-Step SKIP 'A2k (guards Copilot/Antigravity) pulado por -ProjectOnly'
    $summary.Skipped++
}
else {
    Write-Step INFO 'Guards no GitHub Copilot e no Antigravity'
    . (Join-Path $PSScriptRoot 'install-harness-guards.ps1')
    Invoke-HarnessGuardsSetup -Summary $summary -UserHome $userHome -Check:$Check -DryRun:$DryRun
}

# --- A2e: suplementos extra (OPT-IN via -ExtraPlugins, NÃO bloqueante) ------
# Instala suplementos (plugins/skills) de DOMÍNIO/superfície opcional user-scoped ("global
# dormente"): disponíveis em todo projeto, auto-ativam só no trabalho da categoria. Opt-in de
# propósito p/ não acoplar o scaffold a um domínio (V2). -Themes filtra por tema (vazio = todos;
# -ExtraPlugins sozinho continua = todos, retrocompat). Falha = WARN, nunca quebra A1/A2.
if ($ExtraPlugins) {
    Write-Host ''
    # Por `pwsh -File`, `-Themes a,b` chega como UMA string: separa aqui, onde Windows e POSIX convergem.
    $Themes = @($Themes -split '[,\s]+' | Where-Object { $_ })
    $temaLabel = if ($Themes -and $Themes.Count -gt 0) { " [temas: $($Themes -join ', ')]" } else { '' }
    Write-Step INFO "Suplementos extra (opt-in, user scope)$temaLabel"
    . (Join-Path $PSScriptRoot 'install-plugins.ps1')
    $temasValidos = @(Get-SupplementCatalog | ForEach-Object { $_.Theme } | Sort-Object -Unique)
    foreach ($t in @($Themes | Where-Object { $_ -notin $temasValidos })) {
        Write-Step WARN "tema '$t' não existe — válidos: $($temasValidos -join ', ')"
        $summary.Warn++
    }
    Invoke-PluginsSetup -Summary $summary -Themes $Themes -Check:$Check -DryRun:$DryRun
}

# --- A2k: mods do Claude Code (OPT-IN via -WithMods, NÃO bloqueante) --------
# Copia templates/mods/<nome>/ para ~/.claude/skills/<nome> (carrega como @skills-dir). Opt-in de
# propósito: mod não tem sandbox e roda código TS a cada evento. Falha = WARN, nunca quebra A1/A2.
if ($WithMods) {
    Write-Host ''
    Write-Step INFO 'Mods do Claude Code (opt-in, user scope)'
    . (Join-Path $PSScriptRoot 'install-mods.ps1')
    Invoke-ModsSetup -Summary $summary -RepoRoot $RepoRoot -UserHome $userHome -Check:$Check -DryRun:$DryRun
}

# --- A2j: herdr (OPT-IN via -WithHerdr, NÃO bloqueante) ---------------------
# Provisiona o binário `herdr` (multiplexador de agentes terminal-native, de terceiro — repo
# público herdrdev/herdr): baixa o asset da versão pinada (onboarding/herdr/herdr.psd1),
# VERIFICA o SHA-256 antes de instalar (mismatch = aborta, nunca instala) e o coloca em
# ~/.claude/tools/herdr/<versão>, com marcador .native-sdd-herdr-version. Clean-room: só fonte
# pública (herdr.dev + release do GitHub). Opt-in de propósito (baixa binário de terceiro). Falha =
# WARN, nunca quebra A1/A2. Roda SEMPRE que a flag é passada (fora do gate de versão — igual aos
# outros addons opt-in).
if ($WithHerdr) {
    Write-Host ''
    Write-Step INFO 'herdr (multiplexador de agentes terminal-native, opt-in)'
    . (Join-Path $PSScriptRoot 'install-herdr.ps1')
    Invoke-HerdrSetup -Summary $summary -RepoRoot $RepoRoot -UserHome $userHome -OS $os -Check:$Check -DryRun:$DryRun
    # No Windows, sem `default_shell` todo pane do herdr abre no Windows PowerShell 5.1, onde o nsp não
    # existe (ver install-default-shell.ps1, bloco do herdr). Quem pediu o herdr pediu panes utilizáveis.
    if ($os -eq 'Windows') {
        . (Join-Path $PSScriptRoot 'install-default-shell.ps1')
        Invoke-HerdrDefaultShellSetup -Summary $summary -HerdrInstalled -Check:$Check -DryRun:$DryRun
    }
}

# --- A2h: shell padrão do Windows Terminal e do herdr (OPT-IN via -SetDefaultShell) ----
# Instalar o PowerShell 7 (A1) não faz ninguém USÁ-LO: o Windows Terminal segue abrindo o
# "Windows PowerShell" (5.1), e é lá que o usuário digita `nsp` — justamente o runtime não
# suportado (ver a guarda de relaunch do new-project.ps1 e o bug do manifest na v0.8.28).
# O herdr é a MESMA porta por outro caminho: os panes dele não herdam o shell do terminal.
# Opt-in de propósito: mexe numa ferramenta do usuário. Falha = WARN, e faz backup antes.
if ($SetDefaultShell) {
    Write-Host ''
    Write-Step INFO 'Shell padrão do Windows Terminal e do herdr (opcional)'
    . (Join-Path $PSScriptRoot 'install-default-shell.ps1')
    Invoke-DefaultShellSetup -Summary $summary -Check:$Check -DryRun:$DryRun
    # Com -WithHerdr o bloco acima já tratou o herdr nesta execução.
    if ($os -eq 'Windows' -and -not $WithHerdr) {
        Invoke-HerdrDefaultShellSetup -Summary $summary -Check:$Check -DryRun:$DryRun
    }
}

# --- A2d: managed policy (opt-in interativo, exige admin) -----------------
# Política de governança inviolável (topo da hierarquia). NÃO é aplicada à força: pergunta
# ao usuário e exige elevação (UAC) para escrever no caminho de sistema. Em -Check/-DryRun
# só relata o estado, sem perguntar.
Write-Host ''
if ($upToDate -and $ManagedPolicy -ne 'Yes') {
    Write-Step SKIP 'A2d (managed policy) pulado — já atualizado (para aplicar: -ManagedPolicy Yes)'
    $summary.Skipped++
}
elseif ($ProjectOnly) {
    Write-Step SKIP 'A2d (managed policy) pulado por -ProjectOnly'
    $summary.Skipped++
}
else {
    Write-Step INFO 'Managed policy (opcional, exige admin)'
    $mpSource = Join-Path $RepoRoot 'templates/managed-policy/managed-settings.json'
    # -NonInteractive sem escolha explícita → não pergunta (pula), p/ não travar automação no prompt.
    $mpDecision = $ManagedPolicy
    if ($NonInteractive -and $ManagedPolicy -eq 'Ask') { $mpDecision = 'No' }
    # Caminho de sistema da managed policy por SO (Linux/macOS escrevem via sudo).
    $mpDestDir = if ($os -eq 'Windows') { 'C:\Program Files\ClaudeCode' }
                 elseif ($os -eq 'macOS') { '/Library/Application Support/ClaudeCode' }
                 else { '/etc/claude-code' }
    Install-ManagedPolicy -SourcePath $mpSource -Summary $summary -DestDir $mpDestDir -OS $os -Check:$Check -DryRun:$DryRun -Decision $mpDecision
}

# --- A2m: relógio local contra o servidor (só no -Check, NÃO bloqueante) ----
# Fica fora da instalação de propósito: instalar não deve depender desta chamada de rede.
if ($Check) {
    Write-Host ''
    Write-Step INFO 'Relógio local'
    Invoke-ClockCheck -Summary $summary
}

# --- A0b: grava o marcador de versão (só numa instalação real) -----------
# Com -ProjectOnly o marcador não é gravado: ele mora em ~/.claude e diria que o baseline está lá.
# Com falha também não: a execução seguinte leria "já atualizado" e pularia o que faltou. Se já havia um
# marcador desta mesma versão (-Force que falhou), ele sai; o de versão anterior fica, porque não pula nada.
if (-not $Check -and -not $DryRun -and $currentVersion -and -not $ProjectOnly) {
    if ($summary.Failed -eq 0) {
        # -SkipClis numa versão já completa não reabre a pendência; numa versão nova, abre.
        $clisSkipped = $os -eq 'Windows' -and $SkipClis -and ($clisPending -or $installedVersion -ne $currentVersion)
        Write-NativeSddVersionMarker -Path $DestRoot -Version $currentVersion -Summary $summary -ClisSkipped:$clisSkipped
    }
    else {
        if ($installedVersion -eq $currentVersion) {
            Remove-Item -LiteralPath (Join-Path $DestRoot '.native-sdd-version') -Force -ErrorAction Continue
        }
        Write-Step WARN "v$currentVersion não marcada como instalada: houve falha. Corrija e rode de novo (não precisa de -Force)."
    }
}

# O custo do modo, dito na saída e não descoberto depois: os guards secret-guard/destructive-guard são
# hooks do ~/.claude (new-project.ps1, .DESCRIPTION do -Profile); o projeto fica só com o pre-commit.
if ($ProjectOnly -and -not $upToDate) {
    Write-Host ''
    Write-Step WARN '-ProjectOnly: os guards secret-guard/destructive-guard NÃO foram instalados (vivem no ~/.claude).'
    Write-Step WARN '  O projeto do nsp fica só com o pre-commit anti-segredo (.githooks/). Para tê-los, rode sem -ProjectOnly.'
    $summary.Warn++
}

$watch.Stop()
Write-Summary -Summary $summary -Elapsed $watch.Elapsed

if (-not $Check -and -not $DryRun -and -not $SkipClis) {
    Write-Host ''
    Write-Step INFO 'Dica: reabra o terminal para carregar os novos comandos no PATH.'
}

# Exit code: 1 se houve falha, senão 0.
if ($summary.Failed -gt 0) { exit 1 } else { exit 0 }
