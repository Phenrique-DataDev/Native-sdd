# lib.ps1 — funções puras/reutilizáveis do instalador (Windows).
# Apenas DEFINE funções (sem efeitos colaterais ao carregar) — testável com Pester.
# Compatível com Windows PowerShell 5.1+ e PowerShell 7+ (sem ternário/3-arg Join-Path).

Set-StrictMode -Version Latest

# --- Detecção de SO (compatível 5.1) -------------------------------------
# PowerShell <= 5.x é exclusivo do Windows e não define $IsWindows/$IsLinux/$IsMacOS;
# o short-circuit '-or' evita avaliá-las sob StrictMode no 5.1. Retorna 'Windows'|'Linux'|'macOS'.
function Get-OnboardingOS {
    if (($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows) { return 'Windows' }
    if ($IsMacOS) { return 'macOS' }
    if ($IsLinux) { return 'Linux' }
    return 'Unknown'
}

# Home do usuário, agnóstico de SO. No Windows usamos $env:USERPROFILE (respeita perfis
# redirecionados); no resto, o $HOME que o pwsh já resolve. Parametrizável p/ testes.
function Get-UserHome {
    param([string]$OS = (Get-OnboardingOS))
    if ($OS -eq 'Windows') { return $env:USERPROFILE }
    return $HOME
}

# --- Logging padronizado --------------------------------------------------
# Toda ação simulada (-DryRun) passa pelo Write-Step DRY, então é aqui que se conta, inclusive antes de
# existir o $summary. O Write-Summary exibe como "Planejado".
$script:PlannedSteps = 0

# O Rel dos itens é chave de comparação e guarda `\`. Na TELA, fora do Windows, um `hooks\secret-guard.ps1`
# não se cola no terminal: troca só a `\` entre dois caracteres de caminho; a chave não muda.
function ConvertTo-DisplayPath {
    param(
        [AllowEmptyString()][string]$Text,
        [string]$OS = (Get-OnboardingOS)
    )
    if ($OS -eq 'Windows' -or [string]::IsNullOrEmpty($Text)) { return $Text }
    return ($Text -replace '(?<=[\w.~-])\\(?=[\w.~-])', '/')
}

function Write-Step {
    [CmdletBinding()]
    param(
        [ValidateSet('OK', 'SKIP', 'RUN', 'INSTALL', 'BACKUP', 'FAIL', 'WARN', 'INFO', 'DRY')]
        [string]$Status,
        [string]$Message
    )
    $color = switch ($Status) {
        'OK'      { 'Green' }
        'SKIP'    { 'DarkGray' }
        'RUN'     { 'Cyan' }
        'INSTALL' { 'Cyan' }
        'BACKUP'  { 'Yellow' }
        'FAIL'    { 'Red' }
        'WARN'    { 'Yellow' }
        'DRY'     { 'Magenta' }
        default   { 'Gray' }
    }
    if ($Status -eq 'DRY') { $script:PlannedSteps = (Get-PlannedStepCount) + 1 }
    Write-Host ("[{0,-7}] " -f $Status) -ForegroundColor $color -NoNewline
    Write-Host (ConvertTo-DisplayPath -Text $Message)
}

# --- Formatação de duração ------------------------------------------------
function Format-Duration {
    # Cultura invariante: usa '.' como separador em qualquer locale (logs consistentes).
    param([Parameter(Mandatory)][TimeSpan]$Span)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Span.TotalMinutes -ge 1) {
        return ([string]::Format($inv, '{0}m{1:00}s', [int][math]::Floor($Span.TotalMinutes), $Span.Seconds))
    }
    return ([string]::Format($inv, '{0:0.0}s', $Span.TotalSeconds))
}

# --- Sumário de execução --------------------------------------------------
function New-InstallSummary {
    # Hashtable é tipo-referência: passado adiante e mutado pelos passos.
    return @{ Installed = 0; Skipped = 0; Backup = 0; Failed = 0; Warn = 0; Retired = 0; Orphaned = 0; Failures = @() }
}

# --- Checagens ------------------------------------------------------------
function Test-CommandExists {
    param([Parameter(Mandatory)][string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Test-PythonStoreStub {
    # No Windows sem Python, `python` no PATH é o atalho da Microsoft Store (WindowsApps): resolve no
    # Get-Command, mas só imprime "Python was not found" e sai 9009.
    # Só executa o que mora em WindowsApps; a env var impede o Python Install Manager, que usa a mesma
    # pasta, de baixar um runtime durante a checagem.
    $cmd = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd -or $cmd.Source -notlike '*\WindowsApps\*') { return $false }
    $ErrorActionPreference = 'Continue'   # no 5.1, stderr de nativo sob 'Stop' vira exceção
    $prev = $env:PYTHON_MANAGER_AUTOMATIC_INSTALL
    try {
        $env:PYTHON_MANAGER_AUTOMATIC_INSTALL = 'false'
        & $cmd.Source --version 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 9009)
    }
    finally { $env:PYTHON_MANAGER_AUTOMATIC_INSTALL = $prev }
}

function Test-WingetInstalled {
    param([Parameter(Mandatory)][string]$Id)
    if (-not (Test-CommandExists 'winget')) { return $false }
    $out = winget list --id $Id -e --accept-source-agreements 2>$null | Out-String
    return ($LASTEXITCODE -eq 0 -and $out -match [regex]::Escape($Id))
}

# --- Relógio local contra a hora do servidor -------------------------------
# O Claude Code descarta a janela de rate limit cujo `resets_at` já passou pelo relógio LOCAL: com a
# máquina adiantada, a janela de 5h some da statusline embora o servidor a envie.
function Get-ClockSkewSeconds {
    # Pura: positivo = relógio local adiantado. Header ilegível devolve $null, nunca um desvio inventado.
    param(
        [AllowNull()][AllowEmptyString()][string]$DateHeader,
        [Parameter(Mandatory)][DateTimeOffset]$Now
    )
    $server = [DateTimeOffset]::MinValue
    $parsed = [DateTimeOffset]::TryParse($DateHeader, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$server)
    if (-not $parsed) { return $null }
    return [int][math]::Round(($Now - $server).TotalSeconds)
}

function Get-ServerDateHeader {
    # Sem rede ou sem o header devolve $null: o -Check não falha por isso.
    param([string]$Uri = 'https://api.anthropic.com')
    # O PS 5.1 não tem -SkipHttpErrorCheck e lança em 4xx: lá a resposta, com o header, vem na exceção.
    try {
        $extra = @{}
        if ((Get-Command Invoke-WebRequest).Parameters.ContainsKey('SkipHttpErrorCheck')) { $extra.SkipHttpErrorCheck = $true }
        $response = Invoke-WebRequest -Uri $Uri -Method Head -TimeoutSec 5 -UseBasicParsing -ErrorAction Stop @extra
    }
    catch {
        $response = if ($_.Exception.PSObject.Properties['Response']) { $_.Exception.Response } else { $null }
        if (-not $response) { return $null }
    }
    return [string]($response.Headers['Date'] | Select-Object -First 1)
}

function Invoke-ClockCheck {
    param(
        [Parameter(Mandatory)][hashtable]$Summary,
        [scriptblock]$GetDateHeader = { Get-ServerDateHeader },
        [int]$ToleranceSeconds = 300
    )
    $skew = Get-ClockSkewSeconds -DateHeader (& $GetDateHeader) -Now ([DateTimeOffset]::UtcNow)
    if ($null -eq $skew) {
        Write-Step INFO 'Relógio: sem a hora do servidor para comparar (sem rede?)'
        return
    }
    $abs = [math]::Abs($skew)
    if ($abs -le $ToleranceSeconds) {
        Write-Step OK "Relógio: certo (desvio de ${abs}s)"
        return
    }
    $Summary.Warn++
    if ($skew -gt 0) {
        Write-Step WARN "Relógio: ${abs}s adiantado frente ao servidor. A statusline pode mostrar '5h --': o Claude Code descarta a janela que parece vencida. Sincronize a hora do sistema."
        return
    }
    Write-Step WARN "Relógio: ${abs}s atrasado frente ao servidor. Sincronize a hora do sistema."
}

# --- Relaunch em pwsh quando o script roda sob Windows PowerShell 5.1 ----
# O 5.1 é PORTA DE ENTRADA (nsp digitado num terminal 5.1), não runtime suportado: sem BOM ele lê o .ps1
# como ANSI e o PARSER morre, e `[string[]]@($null)` devolve $null. O script detecta, relança em pwsh e segue.
function Get-RelaunchArgList {
    # PURA. Traduz o $PSBoundParameters do script em uma lista de args para `pwsh -File <script>`.
    # Switches viram '-Nome' (só quando presentes); o resto vira '-Nome' + valor. O valor NÃO é aspeado:
    # cada elemento de @args já é um argumento próprio, e a aspa viraria parte do valor.
    # Ordenado por nome para a saída ser determinística.
    param(
        [Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary]$Bound,
        [Parameter(Mandatory)][string]$ScriptPath
    )
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add('-NoProfile')
    $out.Add('-File')
    $out.Add($ScriptPath)
    if (-not $Bound) { return $out.ToArray() }

    foreach ($key in (@($Bound.Keys) | Sort-Object)) {
        $val = $Bound[$key]
        if ($val -is [switch]) {
            if ($val.IsPresent) { $out.Add("-$key") }
            continue
        }
        if ($val -is [bool]) {
            # -Flag:$true / -Flag:$false — a forma com ':' é a única que sobrevive ao -File.
            $out.Add("-${key}:`$$($val.ToString().ToLowerInvariant())")
            continue
        }
        $out.Add("-$key")
        foreach ($v in @($val)) { $out.Add([string]$v) }
    }
    return $out.ToArray()
}

# --- Recarrega o PATH da sessão (Machine + User) -------------------------
function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machine, $user) | Where-Object { $_ }) -join ';'
}

# --- Backup ---------------------------------------------------------------
function Backup-File {
    # Faz backup de $Path se existir. Retorna o caminho do backup, ou $null.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $bak = "$Path.bak-$stamp"
    Copy-Item -LiteralPath $Path -Destination $bak -Force -ErrorAction Stop
    return $bak
}

# --- Lixo de ferramenta que NUNCA deve entrar no espelho -----------------
# O espelho copia o DISCO (Get-ChildItem), não o git: o .gitignore impede o COMMIT, não a CÓPIA, e cache ou
# venv vazariam para todo projeto, novo ou em -Update.
#
# A lista cobre o que já apareceu; a rede para o desconhecido é onboarding/tests/scaffold-higiene.Tests.ps1,
# que compara o disco com `git ls-files` e NÃO deve ser afrouxado.
$script:BaselineJunkPattern = @(
    '.impeccable/hook.cache.json'   # cache de plugin de terceiro que ainda pode estar na máquina
    'node_modules/'                 # dependências JS
    '.venv/'                        # virtualenv Python
    'venv/'
    '__pycache__/'                  # bytecode Python
    '.pytest_cache/'
    '.ruff_cache/'
    '.mypy_cache/'
    '.DS_Store'                     # metadado do Finder (macOS)
    'Thumbs.db'                     # cache de miniatura (Windows)
    'desktop.ini'
)

function Test-IsBaselineJunk {
    <#
    .SYNOPSIS
        $true se o caminho relativo casa a lista de lixo de ferramenta (não deve ser espelhado).
    .DESCRIPTION
        Padrão terminado em '/' casa um SEGMENTO DE DIRETÓRIO em qualquer profundidade
        ('node_modules/' pega 'a/node_modules/b.js'). Os demais casam o nome do arquivo ou o
        sufixo do caminho ('.impeccable/hook.cache.json' pega '.claude/x/.impeccable/hook.cache.json',
        sem pegar um 'hook.cache.json' solto fora da pasta do plugin).
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RelPath)
    if ([string]::IsNullOrWhiteSpace($RelPath)) { return $false }
    $norm = ($RelPath -replace '\\', '/').TrimStart('/')
    foreach ($p in $script:BaselineJunkPattern) {
        if ($p.EndsWith('/')) {
            $dir = $p.TrimEnd('/')
            if ($norm -eq $dir -or $norm.StartsWith("$dir/", [System.StringComparison]::OrdinalIgnoreCase) -or
                $norm -like "*/$dir/*") { return $true }
        }
        elseif ($norm -eq $p -or $norm.EndsWith("/$p", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

# --- Descoberta dinâmica do baseline -------------------------------------
function Get-BaselineMap {
    # Espelha SourceRoot → DestRoot. Exclui qualquer README.md e o lixo de Test-IsBaselineJunk.
    # Retorna objetos { Src; Dst; Rel }.
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$DestRoot
    )
    if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container)) { return @() }
    $root = (Resolve-Path -LiteralPath $SourceRoot).Path.TrimEnd('\', '/')
    # -Force é obrigatório: no Linux/macOS o PowerShell trata nome começado por '.' como OCULTO, e sem ele o
    # espelho pularia `.claude/`, `.githooks/`, `.gitignore`.
    Get-ChildItem -LiteralPath $root -Recurse -File -Force |
        Where-Object { $_.Name -ne 'README.md' } |
        Where-Object { -not (Test-IsBaselineJunk -RelPath $_.FullName.Substring($root.Length)) } |
        ForEach-Object {
            $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/')
            [pscustomobject]@{
                Src = $_.FullName
                Dst = (Join-Path $DestRoot $rel)
                # Rel é CHAVE (manifest, listas de gerados/retirados, -Skip), não caminho: '\' em todo SO, senão as
                # constantes de Get-ScaffoldGeneratedFile não casam no Unix.
                Rel = ($rel -replace '/', '\')
            }
        }
}

# --- Comparação de conteúdo ----------------------------------------------
function Test-FilesDiffer {
    param([string]$A, [string]$B)
    if (-not (Test-Path -LiteralPath $B -PathType Leaf)) { return $true }
    $ha = (Get-FileHash -LiteralPath $A -Algorithm SHA256).Hash
    $hb = (Get-FileHash -LiteralPath $B -Algorithm SHA256).Hash
    return ($ha -ne $hb)
}

# --- Merge profundo de JSON, 3-way ----------------------------------------
# Overlay vence escalares; objetos recursam; ARRAYS preservam o que o usuário adicionou/editou.
# O 3º braço (Prev = overlay como entregue na rodada anterior) distingue "o usuário adicionou" (fica) de
# "o template retirou" (sai).

function ConvertTo-CanonicalJson {
    # Igualdade profunda barata: JSON compacto. -InputObject (não pipeline) p/ não desenrolar array.
    param($Value)
    return (ConvertTo-Json -InputObject $Value -Depth 20 -Compress)
}

function Get-ArrayMergeKey {
    # Propriedade identificadora comum a TODAS as entradas dos dois lados (prioridade fixa), com
    # valor escalar e único por lado. $null = sem chave -> modo canônico. Pura.
    # 'matcher' casa os grupos de hooks.<Event>; 'command' casa as entradas internas de hooks.
    param([AllowNull()]$A, [AllowNull()]$B)
    # `$x = if (...) { @($A) }` DESEMBRULHA array de 1 elemento (semântica de pipeline) — o
    # re-@() na atribuição direta é o que garante array de verdade.
    $aArr = if ($null -eq $A) { @() } else { $A }
    $aArr = @($aArr)
    $bArr = if ($null -eq $B) { @() } else { $B }
    $bArr = @($bArr)
    $all = @($aArr + $bArr)
    if ($all.Count -eq 0) { return $null }
    foreach ($e in $all) {
        if ($e -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    }
    foreach ($key in @('id', 'name', 'matcher', 'command')) {
        $present = $true
        foreach ($e in $all) {
            $p = $e.PSObject.Properties[$key]
            if (-not $p -or $p.Value -is [System.Management.Automation.PSCustomObject] -or
                $p.Value -is [array] -or [string]::IsNullOrEmpty([string]$p.Value)) { $present = $false; break }
        }
        if (-not $present) { continue }
        $unique = $true
        foreach ($side in @(, $aArr) + @(, $bArr)) {
            if ($side.Count -le 1) { continue }
            $vals = @($side | ForEach-Object { [string]$_.$key })
            if (@($vals | Sort-Object -Unique).Count -ne $vals.Count) { $unique = $false; break }
        }
        if ($unique) { return $key }
    }
    return $null
}

function Merge-JsonArray {
    # Overlay entra inteiro; do base fica o que o usuário adicionou (fora do Prev e do overlay) ou editou.
    # Prev $null (máquina legada / scaffold): preserva tudo que não é do overlay, pois perder config do
    # usuário é o dano pior.
    param([AllowNull()]$BaseArr, [AllowNull()]$OverlayArr, [AllowNull()]$PrevArr)
    # Mesmo cuidado do Get-ArrayMergeKey: `if` como expressão desembrulha array de 1 elemento.
    $base    = if ($null -eq $BaseArr)    { @() } else { $BaseArr }
    $base    = @($base)
    $overlay = if ($null -eq $OverlayArr) { @() } else { $OverlayArr }
    $overlay = @($overlay)
    $prev    = if ($null -eq $PrevArr)    { @() } else { $PrevArr }
    $prev    = @($prev)

    $prevCanon = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($e in $prev) { [void]$prevCanon.Add((ConvertTo-CanonicalJson $e)) }

    $result = [System.Collections.Generic.List[object]]::new()
    $key = Get-ArrayMergeKey $base $overlay

    if ($key) {
        # Merge POR CHAVE: par casado recursa (o usuário pode ter acrescentado entrada DENTRO de
        # um grupo do template — união cega duplicaria o grupo e os guards rodariam 2x).
        $prevByKey = @{}
        foreach ($e in $prev) {
            if ($e -is [System.Management.Automation.PSCustomObject] -and $e.PSObject.Properties[$key]) {
                $prevByKey[[string]$e.$key] = $e
            }
        }
        $baseByKey = @{}
        foreach ($e in $base) { $baseByKey[[string]$e.$key] = $e }
        $overlayKeys = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($o in $overlay) {
            $k = [string]$o.$key
            [void]$overlayKeys.Add($k)
            if ($baseByKey.ContainsKey($k)) {
                $p = if ($prevByKey.ContainsKey($k)) { $prevByKey[$k] } else { $null }
                $result.Add((Merge-JsonObject $baseByKey[$k] $o $p))
            }
            else { $result.Add($o) }
        }
        foreach ($b in $base) {
            if ($overlayKeys.Contains([string]$b.$key)) { continue }
            # Chave que saiu do overlay: entrada EXATAMENTE como entregue (∈ Prev) = o template a
            # retirou -> sai. Editada pelo usuário ou nunca entregue -> é dele, fica.
            if ($prevCanon.Contains((ConvertTo-CanonicalJson $b))) { continue }
            $result.Add($b)
        }
    }
    else {
        # Modo CANÔNICO (sem chave): igualdade profunda via JSON compacto.
        $overlayCanon = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($o in $overlay) { $result.Add($o); [void]$overlayCanon.Add((ConvertTo-CanonicalJson $o)) }
        foreach ($b in $base) {
            $c = ConvertTo-CanonicalJson $b
            if ($overlayCanon.Contains($c) -or $prevCanon.Contains($c)) { continue }
            $result.Add($b)
        }
    }
    return , $result.ToArray()
}

function Merge-JsonObject {
    # Objetos recursam; arrays vão ao Merge-JsonArray. Escalar (e tipo trocado) com proveniência (Prev
    # objeto): o overlay só grava se a chave falta no destino ou ainda tem o valor que nós entregamos;
    # editado pelo usuário, ou nunca entregue, fica o dele (senão cada install devolvia defaultMode,
    # statusLine etc. ao template). Prev $null (scaffold, máquina legada): overlay vence.
    param($Base, $Overlay, $Prev)
    $hasProv = $Prev -is [System.Management.Automation.PSCustomObject]
    $result = [ordered]@{}
    if ($Base -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Base.PSObject.Properties) { $result[$p.Name] = $p.Value }
    }
    if ($Overlay -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Overlay.PSObject.Properties) {
            $oval = $p.Value
            $pval = $null
            $pp = if ($hasProv) { $Prev.PSObject.Properties[$p.Name] } else { $null }
            if ($pp) { $pval = $pp.Value }
            if ($result.Contains($p.Name) -and
                ($result[$p.Name] -is [System.Management.Automation.PSCustomObject]) -and
                ($oval -is [System.Management.Automation.PSCustomObject])) {
                # Objeto novo no template, com proveniência: Prev vazio (não $null), para os escalares
                # de dentro também serem tratados como "nunca entregues".
                if ($hasProv -and $pval -isnot [System.Management.Automation.PSCustomObject]) { $pval = [pscustomobject]@{} }
                $result[$p.Name] = Merge-JsonObject $result[$p.Name] $oval $pval
            }
            elseif ($result.Contains($p.Name) -and ($result[$p.Name] -is [array]) -and ($oval -is [array])) {
                $prevArr = if ($pval -is [array]) { $pval } else { $null }
                $result[$p.Name] = Merge-JsonArray $result[$p.Name] $oval $prevArr
            }
            elseif ($hasProv -and $result.Contains($p.Name) -and
                    (-not $pp -or (ConvertTo-CanonicalJson $result[$p.Name]) -cne (ConvertTo-CanonicalJson $pval))) {
                continue   # o valor é do usuário
            }
            else { $result[$p.Name] = $oval }
        }
    }
    return [pscustomobject]$result
}

# --- Proveniência do overlay .json (o Prev do merge 3-way) ---------------
function Read-JsonBaselineOverlay {
    # $null se não existir/ilegível/JSON inválido — fail-safe explícito: "sem proveniência"
    # significa preservar entradas do usuário, nunca falhar a instalação.
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$Rel)
    $file = Join-Path $Dir $Rel
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    try { return ((Get-Content -LiteralPath $file -Raw -ErrorAction Stop) | ConvertFrom-Json) }
    catch { return $null }
}

function Write-JsonBaselineOverlay {
    # Grava o overlay COMO ENTREGUE (pós-{{HOME}}, pós-rewrite nativo). Falha = WARN, nunca FAIL —
    # a instalação já rodou. NUNCA chamada em -Check/-DryRun (decisão no chamador, igual ao
    # Write-BaselineManifest).
    param(
        [Parameter(Mandatory)][string]$Dir,
        [Parameter(Mandatory)][string]$Rel,
        [Parameter(Mandatory)]$Overlay,
        [hashtable]$Summary
    )
    try {
        $file = Join-Path $Dir $Rel
        $parent = Split-Path -Parent $file
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        [System.IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $Overlay -Depth 20), [System.Text.UTF8Encoding]::new($false))
    }
    catch {
        Write-Step WARN "não foi possível gravar a proveniência de $($Rel): $($_.Exception.Message)"
        if ($Summary) { $Summary.Warn++ }
    }
}

# --- Substitui placeholders nos templates de baseline --------------------
function Expand-BaselinePlaceholder {
    # {{HOME}} → caminho absoluto do perfil, com '\' escapado p/ embutir em JSON. O default é Get-UserHome:
    # `$env:USERPROFILE` só existe no Windows.
    # {{SDD_WORKFLOW_HOME}} → raiz do clone: o `env` do ~/.claude/settings.json leva a var ao Bash tool e aos
    # hooks mesmo quando o Claude Code não nasce de um shell interativo.
    param(
        [string]$Text,
        [string]$HomePath = (Get-UserHome),
        [string]$WorkflowHome = (Get-SddWorkflowRoot)
    )
    $homeEsc = ($HomePath -replace '\\', '\\')
    $wfEsc   = ($WorkflowHome -replace '\\', '\\')
    return (($Text -replace '\{\{HOME\}\}', $homeEsc) -replace '\{\{SDD_WORKFLOW_HOME\}\}', $wfEsc)
}

# --- Raiz do clone que roda o instalador (onboarding/windows/ → ../..) ----
function Get-SddWorkflowRoot {
    return (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
}

# --- Normaliza command de hook para o runtime nativo (Windows) -----------
# A dispatch-line portável `sh -c '… pwsh -File "$1" … bash "$2" …' _ "<ps1>" "<sh>"` depende de `sh` no
# PATH do Windows, que o Git não garante. Como o onboarding instala `pwsh`, vira `pwsh -File "<ps1>"`. Pura.
#
# SÓ a dispatch-line SIMPLES é reescrita. Linha com gate POSIX fica `sh -c`: reescrevê-la apagaria o gate,
# que existe para NÃO subir o pwsh (e o Claude Code roda hook pelo Git Bash dele).
function ConvertTo-NativeHookCommand {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $Command }
    $plain = [regex]::Escape("'if command -v pwsh >/dev/null 2>&1; then exec pwsh -NoProfile -File `"`$1`"; else exec bash `"`$2`"; fi'")
    if ($Command -match ('^\s*sh\s+-c\s+' + $plain + '\s+_\s+"([^"]+\.ps1)"\s+"[^"]+\.sh"\s*$')) {
        return "pwsh -NoProfile -File `"$($Matches[1])`""
    }
    return $Command
}

# Aplica ConvertTo-NativeHookCommand a todo hooks.<Event>[].hooks[].command do objeto settings.
# Sem efeito em settings sem hooks (retorna o objeto como veio). Muta e devolve o mesmo objeto.
function ConvertTo-NativeHooks {
    param($Settings)
    if ($Settings -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    $hooksProp = $Settings.PSObject.Properties['hooks']
    if (-not $hooksProp -or $hooksProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    foreach ($evt in $hooksProp.Value.PSObject.Properties) {
        if ($evt.Value -isnot [array]) { continue }
        foreach ($entry in $evt.Value) {
            if ($entry -isnot [System.Management.Automation.PSCustomObject]) { continue }
            $inner = $entry.PSObject.Properties['hooks']
            if (-not $inner -or $inner.Value -isnot [array]) { continue }
            foreach ($h in $inner.Value) {
                $cmd = $h.PSObject.Properties['command']
                if ($cmd) { $cmd.Value = ConvertTo-NativeHookCommand $cmd.Value }
            }
        }
    }
    return $Settings
}

# statusLine.command usa a mesma dispatch-line portável; no Windows vira `pwsh -File`, como os hooks. Pura.
function ConvertTo-NativeStatusLine {
    param($Settings)
    if ($Settings -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    $slProp = $Settings.PSObject.Properties['statusLine']
    if (-not $slProp -or $slProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    $cmd = $slProp.Value.PSObject.Properties['command']
    if ($cmd) { $cmd.Value = ConvertTo-NativeHookCommand $cmd.Value }
    return $Settings
}

# --- Instalação de um baseline .json (MERGE no destino; cria se faltar) ---
function Get-JsonBaselineMerge {
    # O que o instalador JSON ESCREVERIA, sem escrever (-Dst $null = destino vazio, o caso da criação).
    # O plano do -Update hasheia o settings.json como entregue por aqui: comparado ao template bruto, ele
    # ficaria 'intacto' para sempre e seria regravado a cada -Update.
    # -NativeHooks segue o SO por default: com $true fixo, o projeto Linux/macOS perderia o fallback `.sh`.
    param(
        [Parameter(Mandatory)][string]$Src,
        [AllowNull()][string]$Dst,
        [Parameter(Mandatory)][string]$Rel,
        [string]$HomePath = (Get-UserHome),
        [string]$WorkflowHome = (Get-SddWorkflowRoot),
        [bool]$NativeHooks = ((Get-OnboardingOS) -eq 'Windows'),
        [string]$JsonBaselineDir
    )
    $baseObj = if ($Dst) { (Get-Content -LiteralPath $Dst -Raw) | ConvertFrom-Json } else { [pscustomobject]@{} }
    $overObj = (Expand-BaselinePlaceholder (Get-Content -LiteralPath $Src -Raw) -HomePath $HomePath -WorkflowHome $WorkflowHome) | ConvertFrom-Json
    # Reescreve hooks e statusLine ANTES do merge: o 3-way compara o destino (já nativo) com o overlay, e
    # dispatch-line contra forma nativa nunca casaria, duplicando o template. Entrada do usuário não muda.
    if ($NativeHooks) { $overObj = ConvertTo-NativeHooks $overObj; $overObj = ConvertTo-NativeStatusLine $overObj }
    $prevObj = if ($JsonBaselineDir) { Read-JsonBaselineOverlay -Dir $JsonBaselineDir -Rel $Rel } else { $null }
    # Destino que já existe sem proveniência nossa (1º install): os escalares são do usuário. Prev vazio diz
    # "nada foi entregue por nós": o merge só acrescenta chave que falta, e arrays seguem a união.
    if ($JsonBaselineDir -and $Dst -and $null -eq $prevObj) { $prevObj = [pscustomobject]@{} }
    $merged  = Merge-JsonObject $baseObj $overObj $prevObj
    return [pscustomobject]@{ Json = ($merged | ConvertTo-Json -Depth 20); Overlay = $overObj }
}

function Install-JsonBaselineItem {
    param(
        [Parameter(Mandatory)][pscustomobject]$Item,
        [Parameter(Mandatory)][hashtable]$Summary,
        [string]$HomePath = (Get-UserHome),
        [string]$WorkflowHome = (Get-SddWorkflowRoot),
        [bool]$NativeHooks = ((Get-OnboardingOS) -eq 'Windows'),
        [string]$JsonBaselineDir,
        # -FastForward: o destino é exatamente o que entregamos ('intacto' no -Update), então o template o
        # SUBSTITUI: mesclar sem proveniência preservaria a entrada trocada, e o hook rodaria 2x.
        [switch]$FastForward,
        # -KeepExisting: 1ª instalação num projeto que já tinha o arquivo. Tudo que é dele fica.
        [switch]$KeepExisting,
        # Ganchos que já entregamos a este projeto (do manifest): são os que o -FastForward troca.
        [string[]]$OurHook = @(),
        [switch]$Check,
        [switch]$DryRun
    )
    try {
        $destExists = Test-Path -LiteralPath $Item.Dst -PathType Leaf
        $junta = $destExists -and ($FastForward -or $KeepExisting)
        $r = Get-JsonBaselineMerge -Src $Item.Src -Dst $(if ($destExists -and -not $junta) { $Item.Dst } else { $null }) -Rel $Item.Rel `
            -HomePath $HomePath -WorkflowHome $WorkflowHome -NativeHooks $NativeHooks -JsonBaselineDir $JsonBaselineDir
        $overObj = $r.Overlay
        $newJson = $r.Json
        $current = if ($destExists) { (Get-Content -LiteralPath $Item.Dst -Raw) } else { '' }
        if ($junta) { $newJson = Join-ProjectJson -DiskJson $current -NewJson $newJson -OurHook $OurHook -Always:$KeepExisting }
        if ($destExists -and $newJson.Trim() -eq $current.Trim()) {
            Write-Step SKIP "baseline: $($Item.Rel) (json idêntico)"
            $Summary.Skipped++
            # Mesmo em SKIP a proveniência é gravada (só em instalação real): uma máquina legada já
            # em dia precisa dela p/ a PRÓXIMA retirada de entrada se autocorrigir.
            if ($JsonBaselineDir -and -not $Check -and -not $DryRun) {
                Write-JsonBaselineOverlay -Dir $JsonBaselineDir -Rel $Item.Rel -Overlay $overObj -Summary $Summary
            }
            return
        }
        $verb = if (-not $destExists) { 'cria json' } elseif ($FastForward) { 'atualiza json' } else { 'merge json' }
        if ($Check)  { Write-Step INFO "baseline: $($Item.Rel) ($verb)"; return }
        if ($DryRun) { Write-Step DRY  "$verb`: $($Item.Rel)"; return }
        $bak = Backup-File -Path $Item.Dst
        if ($bak) { Write-Step BACKUP (Split-Path -Leaf $bak); $Summary.Backup++ }
        # Num projeto novo o settings.json é o 1º item a tocar .claude/, que ainda não existe.
        $destDir = Split-Path -Parent $Item.Dst
        if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        }
        # UTF-8 SEM BOM: no PS 5.1 'Set-Content -Encoding UTF8' grava BOM, que quebra parser JSON estrito.
        [System.IO.File]::WriteAllText($Item.Dst, $newJson, [System.Text.UTF8Encoding]::new($false))
        Write-Step OK "baseline: $($Item.Rel) ($verb)"
        $Summary.Installed++
        if ($JsonBaselineDir) {
            Write-JsonBaselineOverlay -Dir $JsonBaselineDir -Rel $Item.Rel -Overlay $overObj -Summary $Summary
        }
    }
    catch {
        Write-Step FAIL "baseline json: $($Item.Rel) — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += "json:$($Item.Rel)"
    }
}

# --- Instalação de um item do baseline (backup + cópia, idempotente) -----
function Install-BaselineItem {
    param(
        [Parameter(Mandatory)][pscustomobject]$Item,
        [Parameter(Mandatory)][hashtable]$Summary,
        [string]$HomePath = (Get-UserHome),
        [string]$WorkflowHome = (Get-SddWorkflowRoot),
        [bool]$NativeHooks = ((Get-OnboardingOS) -eq 'Windows'),
        [string]$JsonBaselineDir,
        [AllowNull()][hashtable]$Manifest,
        [switch]$PreserveCustom,
        [switch]$OverwriteCustom,
        [switch]$JsonFastForward,
        [switch]$JsonKeepExisting,
        [string[]]$OurHook = @(),
        [switch]$Check,
        [switch]$DryRun
    )
    # .json vai sempre pelo instalador JSON (expande {{HOME}}, hooks nativos, MERGE com o destino).
    if (([System.IO.Path]::GetExtension($Item.Dst)) -ieq '.json') {
        Install-JsonBaselineItem -Item $Item -Summary $Summary -HomePath $HomePath -WorkflowHome $WorkflowHome -NativeHooks $NativeHooks -JsonBaselineDir $JsonBaselineDir -FastForward:$JsonFastForward -KeepExisting:$JsonKeepExisting -OurHook $OurHook -Check:$Check -DryRun:$DryRun
        return
    }
    $exists = Test-Path -LiteralPath $Item.Dst -PathType Leaf
    $differs = Test-FilesDiffer -A $Item.Src -B $Item.Dst

    if ($exists -and -not $differs) {
        Write-Step SKIP "baseline: $($Item.Rel) (idêntico)"
        $Summary.Skipped++
        return
    }

    # Customização do usuário é PRESERVADA, não sobrescrita: backup não basta, o arquivo voltaria genérico
    # a cada install sem ninguém perceber (ex.: o ~/.claude/CLAUDE.md pessoal).
    #
    # A classificação é a do upgrade de projeto (Get-ScaffoldFileClass): 'conflito' e 'desconhecido' são
    # preservados; 'intacto' recebe as melhorias.
    # -PreserveCustom é opt-in do chamador: o new-project.ps1 reusa esta função depois de classificar com o
    # .scaffold-manifest, e reclassificar sem ele daria 'desconhecido' e quebraria o -Update.
    if ($exists -and $PreserveCustom -and -not $OverwriteCustom) {
        $baseHash = $null
        if ($Manifest) { $baseHash = $Manifest[$Item.Rel] }
        $class = Get-ScaffoldFileClass -BaselineHash $baseHash `
                                       -DiskHash     (Get-FileSha256 -Path $Item.Dst) `
                                       -TemplateHash (Get-FileSha256 -Path $Item.Src)

        if ($class -eq 'conflito' -or $class -eq 'desconhecido') {
            $porque = 'sem manifest — não dá para saber se é customização'
            if ($class -eq 'conflito') { $porque = 'você editou e o template mudou' }
            if ($Check -or $DryRun) { Write-Step INFO "baseline: $($Item.Rel) (PRESERVARIA — $porque)" }
            else {
                Write-Step SKIP "baseline: $($Item.Rel) PRESERVADO — $porque (use -OverwriteCustom p/ sobrescrever)"
                $Summary.Skipped++
                # O manifest NÃO pode fotografar este arquivo (ver Get-BaselineManifestContent).
                if (-not $Summary.ContainsKey('Preserved')) { $Summary.Preserved = @() }
                $Summary.Preserved += $Item.Rel
            }
            return
        }
    }
    if ($Check) {
        $state = if ($exists) { 'difere' } else { 'faltando' }
        Write-Step INFO "baseline: $($Item.Rel) ($state)"
        return
    }
    if ($DryRun) {
        if ($exists) { Write-Step DRY "backup + escreve: $($Item.Rel)" }
        else         { Write-Step DRY "escreve: $($Item.Rel)" }
        return
    }
    try {
        $destDir = Split-Path -Parent $Item.Dst
        if (-not (Test-Path -LiteralPath $destDir)) {
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        }
        if ($exists) {
            $bak = Backup-File -Path $Item.Dst
            if ($bak) { Write-Step BACKUP (Split-Path -Leaf $bak); $Summary.Backup++ }
        }
        Copy-Item -LiteralPath $Item.Src -Destination $Item.Dst -Force -ErrorAction Stop
        Write-Step OK "baseline: $($Item.Rel)"
        $Summary.Installed++
    }
    catch {
        Write-Step FAIL "baseline: $($Item.Rel) — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += "baseline:$($Item.Rel)"
    }
}

# --- Instalação de um pacote winget (idempotente, com timing + verificação) --
function Install-WingetPackage {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][hashtable]$Summary,
        [string]$Cmd,            # comando-CLI p/ detectar instalações fora do winget
        [switch]$Check,
        [switch]$DryRun
    )
    # Idempotência: comando no PATH OU pacote conhecido pelo winget.
    $noPath = $Cmd -and (Test-CommandExists $Cmd) -and -not ($Cmd -eq 'python' -and (Test-PythonStoreStub))
    if ($noPath -or (Test-WingetInstalled -Id $Id)) {
        Write-Step SKIP "$Name já instalado"
        $Summary.Skipped++
        return
    }
    if ($Check)  { Write-Step INFO "$Name ($Id) faltando"; return }
    if ($DryRun) { Write-Step DRY  "winget install $Id"; return }

    Write-Step RUN "Instalando $Name ..."
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        # Tenta escopo de usuário (evita UAC); se não aplicável, tenta escopo padrão.
        winget install -e --id $Id --scope user --silent --accept-package-agreements --accept-source-agreements
        if ($LASTEXITCODE -ne 0) {
            winget install -e --id $Id --silent --accept-package-agreements --accept-source-agreements
            if ($LASTEXITCODE -ne 0) { throw "winget exit $LASTEXITCODE" }
        }
        $sw.Stop()
        # Verificação pós-install: recarrega PATH e confirma que o comando resolve.
        Update-SessionPath
        $ok = (-not $Cmd) -or (Test-CommandExists $Cmd) -or (Test-WingetInstalled -Id $Id)
        if ($ok) {
            Write-Step OK "$Name ($(Format-Duration $sw.Elapsed))"
        }
        else {
            Write-Step WARN "$Name instalado, mas '$Cmd' não resolveu — reabra o terminal ($(Format-Duration $sw.Elapsed))"
            $Summary.Warn++
        }
        $Summary.Installed++
    }
    catch {
        $sw.Stop()
        Write-Step FAIL "$Name ($Id) — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += "winget:$Id"
    }
}

# --- Shim de conveniência no $PROFILE (New-SddProject/nsp + Invoke-SddCheck/sddcheck) --
# Marcadores delimitam um bloco gerado: pode ser regerado (regex) sem tocar no
# resto do profile do usuário.
$script:ShimMarkerStart = '# >>> sdd-workflow >>>'
$script:ShimMarkerEnd   = '# <<< sdd-workflow <<<'

function Get-ProfileShimBlock {
    # Texto do bloco a injetar no $PROFILE. Resolve o caminho do framework via
    # $env:SDD_WORKFLOW_HOME para que as funções funcionem mesmo se o clone mudar de lugar
    # (basta reinstalar): New-SddProject/nsp (cria projeto) e Invoke-SddCheck/sddcheck
    # (roda tools/check.ps1 de qualquer pasta). Aspas simples no caminho são escapadas ('' ).
    param([Parameter(Mandatory)][string]$RepoRoot)
    $rootEsc = $RepoRoot -replace "'", "''"
    @(
        $script:ShimMarkerStart
        '# Gerado por onboarding/install.ps1 — não edite à mão (regenerado a cada install).'
        "`$env:SDD_WORKFLOW_HOME = '$rootEsc'"
        'function New-SddProject { & (Join-Path $env:SDD_WORKFLOW_HOME ''onboarding\new-project.ps1'') @args }'
        'Set-Alias -Name nsp -Value New-SddProject'
        'function Invoke-SddCheck { & (Join-Path $env:SDD_WORKFLOW_HOME ''tools\check.ps1'') @args }'
        'Set-Alias -Name sddcheck -Value Invoke-SddCheck'
        $script:ShimMarkerEnd
    ) -join "`r`n"
}

function Install-ProfileShim {
    # Injeta/atualiza o bloco do shim no $PROFILE de forma idempotente.
    # - bloco ausente  → anexa (criando o profile/diretório se preciso)
    # - bloco presente e idêntico → SKIP
    # - bloco presente e diferente (ex.: novo RepoRoot) → backup + substitui
    param(
        [Parameter(Mandatory)][string]$ProfilePath,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][hashtable]$Summary,
        [switch]$Check,
        [switch]$DryRun
    )
    $block   = Get-ProfileShimBlock -RepoRoot $RepoRoot
    $exists  = Test-Path -LiteralPath $ProfilePath -PathType Leaf
    $current = if ($exists) { Get-Content -LiteralPath $ProfilePath -Raw } else { '' }

    $pattern  = '(?s)' + [regex]::Escape($script:ShimMarkerStart) + '.*?' + [regex]::Escape($script:ShimMarkerEnd)
    $hasBlock = [regex]::IsMatch($current, $pattern)

    # Calcula o conteúdo-alvo do profile (substitui o bloco ou anexa ao fim).
    if ($hasBlock) {
        # MatchEvaluator (scriptblock) evita que '$' do bloco seja lido como backreference.
        $target = [regex]::Replace($current, $pattern, { $block }.GetNewClosure())
    }
    else {
        $sep    = if (-not $exists -or [string]::IsNullOrEmpty($current)) { '' }
                  elseif ($current.EndsWith("`n")) { '' } else { "`r`n" }
        $target = $current + $sep + $block + "`r`n"
    }

    if ($exists -and ($target.Trim() -eq $current.Trim())) {
        Write-Step SKIP 'shim do profile (New-SddProject) já atualizado'
        $Summary.Skipped++
        return
    }
    if ($Check)  { Write-Step INFO ("shim do profile ({0})" -f $(if ($hasBlock) { 'difere' } else { 'faltando' })); return }
    if ($DryRun) { Write-Step DRY  "escreve shim do profile: $ProfilePath"; return }

    try {
        $dir = Split-Path -Parent $ProfilePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if ($exists) {
            $bak = Backup-File -Path $ProfilePath
            if ($bak) { Write-Step BACKUP (Split-Path -Leaf $bak); $Summary.Backup++ }
        }
        # UTF-8 sem BOM (consistente com Install-JsonBaselineItem).
        [System.IO.File]::WriteAllText($ProfilePath, $target, [System.Text.UTF8Encoding]::new($false))
        Write-Step OK 'shim do profile (New-SddProject / nsp)'
        $Summary.Installed++
    }
    catch {
        Write-Step FAIL "shim do profile — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += 'profile:shim'
    }
}

# --- Shim de conveniência para shells POSIX (bash/zsh) -------------------
# Equivalente Linux/macOS do shim do $PROFILE: define nsp/sddcheck no rc do shell, chamando
# pwsh (runtime do framework em todo SO). Reusa os mesmos marcadores do bloco gerado.
function Get-BashShimBlock {
    # Texto do bloco a injetar em ~/.bashrc / ~/.zshrc. RepoRoot é normalizado p/ POSIX e as
    # aspas simples são escapadas ('\'' ) p/ embutir com segurança. Linhas separadas por LF.
    param([Parameter(Mandatory)][string]$RepoRoot)
    $root    = $RepoRoot -replace '\\', '/'
    $rootEsc = $root -replace "'", "'\''"
    @(
        $script:ShimMarkerStart
        '# Gerado por onboarding/install.sh — não edite à mão (regenerado a cada install).'
        "export SDD_WORKFLOW_HOME='$rootEsc'"
        # O pwsh do macOS e o claude moram em ~/.local/bin. O ~/.zprofile só vale em shell de login;
        # sem esta linha o nsp falha num zsh interativo que não é de login.
        'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac'
        # pwsh do Homebrew ou do .pkg: o PATH deles também só vem no shell de login.
        'command -v pwsh >/dev/null 2>&1 || case ":$PATH:" in *":/opt/homebrew/bin:"*) ;; *) export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" ;; esac'
        'nsp() { pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/onboarding/new-project.ps1" "$@"; }'
        'sddcheck() { pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/tools/check.ps1" "$@"; }'
        $script:ShimMarkerEnd
    ) -join "`n"
}

# Variante fish: sintaxe própria (function … end, set -gx, $argv) p/ ~/.config/fish/config.fish.
function Get-FishShimBlock {
    # Mesmos marcadores ('#' também comenta em fish). LF. Aspas simples no caminho escapam com \'.
    param([Parameter(Mandatory)][string]$RepoRoot)
    $root    = $RepoRoot -replace '\\', '/'
    $rootEsc = $root -replace "'", "\'"
    @(
        $script:ShimMarkerStart
        '# Gerado por onboarding/install.sh — não edite à mão (regenerado a cada install).'
        "set -gx SDD_WORKFLOW_HOME '$rootEsc'"
        # Como no bash/zsh: sem shell de login, falta o pwsh de ~/.local/bin, do Homebrew ou do .pkg.
        'type -q pwsh; or contains /opt/homebrew/bin $PATH; or set -gx PATH $PATH $HOME/.local/bin /opt/homebrew/bin /usr/local/bin'
        'function nsp; pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/onboarding/new-project.ps1" $argv; end'
        'function sddcheck; pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/tools/check.ps1" $argv; end'
        $script:ShimMarkerEnd
    ) -join "`n"
}

# Bloco do Homebrew p/ o ~/.zprofile (macOS): o brew não entra no PATH de um shell novo sem `brew shellenv`,
# e o Terminal abre shell de LOGIN. Sem isto node/npx e o claude (~/.local/bin) somem no próximo terminal.
# Marcadores PRÓPRIOS: o mesmo arquivo pode ter o bloco nsp, e um não pode casar (e apagar) o outro.
$script:BrewMarkerStart = '# >>> native-sdd homebrew >>>'
$script:BrewMarkerEnd   = '# <<< native-sdd homebrew <<<'
function Get-BrewShellenvBlock {
    @(
        $script:BrewMarkerStart
        '# Gerado por onboarding/install.sh — não edite à mão (regenerado a cada install).'
        'if [ -x /opt/homebrew/bin/brew ]; then eval "$(/opt/homebrew/bin/brew shellenv)"; elif [ -x /usr/local/bin/brew ]; then eval "$(/usr/local/bin/brew shellenv)"; fi'
        'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac'
        $script:BrewMarkerEnd
    ) -join "`n"
}

# Pasta dos rc do zsh: $ZDOTDIR quando definido, senão o HOME. Quem o define no ~/.zshenv sem exportar
# não o passa ao pwsh, então a dúvida vai para o próprio zsh. Fora do HOME é ignorado: o instalador só
# escreve dentro dele (e um HOME isolado de teste não pode alcançar o ZDOTDIR de verdade).
function Get-ZshRcDir {
    param([Parameter(Mandatory)][string]$UserHome, [string]$ZDotDir = $env:ZDOTDIR)
    if (-not $ZDotDir -and (Test-CommandExists 'zsh')) {
        try { $ZDotDir = [string](& zsh -c 'print -r -- $ZDOTDIR' 2>$null | Select-Object -Last 1) } catch { $ZDotDir = '' }
    }
    if (-not $ZDotDir) { return $UserHome }
    $base = $UserHome.TrimEnd('/') + '/'
    if (([System.IO.Path]::GetFullPath($ZDotDir).TrimEnd('/') + '/').StartsWith($base, [System.StringComparison]::Ordinal)) { return $ZDotDir }
    return $UserHome
}

# Arquivo que o bash de LOGIN lê: o primeiro que existir, na ordem dele. O Terminal do macOS abre shell
# de login, que não lê o ~/.bashrc. Só cria o .bash_profile se não houver nenhum: criá-lo ao lado de um
# .profile faria o bash passar a ignorar o .profile do usuário.
function Get-BashLoginRc {
    param([Parameter(Mandatory)][string]$UserHome)
    foreach ($n in '.bash_profile', '.bash_login', '.profile') {
        $p = Join-Path $UserHome $n
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return (Join-Path $UserHome '.bash_profile')
}

function Install-BashShim {
    # Injeta/atualiza o bloco do shim num rc de shell POSIX, idempotente (igual a Install-ProfileShim,
    # porém com LF). Chame uma vez por arquivo (~/.bashrc, ~/.zshrc, config.fish). -Block permite
    # passar um bloco específico (ex.: fish); vazio = usa o bloco bash/zsh padrão.
    # -MarkerStart/-MarkerEnd: um SEGUNDO bloco gerenciado (ex.: o do Homebrew no ~/.zprofile) usa os
    # seus — senão o padrão de substituição casaria o bloco nsp e o apagaria. -Label só nomeia na saída.
    param(
        [Parameter(Mandatory)][string]$RcPath,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][hashtable]$Summary,
        [string]$Block = '',
        [string]$MarkerStart = $script:ShimMarkerStart,
        [string]$MarkerEnd = $script:ShimMarkerEnd,
        [string]$Label = 'nsp/sddcheck',
        [switch]$Check,
        [switch]$DryRun
    )
    if (-not $Block) { $Block = Get-BashShimBlock -RepoRoot $RepoRoot }
    $block   = $Block
    $exists  = Test-Path -LiteralPath $RcPath -PathType Leaf
    $current = if ($exists) { Get-Content -LiteralPath $RcPath -Raw } else { '' }
    $rcName  = Split-Path -Leaf $RcPath

    $pattern  = '(?s)' + [regex]::Escape($MarkerStart) + '.*?' + [regex]::Escape($MarkerEnd)
    $hasBlock = [regex]::IsMatch($current, $pattern)

    if ($hasBlock) {
        $target = [regex]::Replace($current, $pattern, { $block }.GetNewClosure())
    }
    else {
        $sep    = if (-not $exists -or [string]::IsNullOrEmpty($current)) { '' }
                  elseif ($current.EndsWith("`n")) { '' } else { "`n" }
        $target = $current + $sep + $block + "`n"
    }

    if ($exists -and ($target.Trim() -eq $current.Trim())) {
        Write-Step SKIP "shim $rcName ($Label) já atualizado"
        $Summary.Skipped++
        return
    }
    if ($Check)  { Write-Step INFO ("shim $rcName ($Label) ({0})" -f $(if ($hasBlock) { 'difere' } else { 'faltando' })); return }
    if ($DryRun) { Write-Step DRY  "escreve shim: $RcPath"; return }

    try {
        $dir = Split-Path -Parent $RcPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if ($exists) {
            $bak = Backup-File -Path $RcPath
            if ($bak) { Write-Step BACKUP (Split-Path -Leaf $bak); $Summary.Backup++ }
        }
        # UTF-8 sem BOM e LF (rc de shell não deve ter BOM nem CRLF).
        [System.IO.File]::WriteAllText($RcPath, $target, [System.Text.UTF8Encoding]::new($false))
        Write-Step OK "shim $rcName ($Label)"
        $Summary.Installed++
    }
    catch {
        Write-Step FAIL "shim $rcName — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += "shim:$rcName"
    }
}

# --- Managed policy (opt-in interativo, exige admin) ---------------------
# Governança no topo da hierarquia, em caminho de SISTEMA: exige elevação. O onboarding pergunta antes
# (copia direto se elevado; senão relança só este passo via UAC).
function Test-IsAdmin {
    # True se a sessão atual está elevada (Administrador). Apenas Windows; fora dele, $false.
    if (-not ((($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows))) { return $false }
    $id  = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $pri = [System.Security.Principal.WindowsPrincipal]::new($id)
    return $pri.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Copy-ManagedPolicyFile {
    # Copia managed-settings.json -> destino (cria dir, backup se existir). Operação de
    # arquivo pura — sem prompt/elevação. Retorna $true em sucesso; atualiza $Summary em falha.
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath,
        [Parameter(Mandatory)][hashtable]$Summary
    )
    try {
        $destDir = Split-Path -Parent $DestPath
        if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        }
        if (Test-Path -LiteralPath $DestPath -PathType Leaf) {
            $bak = Backup-File -Path $DestPath
            if ($bak) { Write-Step BACKUP (Split-Path -Leaf $bak); $Summary.Backup++ }
        }
        Copy-Item -LiteralPath $SourcePath -Destination $DestPath -Force -ErrorAction Stop
        return $true
    }
    catch {
        Write-Step FAIL "managed policy — $($_.Exception.Message)"
        $Summary.Failed++
        $Summary.Failures += 'managed-policy'
        return $false
    }
}

function Invoke-ElevatedManagedPolicyCopy {
    # Relança um PowerShell elevado (UAC) só para copiar o managed-settings.json ao caminho de
    # sistema. Retorna $true se o destino existir após a operação. Cancelar o UAC -> $false.
    # -BackupPath: copia antes a política que já está lá. Se o backup falhar, nada é sobrescrito.
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath,
        [string]$BackupPath = ''
    )
    $destDir = Split-Path -Parent $DestPath
    # Aspas simples escapadas ('') para embutir caminhos como literais seguros no -Command.
    $srcEsc = $SourcePath -replace "'", "''"
    $dstEsc = $DestPath   -replace "'", "''"
    $dirEsc = $destDir    -replace "'", "''"
    $bakEsc = $BackupPath -replace "'", "''"
    $inner  = "`$ErrorActionPreference = 'Stop'; New-Item -ItemType Directory -Force -Path '$dirEsc' | Out-Null; "
    if ($BackupPath) { $inner += "Copy-Item -LiteralPath '$dstEsc' -Destination '$bakEsc' -Force; " }
    $inner += "Copy-Item -LiteralPath '$srcEsc' -Destination '$dstEsc' -Force"
    $exe = (Get-Process -Id $PID).Path   # pwsh.exe ou powershell.exe da sessão atual
    try {
        $p = Start-Process -FilePath $exe `
            -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $inner) `
            -Verb RunAs -Wait -PassThru -ErrorAction Stop
        return ($p.ExitCode -eq 0 -and (Test-Path -LiteralPath $DestPath -PathType Leaf))
    }
    catch {
        # UAC cancelado lança exceção -> tratado como recusa.
        return $false
    }
}

# --- Elevação POSIX (Linux/macOS) p/ a managed policy --------------------
function Test-IsRoot {
    # True se a sessão POSIX é root (EUID 0). Em Windows, sempre $false.
    if ((($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows)) { return $false }
    try { return ((& id -u) -eq '0') } catch { return $false }
}

function Invoke-SudoManagedPolicyCopy {
    # Copia o managed-settings.json p/ um caminho de sistema POSIX via sudo (cria dir, modo 644).
    # Retorna $true se o destino existir após a operação. Sem sudo no PATH -> $false.
    # -BackupPath: copia antes a política que já está lá. Se o backup falhar, nada é sobrescrito.
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath,
        [string]$BackupPath = ''
    )
    if (-not (Test-CommandExists 'sudo')) { return $false }
    $destDir = Split-Path -Parent $DestPath
    try {
        & sudo install -d -m 755 $destDir
        if ($LASTEXITCODE -ne 0) { return $false }
        if ($BackupPath) {
            & sudo cp -p $DestPath $BackupPath
            if ($LASTEXITCODE -ne 0) { return $false }
        }
        & sudo install -m 644 $SourcePath $DestPath
        return ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $DestPath -PathType Leaf))
    }
    catch { return $false }
}

function Install-ManagedPolicy {
    # Aplica (opt-in) a managed policy num caminho de sistema. Por padrão PERGUNTA ao usuário;
    # escrever exige elevação — no Windows relança via UAC, em Linux/macOS copia via sudo.
    # -Decision Ask|Yes|No controla o prompt (Yes/No injetáveis em testes/automação).
    # -IsAdmin é resolvido por SO quando não informado (Test-IsAdmin/Test-IsRoot; injetável em testes).
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][hashtable]$Summary,
        [string]$DestDir = 'C:\Program Files\ClaudeCode',
        [ValidateSet('Ask', 'Yes', 'No')][string]$Decision = 'Ask',
        [string]$OS = (Get-OnboardingOS),
        [switch]$Check,
        [switch]$DryRun,
        [switch]$IsAdmin
    )
    if (-not $PSBoundParameters.ContainsKey('IsAdmin')) {
        $IsAdmin = if ($OS -eq 'Windows') { [bool](Test-IsAdmin) } else { [bool](Test-IsRoot) }
    }

    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        Write-Step WARN "managed policy: template não encontrado ($SourcePath)"
        $Summary.Warn++
        return
    }

    $destPath = Join-Path $DestDir 'managed-settings.json'
    $exists   = Test-Path -LiteralPath $destPath -PathType Leaf

    # Já aplicada e idêntica -> nada a fazer (não pergunta).
    if ($exists -and -not (Test-FilesDiffer -A $SourcePath -B $destPath)) {
        Write-Step SKIP 'managed policy já aplicada (idêntica)'
        $Summary.Skipped++
        return
    }
    if ($Check) {
        $state = if ($exists) { 'difere' } else { 'não aplicada' }
        Write-Step INFO "managed policy ($state)"
        return
    }
    # O dry-run segue a MESMA decisão da execução real: com -Decision No (o -NonInteractive) nada é escrito.
    if ($DryRun) {
        $vaiPular = ($Decision -eq 'No') -or ($Decision -eq 'Ask' -and -not [Environment]::UserInteractive)
        if ($vaiPular) {
            Write-Step SKIP 'managed policy: pularia (opt-in não aceito nesta execução)'
            $Summary.Skipped++
        }
        elseif ($Decision -eq 'Ask') {
            Write-Step DRY "perguntaria se aplica a managed policy em $destPath (opt-in)"
        }
        else {
            Write-Step DRY "aplicaria managed policy em $destPath"
        }
        return
    }

    # --- decisão do usuário (interativa por padrão) ---
    $accept = switch ($Decision) {
        'Yes' { $true }
        'No' { $false }
        default {
            if (-not [Environment]::UserInteractive) {
                Write-Step SKIP 'managed policy: sessão não interativa — pulada (opt-in)'
                $Summary.Skipped++
                return
            }
            Write-Host ''
            Write-Host '  Aplicar managed policy? ' -NoNewline
            Write-Host '(exige admin) ' -ForegroundColor DarkGray -NoNewline
            Write-Host '(altamente recomendado)' -ForegroundColor Green
            ((Read-Host '  [s/N]') -match '^\s*(s|sim|y|yes)\s*$')
        }
    }
    if (-not $accept) {
        Write-Step SKIP 'managed policy não aplicada (opt-in recusado)'
        $Summary.Skipped++
        return
    }

    # --- aplicação (exige admin) ---
    if ($IsAdmin) {
        if (Copy-ManagedPolicyFile -SourcePath $SourcePath -DestPath $destPath -Summary $Summary) {
            Write-Step OK 'managed policy aplicada (reinicie o Claude Code)'
            $Summary.Installed++
        }
        return
    }

    # Quem copia é o processo elevado, então é ele que faz o backup; o caminho sai daqui para ser relatado.
    $bak = if ($exists) { "$destPath.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" } else { '' }
    if ($OS -eq 'Windows') {
        Write-Step INFO 'managed policy exige admin — solicitando elevação (UAC)...'
        $elevated = Invoke-ElevatedManagedPolicyCopy -SourcePath $SourcePath -DestPath $destPath -BackupPath $bak
    }
    else {
        Write-Step INFO 'managed policy exige root — copiando via sudo...'
        $elevated = Invoke-SudoManagedPolicyCopy -SourcePath $SourcePath -DestPath $destPath -BackupPath $bak
    }
    if ($bak -and (Test-Path -LiteralPath $bak -PathType Leaf)) {
        Write-Step BACKUP (Split-Path -Leaf $bak)
        $Summary.Backup++
    }
    if ($elevated) {
        Write-Step OK 'managed policy aplicada via elevação (reinicie o Claude Code)'
        $Summary.Installed++
    }
    else {
        Write-Step WARN 'managed policy não aplicada (elevação cancelada ou falhou)'
        $Summary.Warn++
    }
}

# --- Conteúdo do marcador de versão do scaffold (.claude/.scaffold-version) --
function Get-ScaffoldVersionContent {
    # Metadado gravado no projeto gerado: identifica qual framework/commit o produziu,
    # Metadado do projeto gerado, base do `new-project.ps1 -Update`. Recebe commit e versão já resolvidos
    # (pura: sem git nem disco).
    #
    # template_version serve para comparar e framework_commit para rastrear: o SHA vira 'unknown' em zip e o
    # espelho publicado tem histórico git próprio; a VERSION é a mesma nos dois.
    #
    # -Version é MANDATORY: um default gravaria marcador errado sem erro. Sem versão, passe 'unknown'.
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$Version,
        [string]$Commit = 'unknown',
        [string]$Stamp,
        # NÃO nomear '$Profile': colide com a variável AUTOMÁTICA $PROFILE do PowerShell
        # (PSAvoidAssignmentToAutomaticVariable). O Alias mantém a chamada `-Profile` intacta.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full',
        # Só em projeto que já existia (ver New-ScaffoldPlacement).
        [AllowNull()][pscustomobject]$Placement
    )
    if (-not $Stamp) {
        $Stamp = (Get-Date).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $rootEsc = $RepoRoot -replace '\\', '/'
    $lugar = @(if ($Placement) {
            "contract: $(if ($Placement.ContractInRules) { 'rules' } else { 'root' })"
            "mode: $(if ($Placement.Personal) { 'personal' } else { 'shared' })"
            # '|' não entra em nome de arquivo no Windows.
            "team_files: $(@($Placement.TeamFiles | Where-Object { $_ }) -join '|')"
        })
    @(
        '# Scaffold version — gerado por onboarding/new-project.ps1'
        '# Identifica o framework que gerou este projeto (para upgrades futuros).'
        "generated_at: $Stamp"
        "template_version: $Version"
        "framework_commit: $Commit"
        # Sem isto o `nsp -Update` traria de volta, como 'novo', toda rule que o perfil mvp cortou.
        "profile: $ScaffoldProfile"
        "framework_root: $rootEsc"
        $lugar
    ) -join "`r`n"
}

function Get-FrameworkVersion {
    # FONTE ÚNICA da leitura do arquivo VERSION do framework. Devolve a versão semântica
    # (ex.: '0.8.17') ou 'unknown' se o arquivo não existir/estiver vazio — nunca lança:
    # não ter VERSION não pode impedir a criação de um projeto.
    param([Parameter(Mandatory)][string]$RepoRoot)

    $file = Join-Path $RepoRoot 'VERSION'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return 'unknown' }
    $raw = (Get-Content -LiteralPath $file -Raw -ErrorAction SilentlyContinue)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 'unknown' }
    return $raw.Trim()
}

function Read-ScaffoldVersion {
    # Lê o marcador .claude/.scaffold-version de um projeto já gerado e devolve os campos
    # (FrameworkCommit/TemplateVersion/GeneratedAt/FrameworkRoot). Pura/read-only. Retorna $null se o
    # marcador estiver ausente ou sem framework_commit (não é um projeto scaffolded reconhecível).
    #
    # Projeto antigo não tem template_version: TemplateVersion vem 'unknown', que quem compara trata como
    # "não sei", nunca como "desatualizado". O predicado de projeto scaffolded é framework_commit.
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.claude\.scaffold-version'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }

    # var local '$prof', NÃO '$profile': $PROFILE é variável automática (colisão sinalizada pelo PSSA).
    $commit = $null; $generated = $null; $root = $null; $version = $null; $prof = $null
    $contract = $null; $mode = $null; $team = @()
    foreach ($line in (Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*framework_commit\s*:\s*(.+?)\s*$')    { $commit = $Matches[1].Trim() }
        elseif ($line -match '^\s*template_version\s*:\s*(.+?)\s*$') { $version = $Matches[1].Trim() }
        elseif ($line -match '^\s*generated_at\s*:\s*(.+?)\s*$')    { $generated = $Matches[1].Trim() }
        elseif ($line -match '^\s*profile\s*:\s*(.+?)\s*$')         { $prof = $Matches[1].Trim() }
        elseif ($line -match '^\s*framework_root\s*:\s*(.+?)\s*$')  { $root = $Matches[1].Trim() }
        elseif ($line -match '^\s*contract\s*:\s*(.+?)\s*$')        { $contract = $Matches[1].Trim() }
        elseif ($line -match '^\s*mode\s*:\s*(.+?)\s*$')            { $mode = $Matches[1].Trim() }
        elseif ($line -match '^\s*team_files\s*:\s*(.+?)\s*$')      { $team = @($Matches[1].Trim() -split '\|' | Where-Object { $_ }) }
    }
    if (-not $commit) { return $null }

    return [pscustomobject]@{
        FrameworkCommit = $commit
        TemplateVersion = if ($version) { $version } else { 'unknown' }
        GeneratedAt     = $generated
        # Marcador sem 'profile' = projeto anterior ao perfil = 'full'. Nunca mvp: o -Update APAGARIA rules.
        Profile         = if ($prof -in @('full', 'mvp')) { $prof } else { 'full' }
        FrameworkRoot   = $root
        # $null = projeto criado do zero (ou anterior a este campo): nada a desviar.
        Placement       = if ($contract) {
            [pscustomobject]@{ ContractInRules = ($contract -eq 'rules'); Personal = ($mode -eq 'personal'); TeamFiles = [string[]]@($team) }
        } else { $null }
    }
}

# --- Perfil do scaffold: 'mvp' (default, enxuto) × 'full' ---------------
# O 'mvp' entrega o NÚCLEO; o 'full', as rules always-on e os hooks de processo.
#
# O 'mvp' NÃO corta:
#  * `.githooks/pre-commit` (secret-scan), a única peça de SEGURANÇA do scaffold. `secret-guard` e
#    `destructive-guard` vivem em `~/.claude` e o projeto os herda.
#  * `curation-nudge`: read-only e não-bloqueante; leva os avisos de projeto não inicializado.
#  * `complementary-repo-guard` e a rule do predicado: a trava de escrita no repo alheio que o
#    `/complementary-repos` promete.
#
# Regra: command e o hook ou a rule que o alimenta entram ou saem JUNTOS (`/orchestrate`, `/max`).
$script:MvpHooksKeep = @(
    'curation-nudge.ps1'
    'curation-nudge.sh'
    'complementary-repo-guard.ps1'   # backstop do /complementary-repos, que o mvp entrega
    'complementary-repo-guard.sh'
    'supplement-hint.ps1'            # lembra o /supplements, que o mvp entrega
    'supplement-hint.sh'
    'supplement-hint.triggers'
)
$script:MvpOrchestrationCut = @(
    '.claude/commands/orchestrate.md'
    '.claude/commands/max.md'
    '.claude/postures/orchestration.md'
    '.claude/postures/max-mode.md'
    '.claude/postures/agent-routing-advanced.md'
    '.claude/postures/documentation.md'     # o corpo da rule documentation.md, que o mvp corta
)
$script:MvpRulesKeep = @(
    'workflow-sdd.md'      # o ciclo SDD é a razão de o scaffold existir — sem isto não sobra projeto
    'project-context.md'   # o /setup preenche; é o que diz "que projeto é este"
    'cli-first.md'         # barata (~1,8k) e vale desde a primeira linha de código
    'tooling.md'           # os commands resolvem a camada tools/ por ela — cortar quebraria /check e cia.
    'complementary-repos.md' # predicado do /complementary-repos; sem ela a postura nunca é lida
    # As duas de área (`paths:`, carregam só ao ler `.claude/kb/`): 0 token de always-on, e cortá-las
    # deixaria a KB do mvp apontando para regra ausente.
    'docs-first.md'
    'kb-taxonomy.md'
)

function Test-ScaffoldRelInProfile {
    # PURA. Este arquivo do template entra no perfil pedido?
    # 'full' -> tudo (comportamento histórico, default: quem não pediu nada não muda de vida).
    # 'full' -> tudo (default). 'mvp' -> corta as rules opcionais e os hooks de processo.
    # Rel vem com '\' (Get-BaselineMap); normaliza para '/' antes de comparar.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Rel,
        # '$ScaffoldProfile' (Alias 'Profile'): $PROFILE é variável automática — ver Get-ScaffoldVersionContent.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full'
    )
    if ($ScaffoldProfile -eq 'full') { return $true }
    if ([string]::IsNullOrWhiteSpace($Rel)) { return $true }
    if ($Rel -eq $script:ContractRuleRel) { return $true }   # é o AGENTS.md em outro lugar

    $r = $Rel -replace '\\', '/'

    # Rules: só o núcleo, o grosso da economia (~8k chars, ~3,8k tokens always-on), conta guardada por
    # tools/tests/perfil-claims.Tests.ps1.
    if ($r -match '^\.claude/rules/(.+)$') {
        return ($script:MvpRulesKeep -contains $Matches[1])
    }
    # Hooks do PROJETO. O pre-commit anti-segredo não passa por aqui: vive em .githooks/.
    if ($r -match '^\.claude/hooks/(.+)$') {
        return ($script:MvpHooksKeep -contains $Matches[1])
    }
    # Camada SOB DEMANDA que pressupõe a rule cortada (ver $script:MvpOrchestrationCut).
    if ($script:MvpOrchestrationCut -contains $r) { return $false }

    return $true
}

function Remove-JsonHookEntry {
    # PURA. Devolve uma CÓPIA do settings.json sem as entradas de hook que apontam para arquivos
    # ausentes.
    #
    # Poda de baixo para cima: entrada -> matcher vazio -> evento vazio -> a chave `hooks`.
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        # Nomes de arquivo (não caminhos) que NÃO foram entregues: 'curation-nudge.ps1', ... Só sai a entrada
        # que chama o arquivo em .claude/hooks/: o homônimo do usuário, em outra pasta, é dele.
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$MissingFileName
    )
    if (-not $Object) { return $Object }
    $missing = @($MissingFileName | Where-Object { $_ } | ForEach-Object { '\.claude[\\/]+hooks[\\/]+' + [regex]::Escape($_) + '(?![\w.-])' })
    if ($missing.Count -eq 0) { return $Object }
    $hooks = $Object.PSObject.Properties['hooks']
    if (-not $hooks -or -not $hooks.Value) { return $Object }

    $novosEventos = [ordered]@{}
    foreach ($evento in $hooks.Value.PSObject.Properties) {
        $matchersVivos = @(foreach ($matcher in @($evento.Value)) {
                $entradasVivas = @(foreach ($h in @($matcher.hooks)) {
                        $cmd = [string](Get-JsonPropertyValue -Object $h -Name 'command')
                        if (@($missing | Where-Object { $cmd -match $_ }).Count -gt 0) { continue }
                        $h
                    })
                if ($entradasVivas.Count -eq 0) { continue }
                $copia = [ordered]@{}
                foreach ($p in $matcher.PSObject.Properties) {
                    # O `if` COMO EXPRESSÃO desembrulha coleção de 1 item, e aí o ConvertTo-Json
                    # emite `"hooks": { ... }` em vez de `[ { ... } ]` — o Claude Code lê um objeto
                    # onde espera lista e o hook some em silêncio. Atribuição separada + [object[]].
                    if ($p.Name -eq 'hooks') { $copia[$p.Name] = [object[]]$entradasVivas }
                    else { $copia[$p.Name] = $p.Value }
                }
                [pscustomobject]$copia
            })
        if ($matchersVivos.Count -eq 0) { continue }
        $novosEventos[$evento.Name] = $matchersVivos
    }

    if ($novosEventos.Count -eq 0) { return (Remove-JsonProperty -Object $Object -Name 'hooks') }

    $out = [ordered]@{}
    foreach ($p in $Object.PSObject.Properties) {
        # Atribuição direta, e não `if` como expressão: ele faria de uma lista de 1 item um texto, e da vazia, null.
        if ($p.Name -eq 'hooks') { $out[$p.Name] = [pscustomobject]$novosEventos } else { $out[$p.Name] = $p.Value }
    }
    return [pscustomobject]$out
}

function Get-JsonPropertyValue {
    # Acesso seguro a propriedade sob Set-StrictMode: propriedade ausente devolve $null em vez de
    # lançar. O mesmo molde do Get-PropOrNull que os hooks usam.
    param([AllowNull()]$Object, [Parameter(Mandatory)][string]$Name)
    if (-not $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if (-not $p) { return $null }
    return $p.Value
}

# Índice do último conjunto de removidos visto. Um new-project (ou o plano de um -Update) reescreve
# dezenas de .md com o MESMO conjunto, e prepará-lo a cada arquivo repetia o mesmo trabalho.
$script:RewriteIndex = $null

function Get-ScaffoldRewriteIndex {
    # O que o Get-ScaffoldProfileRewrite deriva do conjunto de removidos, montado uma vez por conjunto:
    # caminhos normalizados, tokens de command e a regex que diz se um texto cita algum deles.
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$RemovedRel)

    $chave = $RemovedRel -join "`n"
    if ($script:RewriteIndex -and $script:RewriteIndex.Chave -ceq $chave) { return $script:RewriteIndex }

    # TrimStart('./') seria armadilha: come CHARS, não o prefixo ('.claude/x' viraria 'claude/x').
    $removed = @($RemovedRel | Where-Object { $_ } | ForEach-Object { ($_ -replace '\\', '/') -replace '^\./', '' })
    # Commands que saíram viram token de tabela: '.claude/commands/orchestrate.md' -> '`/orchestrate`'.
    $cmdTokens = @($removed | ForEach-Object {
            if ($_ -match '(^|/)commands/([^/]+)\.md$') { '`/' + $Matches[2] + '`' }
        })
    $folhas = @($removed | ForEach-Object { Split-Path $_ -Leaf })
    # Sem caixa: superconjunto do `-contains`/`Contains` que o laço usa para decidir.
    $citaRx = [regex]::new((@(@($folhas) + $cmdTokens | ForEach-Object { [regex]::Escape($_) }) -join '|'),
        [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant')

    $script:RewriteIndex = [pscustomobject]@{
        Chave = $chave; Removed = $removed; CmdTokens = $cmdTokens; Folhas = $folhas; CitaRx = $citaRx
    }
    return $script:RewriteIndex
}

function Get-ScaffoldProfileRewrite {
    # PURA. Reescreve um CONTRATO entregue (AGENTS.md, CLAUDE.md, um command) para o conjunto de
    # arquivos que o perfil de fato entrega.
    #
    # Sem isto, o perfil recortaria `rules/` e `hooks/` e não tocaria em quem os CITA: links quebrados no
    # `/check` e um `AGENTS.md` mandando seguir rules que não estão no disco.
    # A FORMA da linha decide:
    #  1. ENTRADA DE CATÁLOGO (item de lista ou célula que COMEÇA com o link, e qualquer linha dentro do
    #     bloco `<!-- sync-context:start:rules -->`): a linha SAI.
    #  2. PROSA: o link vira TEXTO com a ausência dita.
    #  3. LINHA DE TABELA cuja primeira célula é um COMMAND removido (`` `/orchestrate` ``): sai também;
    #     a tabela de commands não usa link, então nenhum lint pegaria.
    #
    # Alvo casa por SUFIXO normalizado (`.claude/rules/x.md` ou `../postures/x.md`).
    # $ProfileName é usado no scriptblock de [regex]::Replace, que o PSSA não rastreia.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = '$ProfileName usado no scriptblock de [regex]::Replace — PSSA não o rastreia')]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        # Caminhos relativos (separador de qualquer SO) que o perfil NÃO entrega.
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$RemovedRel,
        [string]$ProfileName = 'mvp',
        # Caminho relativo do arquivo reescrito: resolve link de mesma pasta. Opcional (sem ele, só o
        # casamento por sufixo, que exige '/' no alvo).
        [string]$FromRel
    )
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $indice = Get-ScaffoldRewriteIndex -RemovedRel $RemovedRel
    $removed = $indice.Removed
    if ($removed.Count -eq 0) { return $Text }

    # ATALHO: sem o nome de um arquivo removido nem token de command removido, nada muda além do fim de linha.
    $citaRx = $indice.CitaRx
    if (-not $citaRx.IsMatch($Text)) { return ($Text -replace "`r`n", "`n") }

    # $true quando o alvo de um link markdown aponta para algo que o perfil não entrega.
    $isRemoved = {
        param([string]$Target)
        # Com -FromRel, o alvo é resolvido da pasta do arquivo: único jeito de pegar o link de mesma pasta
        # (`[/max](max.md)`), que o casamento por sufixo recusa por não ter '/'.
        $semAncora = (($Target -replace '\\', '/') -split '#')[0]
        if ($FromRel -and $semAncora -notmatch '^[a-z][a-z0-9+.-]*:' -and $semAncora -notmatch '^/') {
            $pasta = Split-Path ($FromRel -replace '\\', '/') -Parent
            $partes = [System.Collections.Generic.List[string]]::new()
            foreach ($seg in ((($pasta -replace '\\', '/') + '/' + $semAncora) -split '/')) {
                if ($seg -eq '' -or $seg -eq '.') { continue }
                if ($seg -eq '..') { if ($partes.Count) { $partes.RemoveAt($partes.Count - 1) }; continue }
                $partes.Add($seg)
            }
            if ($removed -contains ($partes -join '/')) { return $true }
        }
        $t = ($Target -replace '\\', '/') -replace '^(\.\./)+', '' -replace '^\./', ''
        $t = ($t -split '#')[0]
        if ($t -notmatch '/' -or $t -notmatch '\.md$') { return $false }
        foreach ($r in $removed) { if ($r.EndsWith($t)) { return $true } }
        return $false
    }

    $cmdTokens = $indice.CmdTokens
    $linkRx = '\[([^\]]+)\]\(([^)]+)\)'
    $avaliador = [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        if (& $isRemoved $m.Groups[2].Value) { "$($m.Groups[1].Value) (nao entregue no perfil $ProfileName)" }
        else { $m.Value }
    }
    # Code span: caminho com '/' casa como link; nome solto (`` `agent-routing.md` ``) só quando é uma RULE
    # removida, senão marcaria `semantic-search.md` da postura, que o mvp entrega.
    $isRemovedSpan = {
        param([string]$Target)
        if (& $isRemoved $Target) { return $true }
        if ($Target -notmatch '/') { return ($removed -contains ".claude/rules/$Target") }
        return $false
    }
    $spanRx = '`([^`\s]+\.md)`(?! \(nao entregue no perfil)'
    $avaliadorSpan = [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        if (& $isRemovedSpan $m.Groups[1].Value) { "$($m.Value) (nao entregue no perfil $ProfileName)" }
        else { $m.Value }
    }
    $folhas = $indice.Folhas
    $out = [System.Collections.Generic.List[string]]::new()
    $dentroDaLista = $false
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '<!--\s*sync-context:start:rules\s*-->') { $dentroDaLista = $true; $out.Add($line); continue }
        if ($line -match '<!--\s*sync-context:end:rules\s*-->')   { $dentroDaLista = $false; $out.Add($line); continue }
        # Depois dos marcadores: eles mudam o estado mesmo sem citar nada.
        if (-not $citaRx.IsMatch($line)) { $out.Add($line); continue }

        $m = [regex]::Match($line, $linkRx)
        $temLinkMorto = $m.Success -and (& $isRemoved $m.Groups[2].Value)

        # Catálogo: a linha começa com o link (item de lista ou célula de tabela), ou está na lista
        # de rules. Fora disso, um link no MEIO da frase é prosa e não justifica apagar a linha.
        $ehEntradaDeCatalogo = $line -match '^\s*([-*+]|\|)\s*\[' -or $dentroDaLista
        if ($temLinkMorto -and $ehEntradaDeCatalogo) { continue }

        # Tabela sem link: a primeira célula nomeia um command que o perfil não entrega.
        if ($cmdTokens.Count -gt 0 -and $line -match '^\s*\|([^|]*)\|') {
            $primeiraCelula = $Matches[1]
            # Contains, NÃO -like: no -like a crase é escape do curinga, e o token é crase.
            if (@($cmdTokens | Where-Object { $primeiraCelula.Contains($_) }).Count -gt 0) { continue }
        }

        # Sem link na linha, o Replace devolveria a própria linha: pula o custo do avaliador.
        $linha = if ($m.Success) { [regex]::Replace($line, $linkRx, $avaliador) } else { $line }

        # CODE SPAN referencia como o link: célula que É o caminho sai; no meio da frase, ganha o aviso. O
        # span já seguido do aviso (texto de link reescrito acima) fica como está.
        if ($linha.IndexOf('`') -ge 0 -and @($folhas | Where-Object { $linha.IndexOf($_, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count -gt 0) {
            if ($linha -match '^\s*\|') {
                $celulas = @($linha.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
                $ponteiroMorto = @($celulas | Where-Object { $_ -match '^`([^`\s]+\.md)`$' -and (& $isRemovedSpan $Matches[1]) })
                if ($ponteiroMorto.Count -gt 0) { continue }
            }
            $linha = [regex]::Replace($linha, $spanRx, $avaliadorSpan)
        }
        $out.Add($linha)
    }
    # O join preserva LF; o chamador grava sem BOM, como o resto do scaffold.
    return ($out -join "`n")
}

function Get-ScaffoldProfileContent {
    # PURA. Os bytes que o perfil ENTREGA para um arquivo do template: .md é reescrito, o settings.json
    # perde os hooks não entregues. Devolve o MESMO array quando não há o que mudar.
    # Usada pela escrita (new-project) e pelo plano do -Update: comparar com o template BRUTO regravaria tudo.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes,
        [Parameter(Mandatory)][string]$Rel,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$RemovedRel,
        [string]$ProfileName = 'mvp'
    )
    $removed = @($RemovedRel | Where-Object { $_ })
    if ($removed.Count -eq 0) { return , $Bytes }
    $r = $Rel -replace '\\', '/'
    $utf8 = [System.Text.UTF8Encoding]::new($false)

    if ($r -like '*.md') {
        # Mesmo decode do ReadAllText que o new-project usava: UTF-8, BOM descartado.
        $ini = if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { 3 } else { 0 }
        $antes = $utf8.GetString($Bytes, $ini, $Bytes.Length - $ini)
        $depois = Get-ScaffoldProfileRewrite -Text $antes -RemovedRel $removed -ProfileName $ProfileName -FromRel $Rel
        if ($depois -ceq $antes) { return , $Bytes }
        return , $utf8.GetBytes($depois)
    }

    if ($r -in '.claude/settings.json', '.claude/settings.local.json') {
        $hooksFora = @($removed | Where-Object { ($_ -replace '\\', '/') -like '.claude/hooks/*' } |
                ForEach-Object { Split-Path ($_ -replace '\\', '/') -Leaf })
        if ($hooksFora.Count -eq 0) { return , $Bytes }
        $obj = $utf8.GetString($Bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json
        if (-not $obj.PSObject.Properties['hooks']) { return , $Bytes }
        $obj = Remove-JsonHookEntry -Object $obj -MissingFileName $hooksFora
        return , $utf8.GetBytes(($obj | ConvertTo-Json -Depth 20))
    }

    return , $Bytes
}

function Remove-JsonProperty {
    # PURA. Devolve uma CÓPIA do objeto sem a propriedade pedida (não muta o original).
    # Usada para tirar a chave "hooks" do settings.json quando nenhum hook sobra: config órfã é pior que
    # config ausente.
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Name
    )
    if (-not $Object) { return $Object }
    $out = [ordered]@{}
    foreach ($p in $Object.PSObject.Properties) {
        if ($p.Name -eq $Name) { continue }
        $out[$p.Name] = $p.Value
    }
    return [pscustomobject]$out
}

# --- Validação do nome/caminho do projeto --------------------------------
function Test-ProjectNameValid {
    # PURA. O nome vira PASTA: valida só o SEGMENTO final (caminho completo e '.' são do Resolve-Path).
    # Retorna [pscustomobject] { Valid; Reason } — Reason vazio quando válido.
    # Nomes reservados do Windows (CON, NUL, COM1...) valem com extensão e em qualquer caixa.
    param([Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Name)

    $r = { param($ok, $why) [pscustomobject]@{ Valid = $ok; Reason = $why } }

    if ([string]::IsNullOrWhiteSpace($Name)) { return (& $r $false 'nome vazio') }
    # NÃO usar .Trim() aqui: trimar antes de checar 'termina com espaço' apagaria a evidência, e
    # 'projeto ' passaria como válido. Esta função valida o nome COMO PEDIDO.
    $n = $Name

    # Caminho é caso legítimo — quem valida é o filesystem. Aqui só olhamos o nome simples.
    if ($n.Contains('\') -or $n.Contains('/') -or $n -match '^[A-Za-z]:') { return (& $r $true '') }
    if ($n -in @('.', '..')) { return (& $r $true '') }

    $invalid = [System.IO.Path]::GetInvalidFileNameChars()
    foreach ($c in $n.ToCharArray()) {
        if ($invalid -contains $c) { return (& $r $false "caractere inválido em nome de pasta: '$c'") }
    }
    if ($n.EndsWith('.') -or $n.EndsWith(' ')) {
        return (& $r $false 'o Windows remove ponto/espaço no fim do nome — a pasta não sairia com o nome pedido')
    }
    $base = ($n -split '\.')[0]
    $reserved = @('CON', 'PRN', 'AUX', 'NUL') + (1..9 | ForEach-Object { "COM$_" }) + (1..9 | ForEach-Object { "LPT$_" })
    if ($reserved -contains $base.ToUpperInvariant()) {
        return (& $r $false "'$base' é um nome reservado do Windows — escolha outro")
    }
    return (& $r $true '')
}

function Test-SameNameNesting {
    # PURA. Detecta o pé-na-jaca de copiar/colar o comando: estar DENTRO de 'meu-projeto\' e rodar
    # PURA, não toca o disco. Estar em 'meu-projeto\' e rodar `nsp meu-projeto` cria 'meu-projeto\meu-projeto'
    # (projeto ANINHADO, dois CLAUDE.md carregados). Verdadeiro só no caso inequívoco: nome simples,
    # relativo, igual ao da pasta atual.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory)][string]$CurrentDir
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $false }

    $p = $Path.Trim().TrimEnd('\', '/')
    if ($p -in @('.', '..', '')) { return $false }
    if ($p.Contains('\') -or $p.Contains('/')) { return $false }   # 'sub/dir' é intenção explícita

    $leaf = Split-Path -Leaf ($CurrentDir.TrimEnd('\', '/'))
    if ([string]::IsNullOrWhiteSpace($leaf)) { return $false }     # raiz de drive (C:\) não tem leaf

    return [string]::Equals($p, $leaf, [System.StringComparison]::OrdinalIgnoreCase)
}

function Resolve-NestingChoice {
    # PURA. Mapeia a resposta do menu de aninhamento -> ação (separada do Read-Host para ser testável).
    # Fail-closed: qualquer coisa que não seja '1'/'2' = 'cancel'.
    param([Parameter()][AllowEmptyString()][AllowNull()][string]$Choice)

    switch (([string]$Choice).Trim()) {
        '1'     { return 'use-current' }   # equipar a pasta atual (o que o usuário quase sempre quer)
        '2'     { return 'nested' }        # criar a subpasta de mesmo nome, ciente
        default { return 'cancel' }
    }
}

function Find-ScaffoldedAncestor {
    # Sobe a árvore a partir de -Dir (exclusive) procurando um projeto JÁ scaffolded
    # (.claude/.scaffold-version). Devolve o caminho do ancestral, ou $null. Read-only.
    param([Parameter(Mandatory)][string]$Dir)

    $cur = Split-Path -Parent $Dir.TrimEnd('\', '/')
    while ($cur -and (Test-Path -LiteralPath $cur -PathType Container)) {
        if (Read-ScaffoldVersion -Path $cur) { return $cur }
        $next = Split-Path -Parent $cur
        if ($next -eq $cur) { break }      # chegou na raiz do drive
        $cur = $next
    }
    return $null
}

# --- Manifest do scaffold (.claude/.scaffold-manifest) --------------------
# SHA-256 de cada arquivo COMO FICOU NO DESTINO na criação/atualização. É o que distingue "o TEMPLATE
# evoluiu" de "o USUÁRIO editou".
#
# Hash do DESTINO, não do template: os .json passam por MERGE (nunca byte-idênticos à fonte), e assim a
# classificação não depende de git, tags nem da pasta do framework (projeto vindo de .zip atualiza igual).
function Test-BinaryContent {
    # Heurística padrão (a mesma do git): há um NUL byte nos primeiros 8k? Então é binário.
    # Só arquivo de TEXTO tem line-ending para normalizar — normalizar um .png o corromperia.
    #
    # AllowEmptyCollection: arquivo VAZIO (.gitkeep) chega como array vazio, que o binding Mandatory rejeita
    # (e o try/catch acima engoliria o erro).
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)
    $limite = [Math]::Min($Bytes.Length, 8000)
    for ($i = 0; $i -lt $limite; $i++) { if ($Bytes[$i] -eq 0) { return $true } }
    return $false
}

function Get-FileSha256 {
    # $null se o arquivo não existir — "ausente" é um estado normal aqui, não um erro.
    #
    # NORMALIZA CRLF -> LF em TEXTO antes de hashear: o new-project escreve CRLF, o git regrava em LF, e o
    # classificador concluiria "o usuário editou" num arquivo intocado.
    # -Raw: hash do byte bruto, só para reconhecer manifest antigo (ver Get-ScaffoldUpgradePlan).
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Raw
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-BytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($Path)) -Raw:$Raw)
}

function Get-BytesSha256 {
    # O corpo do Get-FileSha256, separado do disco: o plano do -Update precisa hashear o template COMO O
    # PERFIL O ENTREGA (Get-ScaffoldProfileContent), que não existe em arquivo nenhum.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes,
        [switch]$Raw
    )
    $bytes = $Bytes
    if (-not $Raw -and -not (Test-BinaryContent -Bytes $bytes)) {
        # CRLF -> LF preservando os bytes: Latin1 (28591) mapeia 0..255 de forma 1:1 e reversível; UTF8
        # mandaria byte inválido para U+FFFD. CR solto fica intacto.
        # Vetorizado: o loop byte-a-byte dominava o tempo do `-Update`.
        $lat1  = [System.Text.Encoding]::GetEncoding(28591)
        $bytes = $lat1.GetBytes(($lat1.GetString($bytes) -replace "`r`n", "`n"))
    }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-ScaffoldManifestContent {
    # Lê o disco do DESTINO (os caminhos absolutos já vêm em Map.Dst — daí não haver um -DestRoot:
    # seria decorativo). Formato `<sha256>  <rel>`, uma linha por arquivo, ordenado por Rel —
    # determinístico, diffável e sem dependência de parser de YAML/JSON.
    #
    # -Skip: arquivos NÃO escritos (preservados por serem customizados). O manifest mantém a entrada anterior
    # (-Previous) ou OMITE, jamais fotografa o disco: hashear o preservado gravaria a customização como "foi
    # isto que entregamos", e o update seguinte a sobrescreveria.
    #
    # -Offered (Rel -> hash do template): os 'conflito' desta rodada. A versão já avisada vira o baseline, e o
    # arquivo passa a 'customizado' em vez de repetir o conflito. É hash do template, nunca do disco.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [AllowNull()][hashtable]$Previous,
        [string[]]$Skip = @(),
        [AllowNull()][hashtable]$Offered
    )
    # 5.1-SAFE: `[string[]]@($null)` devolve $null no 5.1 e o ctor do HashSet lança. Construir vazio e popular.
    $skipSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($Skip)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$skipSet.Add([string]$s) }
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Scaffold manifest — gerado por onboarding/new-project.ps1')
    $lines.Add('# SHA-256 de cada arquivo do template COMO ENTREGUE. Não edite: é o baseline que o')
    $lines.Add('# -Update usa para saber o que você customizou (e portanto NÃO deve sobrescrever).')
    foreach ($item in (@($Map) | Sort-Object Rel)) {
        if ($skipSet.Contains($item.Rel)) {
            # Preservado: baseline antigo, se havia; sem ele fica FORA do manifest e segue 'desconhecido'.
            if ($Offered -and $Offered.ContainsKey($item.Rel)) {
                $lines.Add("$($Offered[$item.Rel])  $($item.Rel)")
            }
            elseif ($Previous -and $Previous.ContainsKey($item.Rel)) {
                $lines.Add("$($Previous[$item.Rel])  $($item.Rel)")
            }
            continue
        }
        $hash = Get-FileSha256 -Path $item.Dst
        if ($hash) { $lines.Add("$hash  $($item.Rel)") }
    }
    # Newline final: sem ela, um append cola a linha nova na última e corrompe as duas.
    return (($lines -join "`r`n") + "`r`n")
}

function Read-ScaffoldManifest {
    # Lê <Path>/.claude/.scaffold-manifest -> hashtable Rel -> Hash. Devolve $null (não @{}) se o
    # arquivo não existir: "não tenho manifest" é diferente de "manifest vazio", e quem classifica
    # PRECISA distinguir os dois — sem baseline, nada pode ser declarado intacto.
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.claude\.scaffold-manifest'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }

    # Parse em fonte única com o manifest do baseline — mesmo formato de linha.
    return (ConvertTo-CanonicalRelMap -Map (ConvertFrom-ManifestText -Lines (Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)))
}

function Test-ScaffoldedProject {
    # Reconhece um projeto scaffolded PELO CONTEÚDO, não pelo marcador. Read-only.
    # Projeto anterior ao marcador também precisa do -Update: o modo CRIAÇÃO sobrescreveria sem classificar.
    # Mesmo predicado da "Guarda de escopo" do AGENTS.md.
    param([Parameter(Mandatory)][string]$Path)

    foreach ($rel in @('.claude\rules\workflow-sdd.md', '.claude\rules\project-context.md')) {
        if (Test-Path -LiteralPath (Join-Path $Path $rel) -PathType Leaf) { return $true }
    }
    return $false
}

function Get-ScaffoldFileClass {
    # PURA. Recebe só hashes e devolve a classe do arquivo: toda decisão de "posso sobrescrever?" mora aqui.
    #
    # BaselineHash = o que entregamos (manifest, $null se projeto legado/arquivo novo no template)
    # DiskHash     = o que está lá agora  ($null se o arquivo não existe no projeto)
    # TemplateHash = o que queremos entregar ($null se o arquivo saiu do template)
    #
    # Sem caso especial para .json, de propósito: passe livre ao merge apagaria arrays do usuário, e o
    # manifest hasheia o DESTINO (pós-merge), então o intacto cai em 'intacto'.
    param(
        [AllowNull()][string]$BaselineHash,
        [AllowNull()][string]$DiskHash,
        [AllowNull()][string]$TemplateHash
    )
    # ── O template NÃO tem mais este arquivo ── o manifest torna a remoção segura: só o nosso se apaga.
    if (-not $TemplateHash) {
        if (-not $DiskHash)     { return 'ausente' }   # não existe em lugar nenhum: nada a fazer
        if (-not $BaselineHash) { return 'local' }     # nunca foi nosso -> é do usuário. NÃO TOCAR.
        # Entregamos e o usuário não mexeu -> podemos retirar com segurança.
        if ($DiskHash -eq $BaselineHash) { return 'removido' }
        # Entregamos, o template retirou, MAS o usuário editou. Apagar aqui é apagar trabalho:
        # preserva e reporta (fail-safe, mesma disciplina do 'conflito').
        return 'orfao'
    }

    # Ausente no projeto. Aqui moram DUAS coisas diferentes.
    if (-not $DiskHash) {
        # Nunca esteve no baseline: é adição pura, não há o que preservar.
        if (-not $BaselineHash) { return 'novo' }
        # ESTAVA no baseline e sumiu do disco: o usuário apagou, e recriar desfaria a escolha em silêncio.
        # Preço: repor arquivo apagado por acidente exige -Force.
        return 'dispensado'
    }

    # Já é exatamente o que o template quer entregar — inclusive quando o usuário editou "para o
    # mesmo lugar". Nada a fazer.
    if ($DiskHash -eq $TemplateHash) { return 'em-dia' }

    # Sem baseline (projeto criado antes do manifest) E difere do template: NÃO DÁ PARA SABER se a
    # diferença é customização ou atraso de versão. Fail-safe: não toca, reporta. Nunca 'intacto' —
    # o custo de errar aqui é apagar trabalho do usuário em silêncio.
    if (-not $BaselineHash) { return 'desconhecido' }

    # Intacto desde a entrega: o usuário nunca mexeu -> fast-forward seguro.
    if ($DiskHash -eq $BaselineHash) { return 'intacto' }

    # Mexeram no arquivo, mas o TEMPLATE NÃO MUDOU: preserva sem pedir comparação à mão.
    if ($TemplateHash -eq $BaselineHash) { return 'customizado' }

    # Mexeram no arquivo E o template quer outra coisa: única classe que exige decisão humana.
    return 'conflito'
}

function Get-ScaffoldGeneratedFile {
    # Artefatos DERIVADOS: o próprio projeto os regenera (`/sync-context` -> Invoke-Resync) a partir dos
    # agentes/KB reais. Divergem do template POR CONSTRUÇÃO, então chamar isso de 'conflito' seria ruído.
    #
    # FONTE: tools/resync.ps1 (Get-ResyncPlan), sem dot-source (o onboarding é standalone). A concordância é
    # verificada em onboarding/tests/scaffold-upgrade.Tests.ps1.
    return @(
        '.claude\agents\AGENT_MAP.md'
        '.claude\kb\_index.yaml'
        'docs\_index.md'
        '.claude\sdd\archive\_index.md'
    )
}

function Get-ClaudeMdAdvice {
    # PURA. Mensagens do -Update sobre o CLAUDE.md preservado (com a tabela de commands, repetida a cada
    # sessão) ou o AGENTS.md preservado sem a seção que mudou de arquivo.
    # Só avisa: o texto é do projeto, e quem troca é o /sync-context, com o ok do usuário.
    param(
        [AllowEmptyString()][AllowNull()][string]$ClaudeMd,
        [AllowEmptyString()][AllowNull()][string]$AgentsMd
    )
    if ($ClaudeMd -match '<!--\s*sync-context:start:commands\s*-->') {
        'CLAUDE.md: repete a lista de commands que o Claude Code já carrega em toda sessão — rode /sync-context no projeto para enxugar'
    }
    elseif ($AgentsMd -and $AgentsMd -notmatch '(?m)^## Específico do Claude Code') {
        "AGENTS.md: falta a seção 'Específico do Claude Code', que saiu do CLAUDE.md — rode /sync-context no projeto para trazê-la"
    }
}

function Get-ScaffoldRetiredGeneratedFile {
    # Derivados que o template já não entrega. Sempre divergem do baseline (o /sync-context os escreveu) e
    # virariam 'orfao'; aqui saem como 'removido'. Só entra caminho que ESTEVE em Get-ScaffoldGeneratedFile.
    return @(
        '.claude\agents\graph.cypher'
        '.claude\agents\graph.json'     # a ligação mora no agente; graph.html é sob demanda
    )
}

function Get-ScaffoldDeliveredBytes {
    # O arquivo do template COMO O PROJETO O RECEBE (.json pelo instalador JSON, todos pelo recorte do
    # perfil). Fonte única do plano do -Update e da criação: contra o bruto, tudo pareceria diferente.
    param(
        [Parameter(Mandatory)][pscustomobject]$Item,
        [AllowEmptyCollection()][string[]]$RemovedRel = @(),
        [ValidateSet('full', 'mvp')][string]$ProfileName = 'full'
    )
    # Atribuição direta, não `$x = if (...)`: o if DESENROLA o byte[] vazio de um .gitkeep em $null, e o
    # binding do -Bytes o rejeita.
    [byte[]]$tplBytes = [System.IO.File]::ReadAllBytes($Item.Src)
    if ($Item.Rel -eq $script:ContractRuleRel) {
        # O recorte do perfil resolve link relativo à raiz: roda antes de o texto mudar de pasta.
        [byte[]]$contrato = Get-ScaffoldProfileContent -Bytes $tplBytes -Rel 'AGENTS.md' -RemovedRel $RemovedRel -ProfileName $ProfileName
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        $texto = ConvertTo-ContractRule -Text $utf8.GetString($contrato).TrimStart([char]0xFEFF) -Personal:$Item.Personal
        return , $utf8.GetBytes($texto)
    }
    if ([System.IO.Path]::GetExtension($Item.Src) -ieq '.json') {
        $tplBytes = [System.Text.UTF8Encoding]::new($false).GetBytes((Get-JsonBaselineMerge -Src $Item.Src -Dst $null -Rel $Item.Rel).Json)
    }
    [byte[]]$entregue = Get-ScaffoldProfileContent -Bytes $tplBytes -Rel $Item.Rel -RemovedRel $RemovedRel -ProfileName $ProfileName
    return , $entregue
}

# --- Projeto que já existia: nada do time é trocado -----------------------
# O contrato (AGENTS.md do template) vai para uma rule, que o Claude Code carrega JUNTO com o CLAUDE.md ou o
# AGENTS.md do time. Criar um CLAUDE.md/CLAUDE.local.md desligaria a leitura do AGENTS.md dele.
$script:ContractRuleRel = '.claude\rules\native-sdd.md'

function Get-ManifestHookName {
    # PURA. Nomes dos arquivos de gancho que o manifest diz que entregamos.
    param([Parameter(Mandatory)][AllowNull()][hashtable]$Manifest)
    if (-not $Manifest) { return }
    $Manifest.Keys | Where-Object { $_ -like '.claude\hooks\*' } | ForEach-Object { ($_ -split '\\')[-1] }
}

function New-ScaffoldPlacement {
    # Read-only. O que a 1ª instalação encontra no projeto: que arquivos já são do time e para onde vai o
    # contrato. Devolve $null quando não há nada a desviar (projeto novo).
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [Parameter(Mandatory)][string]$DestRoot,
        [ValidateSet('full', 'mvp')][string]$ProfileName = 'full',
        [AllowEmptyCollection()][string[]]$RemovedRel = @(),
        [switch]$Personal
    )
    $time = @(foreach ($item in $Map) {
            if ($item.Rel -eq '.claude\settings.json') {
                # É mesclado, e não deixado de lado: entra na lista para o -Update manter o que é dele.
                $rel = if ($Personal) { '.claude\settings.local.json' } else { $item.Rel }
                if (Test-Path -LiteralPath (Join-Path $DestRoot $rel) -PathType Leaf) { $rel }
                continue
            }
            if (-not (Test-Path -LiteralPath $item.Dst -PathType Leaf)) { continue }
            $nosso = Get-BytesSha256 -Bytes (Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $RemovedRel -ProfileName $ProfileName)
            if ((Get-FileSha256 -Path $item.Dst) -ne $nosso) { $item.Rel }
        })
    # No modo pessoal o contrato vai sempre para a rule: um AGENTS.md novo mudaria o que outras ferramentas leem.
    $naRule = $Personal -or @($time | Where-Object { $_ -in 'AGENTS.md', 'CLAUDE.md' }).Count -gt 0
    if (-not $Personal -and $time.Count -eq 0) { return $null }
    return [pscustomobject]@{ ContractInRules = [bool]$naRule; Personal = [bool]$Personal; TeamFiles = [string[]]$time }
}

function Add-ScaffoldTeamFile {
    # Read-only. Nas rodadas seguintes, acrescenta aos arquivos do time os que passaram a ser dele: está no
    # disco e o manifest não o registra (o perfil novo ou o template novo trouxe um homônimo), ou, no modo
    # pessoal, um colega o versionou (-Tracked). Sem manifest não há como saber: devolve o que recebeu.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [Parameter(Mandatory)][AllowNull()][hashtable]$Manifest,
        [AllowNull()][pscustomobject]$Placement,
        [ValidateSet('full', 'mvp')][string]$ProfileName = 'full',
        [AllowEmptyCollection()][string[]]$RemovedRel = @(),
        [AllowEmptyCollection()][string[]]$Tracked = @()
    )
    if (-not $Manifest) { return $Placement }
    $ja = @(if ($Placement) { $Placement.TeamFiles })
    $novos = @(foreach ($item in $Map) {
            # O settings.json é mesclado, nunca deixado de lado.
            if ($item.Rel -eq '.claude\settings.json' -or $item.Rel -in $ja) { continue }
            if (-not (Test-Path -LiteralPath $item.Dst -PathType Leaf)) { continue }
            if ($Manifest.ContainsKey($item.Rel)) {
                if ($item.Rel -in $Tracked) { $item.Rel }
                continue
            }
            $nosso = Get-BytesSha256 -Bytes (Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $RemovedRel -ProfileName $ProfileName)
            if ((Get-FileSha256 -Path $item.Dst) -ne $nosso) { $item.Rel }
        })
    if ($novos.Count -eq 0) { return $Placement }
    return [pscustomobject]@{
        ContractInRules = [bool]($Placement -and $Placement.ContractInRules)
        Personal        = [bool]($Placement -and $Placement.Personal)
        TeamFiles       = [string[]]@($ja + $novos)
    }
}

function Get-ScaffoldPlacedMap {
    # O mapa do template com os desvios de New-ScaffoldPlacement. $Placement $null = o mapa como veio.
    # Arquivo do time só fica de fora enquanto existir: se ele o apagar, o nosso volta a valer.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [Parameter(Mandatory)][string]$DestRoot,
        [AllowNull()][pscustomobject]$Placement
    )
    if (-not $Placement) { return $Map }
    foreach ($item in $Map) {
        if ($Placement.ContractInRules -and $item.Rel -eq 'CLAUDE.md') { continue }
        $rel = $item.Rel
        if ($Placement.ContractInRules -and $rel -eq 'AGENTS.md') { $rel = $script:ContractRuleRel }
        elseif ($rel -in $Placement.TeamFiles -and $rel -notlike '*.json' -and (Test-Path -LiteralPath $item.Dst -PathType Leaf)) { continue }
        elseif ($Placement.Personal -and $rel -eq '.claude\settings.json') { $rel = '.claude\settings.local.json' }
        [pscustomobject]@{ Src = $item.Src; Dst = (Join-Path $DestRoot $rel); Rel = $rel; Personal = $Placement.Personal }
    }
}

function ConvertTo-ContractRule {
    # PURA. O AGENTS.md do template como rule: cabeçalho que dá precedência ao time e links a partir da pasta nova.
    param([Parameter(Mandatory)][string]$Text, [switch]$Personal)
    $corte = [regex]::Match($Text, '(?m)^## ')
    $corpo = if ($corte.Success) { $Text.Substring($corte.Index) } else { $Text }
    $cab = @(
        '# Native-SDD'
        ''
        'Contrato do Native-SDD neste projeto, que já tinha as próprias regras.'
        ''
        '> **As regras do projeto vencem.** Onde `CLAUDE.md`, `AGENTS.md`, o lint ou o costume do repositório disserem outra'
        '> coisa (idioma do commit, branch, testes, pasta de docs, formato do backlog), siga o projeto. Instrução nova do'
        '> projeto vai nos arquivos dele, não aqui.'
        if ($Personal) {
            '>'
            '> **Modo pessoal:** o que o Native-SDD cria fica fora do git (`.git/info/exclude`), porque o time não usa a'
            '> ferramenta. Não force com `git add -f` nem cite esses arquivos em commit, PR ou código.'
        }
        ''
    ) -join "`n"
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $corpo = [regex]::Replace($corpo, '\]\((?!https?:|#|mailto:|/)([^)\s]+)\)', {
            param($m)
            $alvo = $m.Groups[1].Value
            if ($alvo.StartsWith('.claude/')) { "](../$($alvo.Substring(8)))" } else { "](../../$alvo)" }
        })
    return ((($cab + "`n") -replace "`n", $nl) + $corpo)
}

function Join-ProjectJson {
    # PURA. Junta o settings.json do projeto com o nosso: os ganchos que NÓS entregamos são trocados pelos do
    # template, e o resto (permissão, gancho e escalar do time) fica. Sem nada do time, devolve o nosso.
    # Sem isto o -Update trocava o arquivo inteiro, porque o manifest guarda o hash do arquivo já mesclado.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$DiskJson,
        [Parameter(Mandatory)][string]$NewJson,
        [AllowEmptyCollection()][string[]]$OurHook = @(),
        [switch]$Always
    )
    if ([string]::IsNullOrWhiteSpace($DiskJson)) { return $NewJson }
    $novo = $NewJson | ConvertFrom-Json
    $nossos = @($OurHook) + @([regex]::Matches($NewJson, '\.claude/hooks/([\w.-]+)') | ForEach-Object { $_.Groups[1].Value }) |
        Where-Object { $_ } | Sort-Object -Unique
    $time = Remove-JsonHookEntry -Object ($DiskJson | ConvertFrom-Json) -MissingFileName @($nossos)
    $doTime = @($time.PSObject.Properties.Name | Where-Object { $_ -eq 'hooks' -or -not $novo.PSObject.Properties[$_] })
    if (-not $Always -and $doTime.Count -eq 0) { return $NewJson }
    # Prev vazio = "nada aqui foi entregue por nós": em escalar, vence o do projeto.
    $junto = Merge-JsonObject $time $novo ([pscustomobject]@{})
    if ($novo.PSObject.Properties['//']) { $junto.'//' = $novo.'//' }
    return ($junto | ConvertTo-Json -Depth 20)
}

function Add-GitExclude {
    # Acrescenta linhas ao .git/info/exclude (local do clone), sem repetir. Devolve quantas entraram.
    # --git-path resolve dentro de worktree.
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Line, [string]$Title)
    $exclude = git -C $Root rev-parse --git-path info/exclude 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $exclude) { return 0 }
    if (-not [System.IO.Path]::IsPathRooted($exclude)) { $exclude = Join-Path $Root $exclude }
    $atual = if (Test-Path -LiteralPath $exclude -PathType Leaf) { @(Get-Content -LiteralPath $exclude) } else { @() }
    $novas = @($Line | Where-Object { $_ -and $atual -notcontains $_ } | Select-Object -Unique)
    if ($novas.Count -eq 0) { return 0 }
    $dir = Split-Path -Parent $exclude
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $bloco = @(if ($Title -and $atual -notcontains $Title) { $Title }) + $novas
    # O `n inicial: o arquivo pode vir sem quebra no fim, e a 1ª linha colaria na última.
    Add-Content -LiteralPath $exclude -Value ("`n" + ($bloco -join "`n"))
    return $novas.Count
}

function Get-PersonalExcludeLine {
    # Read-only, chamada ANTES da cópia. O que o modo pessoal tira do git: a pasta que ainda não existe sai
    # inteira (o que o fluxo criar lá depois também fica fora); numa pasta do time, só os nossos arquivos.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map, [Parameter(Mandatory)][string]$DestRoot)
    $linhas = @(foreach ($item in $Map) {
            $partes = @($item.Rel -split '\\')
            $linha = '/' + ($partes -join '/')
            # docs/ é do projeto: o que ele escrever lá precisa aparecer no git.
            if ($partes[0] -ne 'docs') {
                for ($i = 1; $i -lt $partes.Count; $i++) {
                    $pasta = $partes[0..($i - 1)] -join '/'
                    if (-not (Test-Path -LiteralPath (Join-Path $DestRoot $pasta) -PathType Container)) { $linha = "/$pasta/"; break }
                }
            }
            $linha
        })
    $extras = @(
        if ($linhas -notcontains '/.claude/') { '/.claude/.scaffold-version', '/.claude/.scaffold-manifest', '/.claude/.cache/' }
        '/docs/combinados.md', '*.bak-*'
    )
    return @($linhas + $extras | Select-Object -Unique)
}

function Get-ScaffoldUpgradePlan {
    # Classifica CADA arquivo do template para o destino. Read-only, determinístico (ordena por Rel).
    # -Manifest $null = projeto legado (sem baseline) -> tudo que difere cai em 'desconhecido'.
    # Devolve { Rel; Class; Action; Src; Dst; BaselineHash; TemplateHash } — Action: 'apply' (escreve),
    # 'skip' (nada), 'hold' (humano), 'delete' (saiu do template e está intacto).
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$DestRoot,
        [AllowNull()][hashtable]$Manifest,
        # O template é comparado COMO O PERFIL O ENTREGA, como o manifest o registrou.
        # '$ScaffoldProfile' (Alias 'Profile'): $PROFILE é variável automática.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full',
        [AllowNull()][pscustomobject]$Placement
    )

    $map = @(Get-BaselineMap -SourceRoot $SourceRoot -DestRoot $DestRoot)
    $foraDoPerfil = @($map | Where-Object { -not (Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile) } |
            ForEach-Object { $_.Rel })
    $map = @(Get-ScaffoldPlacedMap -Map $map -DestRoot $DestRoot -Placement $Placement)
    $doTime = @(if ($Placement) { $Placement.TeamFiles })
    $nossosHooks = @(if ($Manifest) { Get-ManifestHookName -Manifest $Manifest })
    $gerados = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@(Get-ScaffoldGeneratedFile), [System.StringComparer]::OrdinalIgnoreCase)
    $retirados = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@(Get-ScaffoldRetiredGeneratedFile), [System.StringComparer]::OrdinalIgnoreCase)

    # UNIÃO template ∪ manifest: o que o template REMOVEU só aparece no baseline; iterar apenas a fonte
    # tornaria a remoção invisível.
    $doTemplate = @{}
    foreach ($item in $map) { $doTemplate[$item.Rel] = $true }
    $sumidos = @()
    if ($Manifest) {
        $sumidos = @($Manifest.Keys | Where-Object { -not $doTemplate.ContainsKey($_) -and $_ -notin $doTime } | ForEach-Object {
            [pscustomobject]@{
                Rel = $_
                Src = $null                                   # não existe mais no template
                Dst = (Join-Path $DestRoot $_)
            }
        })
    }

    $plan = foreach ($item in ($map + $sumidos)) {
        $baseline = if ($Manifest -and $Manifest.ContainsKey($item.Rel)) { $Manifest[$item.Rel] } else { $null }
        # Src é $null para o que saiu do template, e o binding [string] Mandatory lança antes da função rodar:
        # o guarda tem de ser aqui.
        $tplHash = $null
        $diskHash = Get-FileSha256 -Path $item.Dst
        if ($item.Src) {
            [byte[]]$entregue = Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $foraDoPerfil -ProfileName $ScaffoldProfile
            if ($item.Rel -like '*.json' -and $diskHash -and $diskHash -eq $baseline) {
                # O mesmo que a escrita fará: nosso gancho novo, o resto do projeto de pé.
                $utf8 = [System.Text.UTF8Encoding]::new($false)
                $entregue = $utf8.GetBytes((Join-ProjectJson -DiskJson (Get-Content -LiteralPath $item.Dst -Raw) -NewJson $utf8.GetString($entregue) -OurHook $nossosHooks -Always:($item.Rel -in $doTime)))
            }
            $tplHash = Get-BytesSha256 -Bytes $entregue
        }

        # Manifest antigo guarda o hash BRUTO: se bate com o bruto do disco, o arquivo ESTÁ intacto.
        if ($baseline -and $diskHash -ne $baseline -and (Get-FileSha256 -Path $item.Dst -Raw) -eq $baseline) {
            $diskHash = $baseline
        }

        $class    = Get-ScaffoldFileClass -BaselineHash $baseline `
                                          -DiskHash $diskHash `
                                          -TemplateHash $tplHash

        # DERIVADO que já existe no projeto: o resync manda nele. Se ainda não existe, 'novo' vale e ele é
        # entregue, senão o dia 0 ficaria sem mapa.
        if ($gerados.Contains($item.Rel) -and $class -notin @('novo', 'ausente')) { $class = 'gerado' }

        # DERIVADO RETIRADO: divergir do baseline é assinatura do gerador, não do usuário.
        if ($retirados.Contains($item.Rel) -and $class -eq 'orfao') { $class = 'removido' }

        $action = switch ($class) {
            'gerado'       { 'skip' }    # nunca sobrescreve, nunca pede atenção: o /sync-context cuida
            'novo'         { 'apply' }
            'intacto'      { 'apply' }
            'em-dia'       { 'skip' }
            'removido'     { 'delete' }  # nós entregamos, o template retirou, o usuário não mexeu
            'local'        { 'skip' }    # nunca foi nosso — é do usuário
            'ausente'      { 'skip' }    # já não existe em lugar nenhum
            'conflito'     { 'hold' }
            'customizado'  { 'hold' }    # você editou e o template não mudou: nada a reaplicar
            'dispensado'   { 'skip' }    # você apagou e nós sabemos que era nosso: não recriamos
            'orfao'        { 'hold' }    # o template retirou, mas o usuário editou -> humano decide
            'desconhecido' { 'hold' }
            default        { 'hold' }   # classe nova sem action = fail-safe, não escreve
        }
        [pscustomobject]@{
            Rel = $item.Rel; Class = $class; Action = $action
            Src = $item.Src; Dst = $item.Dst; BaselineHash = $baseline; TemplateHash = $tplHash
        }
    }
    return @($plan | Sort-Object Rel)
}

function Get-GitBlobSha256 {
    # Hash (como Get-FileSha256) de um arquivo num commit do clone; $null se o commit ou o arquivo não existe
    # lá. Lê o stdout em BYTES: o pipeline do PowerShell decodificaria o texto e mudaria o hash.
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$Commit, [Parameter(Mandatory)][string]$RelPath)
    $psi = [System.Diagnostics.ProcessStartInfo]::new('git', "-C `"$($RepoRoot -replace '\\', '/')`" show `"${Commit}:$RelPath`"")
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    try {
        $p  = [System.Diagnostics.Process]::Start($psi)
        $err = $p.StandardError.ReadToEndAsync()
        $ms = [System.IO.MemoryStream]::new()
        $p.StandardOutput.BaseStream.CopyTo($ms)
        $p.WaitForExit(); $null = $err.Result
        if ($p.ExitCode -ne 0) { return $null }
        return (Get-BytesSha256 -Bytes $ms.ToArray())
    }
    catch { return $null }
}

function Get-ScaffoldDiffCommand {
    # O comando que mostra o que o template mudou num arquivo em conflito, pronto para colar.
    #
    # 1ª escolha: `git diff <antigo> <novo>` no clone do framework (só a mudança do template), válido apenas se
    # o arquivo no commit antigo é MESMO o entregue (hash = baseline): o commit avança a cada -Update e o
    # baseline de um preservado pode ficar para trás.
    # 2ª: `git diff --no-index` entre o seu arquivo e o do template: mistura a sua edição e nunca omite nada.
    param(
        [Parameter(Mandatory)][object]$Item,
        [Parameter(Mandatory)][string]$RepoRoot,
        [string]$OldCommit = 'unknown',
        [string]$NewCommit = 'unknown'
    )
    $repo = ($RepoRoot -replace '\\', '/').TrimEnd('/')
    $src  = $Item.Src -replace '\\', '/'
    if ($src.StartsWith("$repo/", [System.StringComparison]::OrdinalIgnoreCase) -and $OldCommit -ne $NewCommit -and
        $OldCommit -match '^[0-9a-f]{4,40}$' -and $NewCommit -match '^[0-9a-f]{4,40}$') {
        $rel = $src.Substring($repo.Length + 1)
        if ($Item.BaselineHash -and (Get-GitBlobSha256 -RepoRoot $repo -Commit $OldCommit -RelPath $rel) -eq $Item.BaselineHash) {
            return "git -C `"$repo`" diff $OldCommit $NewCommit -- `"$rel`""
        }
    }
    return "git diff --no-index -- `"$($Item.Dst -replace '\\', '/')`" `"$src`""
}

# --- Marcador de versão instalada (~/.claude/.native-sdd-version) --------
# Idempotência versionada do instalador: marca a versão instalada NESTA MÁQUINA. Não confundir com o
# .claude/.scaffold-version, que marca o PROJETO.
function Get-NativeSddVersionMarkerContent {
    # Pura: recebe a versão e o stamp já resolvidos (sem tocar disco/relógio).
    param(
        [Parameter(Mandatory)][string]$Version,
        [string]$Stamp,
        [switch]$ClisSkipped
    )
    if (-not $Stamp) {
        $Stamp = (Get-Date).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    @(
        '# Native-SDD install marker — gerado por onboarding/install.ps1 (ou install.sh)'
        '# Identifica a versão instalada nesta máquina (idempotência do instalador).'
        "installed_version: $Version"
        "installed_at: $Stamp"
        if ($ClisSkipped) { 'clis: skipped' }
    ) -join "`r`n"
}

function Read-NativeSddVersionMarker {
    # Lê o marcador de <Path>/.native-sdd-version. Pura/read-only. Retorna $null se o arquivo
    # estiver ausente ou sem installed_version (marcador inexistente/corrompido — tratado como
    # "sem versão instalada", nunca como erro).
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.native-sdd-version'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }

    $version = $null; $installedAt = $null; $clisSkipped = $false
    foreach ($line in (Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*installed_version\s*:\s*(.+?)\s*$') { $version = $Matches[1].Trim() }
        elseif ($line -match '^\s*installed_at\s*:\s*(.+?)\s*$')  { $installedAt = $Matches[1].Trim() }
        elseif ($line -match '^\s*clis\s*:\s*skipped\s*$')        { $clisSkipped = $true }
    }
    if (-not $version) { return $null }

    return [pscustomobject]@{
        InstalledVersion = $version
        InstalledAt      = $installedAt
        ClisSkipped      = $clisSkipped
    }
}

function Test-NativeSddUpToDate {
    # Gate puro: decide se a instalação pode ser pulada. -Force sempre força "não está em dia"
    # (nunca pula). Versão ausente de qualquer lado (1ª instalação, ou VERSION sumiu do
    # checkout) também força "não está em dia" — o caminho seguro é reinstalar, não travar.
    param(
        [string]$InstalledVersion,
        [string]$CurrentVersion,
        [switch]$Force
    )
    if ($Force) { return $false }
    if ([string]::IsNullOrWhiteSpace($InstalledVersion)) { return $false }
    if ([string]::IsNullOrWhiteSpace($CurrentVersion))   { return $false }
    return $InstalledVersion -eq $CurrentVersion
}

function Write-NativeSddVersionMarker {
    # Grava/atualiza o marcador ao fim de uma instalação real. Nunca chamada em -Check/-DryRun
    # (decisão fica no chamador, igual aos outros passos Install-*). Falha ao escrever vira WARN,
    # nunca FAIL — o resto da instalação já rodou.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Version,
        [hashtable]$Summary,
        [switch]$ClisSkipped
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    $file = Join-Path $Path '.native-sdd-version'
    try {
        Set-Content -LiteralPath $file -Value (Get-NativeSddVersionMarkerContent -Version $Version -ClisSkipped:$ClisSkipped) -NoNewline
        Write-Step OK "marcador de versão atualizado (v$Version)"
    }
    catch {
        Write-Step WARN "não foi possível gravar o marcador de versão: $($_.Exception.Message)"
        if ($Summary) { $Summary.Warn++ }
    }
}

# --- Manifest: formato compartilhado (scaffold + baseline) ----------------
# Mesmo formato `<sha256>  <rel>` nos dois manifests (.scaffold-manifest e .native-sdd-manifest): o
# parse/serialize mora aqui; localização e política ficam em cada domínio.

function ConvertFrom-ManifestText {
    # Texto do manifest -> hashtable Rel -> Hash (maiúsculo). Pura.
    # Linhas de comentário (#) e lixo são ignorados: manifest corrompido degrada para "menos entradas", nunca
    # para exceção. "Ausente" é $null e quem decide é o chamador.
    param([AllowNull()][string[]]$Lines)
    $map = @{}
    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        if ($line -match '^\s*#') { continue }
        if ($line -match '^\s*([0-9A-Fa-f]{64})\s\s?(.+?)\s*$') { $map[$Matches[2]] = $Matches[1].ToUpperInvariant() }
    }
    return $map
}

function ConvertTo-CanonicalRelMap {
    # Chaves Rel -> forma canônica com '\' (a de Get-BaselineMap, em todo SO). Pura.
    # Mora nos LEITORES de arquivo, não no parser. Manifest antigo do Linux tem chave com '/': sem
    # normalizar, o plano de retirada marcaria o baseline inteiro como retirado.
    param([AllowNull()][hashtable]$Map)
    if ($null -eq $Map) { return $null }
    $out = @{}
    foreach ($k in $Map.Keys) { $out[([string]$k -replace '/', '\')] = $Map[$k] }
    return $out
}

function ConvertTo-ManifestText {
    # hashtable Rel -> Hash (+ cabeçalho) -> texto determinístico, ordenado por Rel. Pura.
    # Newline final: sem ela um append cola a linha nova na última e corrompe as duas.
    param(
        [Parameter(Mandatory)][AllowNull()][hashtable]$Entries,
        [string[]]$Header = @()
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($h in @($Header)) { $lines.Add($h) }
    if ($Entries) {
        foreach ($rel in ($Entries.Keys | Sort-Object)) { $lines.Add("$($Entries[$rel])  $rel") }
    }
    return (($lines -join "`r`n") + "`r`n")
}

# --- Manifest do baseline (~/.claude/.native-sdd-manifest) ----------------
# Get-BaselineMap itera só o source; o manifest diz o que NÓS entregamos, e só isso é nosso para apagar.

function Read-BaselineManifest {
    # Lê <Path>/.native-sdd-manifest -> hashtable Rel -> Hash.
    # Devolve $null (NÃO @{}) se o arquivo não existir ou for ilegível: "não tenho manifest" obriga 0
    # deleções; "manifest vazio" diz que não entregamos nada.
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.native-sdd-manifest'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    try { $lines = Get-Content -LiteralPath $file -ErrorAction Stop }
    catch { return $null }   # ilegível == ausente. Fail-safe explícito, não catch genérico.
    return (ConvertTo-CanonicalRelMap -Map (ConvertFrom-ManifestText -Lines $lines))
}

function Get-MissingBaselineFile {
    # PURA (só lê o disco). Caminhos do manifest que NÃO estão mais lá. Devolve @() quando não há
    # manifest — "não sei o que entreguei" nunca pode virar "sumiu tudo".
    #
    # Necessário porque a idempotência é VERSIONADA, não por conteúdo: com o marcador batendo as etapas são
    # puladas, e um guard apagado seguiria ausente com o instalador dizendo "já atualizado".
    param([Parameter(Mandatory)][string]$Path)

    $manifest = Read-BaselineManifest -Path $Path
    if (-not $manifest) { return @() }
    return @($manifest.Keys | Where-Object {
            -not (Test-Path -LiteralPath (Join-Path $Path $_) -PathType Leaf)
        } | Sort-Object)
}

function Get-BaselineManifestContent {
    # Map (o que ESTA execução entregou) -> texto do manifest. Hasheia o DESTINO, não a fonte.
    #
    # O DESTINO, porque o .json passa por merge: hashear a fonte o marcaria como divergente para sempre.
    # Retirados/órfãos não estão no Map, então saem do manifest.
    # -Skip: arquivos NÃO escritos (preservados). O manifest mantém a entrada anterior (-Previous) ou OMITE,
    # jamais fotografa o disco, senão a rodada seguinte sobrescreveria a customização.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [AllowNull()][hashtable]$Previous,
        [string[]]$Skip = @()
    )

    # 5.1-SAFE: construir vazio e popular no laço (ver Get-ScaffoldManifestContent).
    $skipSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($Skip)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$skipSet.Add([string]$s) }
    }

    $entries = @{}
    foreach ($item in @($Map)) {
        if ($skipSet.Contains($item.Rel)) {
            # Preservado: baseline antigo, se havia; sem ele fica FORA do manifest e segue 'desconhecido'.
            if ($Previous -and $Previous.ContainsKey($item.Rel)) { $entries[$item.Rel] = $Previous[$item.Rel] }
            continue
        }
        $hash = Get-FileSha256 -Path $item.Dst
        if ($hash) { $entries[$item.Rel] = $hash }
    }
    return (ConvertTo-ManifestText -Entries $entries -Header @(
        '# Native-SDD baseline manifest — gerado por onboarding/install.ps1 (ou install.sh)',
        '# SHA-256 de cada arquivo do baseline COMO ENTREGUE em ~/.claude. Não edite: é o que o',
        '# instalador usa para saber o que é dele (e portanto pode retirar quando o framework retira).'
    ))
}

function Write-BaselineManifest {
    # Grava o manifest. Falha de escrita vira WARN, nunca FAIL — o resto da instalação já rodou.
    # NUNCA chamada em -Check/-DryRun: a decisão fica no chamador, igual ao Write-NativeSddVersionMarker.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        [hashtable]$Summary
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    $file = Join-Path $Path '.native-sdd-manifest'
    try {
        Set-Content -LiteralPath $file -Value $Content -NoNewline
        Write-Step OK 'manifest do baseline atualizado'
    }
    catch {
        Write-Step WARN "não foi possível gravar o manifest do baseline: $($_.Exception.Message)"
        if ($Summary) { $Summary.Warn++ }
    }
}

function Get-BaselineFileClass {
    # PURA: toda a decisão de "posso apagar isto do ~/.claude?" mora aqui.
    #
    # BaselineHash = o que entregamos (manifest; $null se nunca entregamos este arquivo)
    # DiskHash     = o que está lá agora ($null se não existe no disco)
    # InSource     = o template AINDA entrega este arquivo?
    param(
        [AllowNull()][string]$BaselineHash,
        [AllowNull()][string]$DiskHash,
        [bool]$InSource
    )
    # Ainda entregamos -> o fluxo normal (Install-BaselineItem) cuida. Não é assunto da retirada.
    if ($InSource) { return 'entregue' }

    if (-not $DiskHash)     { return 'ausente' }   # não existe em lugar nenhum: nada a fazer
    if (-not $BaselineHash) { return 'local' }     # nunca foi nosso -> é do usuário. NÃO TOCAR.
    # Entregamos, o framework retirou, o usuário não mexeu -> podemos retirar com segurança.
    if ($DiskHash -eq $BaselineHash) { return 'removido' }
    # Entregamos, o framework retirou, MAS o usuário editou. Apagar aqui é apagar trabalho:
    # preserva e reporta (mesma disciplina do 'orfao' do scaffold).
    return 'orfao'
}

function Get-BaselineRetirementPlan {
    # source ∪ manifest -> plano de retirada. Read-only (só hasheia o disco).
    #
    # FAIL-SAFE: manifest $null => plano VAZIO: sem baseline não dá para distinguir "nosso" de "do usuário".
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [AllowNull()][hashtable]$Manifest,
        [Parameter(Mandatory)][string]$DestRoot
    )
    if ($null -eq $Manifest) { return @() }

    $inSource = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in @($Map)) {
        if (-not [string]::IsNullOrWhiteSpace($item.Rel)) { [void]$inSource.Add([string]$item.Rel) }
    }

    $plan = [System.Collections.Generic.List[object]]::new()
    foreach ($rel in ($Manifest.Keys | Sort-Object)) {
        if ($inSource.Contains($rel)) { continue }   # ainda entregue: fora do plano de retirada

        $dst      = Join-Path $DestRoot $rel
        $diskHash = Get-FileSha256 -Path $dst
        $class    = Get-BaselineFileClass -BaselineHash $Manifest[$rel] -DiskHash $diskHash -InSource $false

        # .json NUNCA é deletável: passa por merge (cairia em 'orfao' eterno) e apagar o settings.json levaria
        # a config do usuário. A retirada de ENTRADA se resolve no merge 3-way (.native-sdd-json-baseline).
        $isJson = ([System.IO.Path]::GetExtension($rel)) -ieq '.json'

        $action = if ($isJson) { 'skip' }
                  else {
                      switch ($class) {
                          'removido' { 'delete' }
                          'orfao'    { 'hold' }    # o usuário editou -> humano decide
                          'local'    { 'skip' }    # nunca foi nosso
                          default    { 'skip' }    # 'ausente': já não existe
                      }
                  }

        $plan.Add([pscustomobject]@{ Rel = $rel; Dst = $dst; Class = $class; Action = $action })
    }
    return $plan.ToArray()
}

function Invoke-BaselineRetirement {
    # Executa o plano. Backup SEMPRE antes de apagar; sem backup, não apaga.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan,
        [Parameter(Mandatory)][hashtable]$Summary,
        [switch]$Check,
        [switch]$DryRun
    )
    foreach ($entry in @($Plan)) {
        switch ($entry.Action) {
            'delete' {
                if ($Check -or $DryRun) {
                    Write-Step INFO "baseline: retiraria $($entry.Rel) (o framework não entrega mais)"
                    continue
                }
                $bak = $null
                try { $bak = Backup-File -Path $entry.Dst }
                catch {
                    Write-Step FAIL "baseline: backup de $($entry.Rel) falhou — NÃO retirado: $($_.Exception.Message)"
                    $Summary.Failed++
                    continue
                }
                if (-not $bak) {
                    # Sumiu entre o plano e a execução. Não é erro: o fim desejado já é o atual.
                    Write-Step SKIP "baseline: $($entry.Rel) já não existe"
                    continue
                }
                try {
                    Remove-Item -LiteralPath $entry.Dst -Force -ErrorAction Stop
                    Write-Step OK "baseline: retirado $($entry.Rel) (backup: $(Split-Path -Leaf $bak))"
                    $Summary.Retired++
                }
                catch {
                    Write-Step WARN "baseline: não foi possível retirar $($entry.Rel): $($_.Exception.Message)"
                    $Summary.Warn++
                }
            }
            'hold' {
                # Retirada silenciosa é indistinguível de perda de dados: este WARN é o mecanismo.
                Write-Step WARN "baseline: $($entry.Rel) foi retirado do framework, mas você editou — preservado"
                $Summary.Orphaned++
            }
            default { }   # 'skip': nada a fazer, e nada a relatar
        }
    }
}

function Get-ForeignGitHook {
    # Os ganchos de git que o projeto JÁ usa e que parariam se o core.hooksPath virasse .githooks (o git lê
    # uma pasta só): hooksPath de outro dono, gancho solto em .git/hooks ou config de gerenciador ainda não
    # instalado. Devolve $null quando não há o que preservar; senão { Source; Edit; HasScan; OnlyLfs }.
    param([Parameter(Mandatory)][string]$Root)

    $configs = @('lefthook.yml', 'lefthook.yaml', '.lefthook.yml', '.lefthook.yaml', '.pre-commit-config.yaml') |
        Where-Object { Test-Path -LiteralPath (Join-Path $Root $_) -PathType Leaf }
    $husky = Test-Path -LiteralPath (Join-Path $Root '.husky') -PathType Container

    # Sem --local: um hooksPath global também deixaria de valer.
    $path = "$(git -C $Root config --get core.hooksPath 2>$null)".Trim()
    $names = @(); $dir = ''
    if (-not $path) {
        $common = "$(git -C $Root rev-parse --git-common-dir 2>$null)".Trim()
        if ($common) {
            if (-not [System.IO.Path]::IsPathRooted($common)) { $common = Join-Path $Root $common }
            $dir = Join-Path $common 'hooks'
            if (Test-Path -LiteralPath $dir -PathType Container) {
                # Gancho de git não tem extensão: fora os .sample e os .old que as ferramentas deixam.
                $names = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name -match '^[a-z0-9-]+$' } | ForEach-Object { $_.Name })
            }
        }
    }
    if (-not $path -and $names.Count -eq 0 -and -not $husky -and @($configs).Count -eq 0) { return $null }

    $source = if ($path) { "core.hooksPath = $path" }
              elseif ($names.Count -gt 0) { ".git/hooks ($($names -join ', '))" }
              elseif ($husky) { '.husky/' }
              else { @($configs)[0] }
    # O arquivo que a pessoa edita, não o que a ferramenta gera.
    $edit = if ($husky) { '.husky/pre-commit' }
            elseif (@($configs).Count -gt 0) { @($configs)[0] }
            elseif ($path) { "$($path.TrimEnd('/', '\'))/pre-commit" }
            else { '.git/hooks/pre-commit' }

    $file = if ($edit -eq '.git/hooks/pre-commit') { Join-Path $dir 'pre-commit' }
            elseif ([System.IO.Path]::IsPathRooted($edit)) { $edit }
            else { Join-Path $Root $edit }
    $hasScan = (Test-Path -LiteralPath $file -PathType Leaf) -and
        [bool](Select-String -LiteralPath $file -Pattern '^[^#]*\.githooks/(?:pre-commit|secret-scan)' -Quiet)

    $onlyLfs = $names.Count -gt 0 -and $edit -eq '.git/hooks/pre-commit' -and
        @($names | Where-Object { -not (Select-String -LiteralPath (Join-Path $dir $_) -Pattern 'git lfs' -SimpleMatch -Quiet) }).Count -eq 0
    return [pscustomobject]@{ Source = $source; Edit = $edit; HasScan = $hasScan; OnlyLfs = $onlyLfs }
}

function Get-PlannedStepCount {
    # Lido com Get-Variable: sob StrictMode, um escopo que definiu o Write-Step sem passar pela
    # inicialização acima não pode quebrar o resumo.
    $v = Get-Variable -Name PlannedSteps -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($null -eq $v) { return 0 }
    return [int]$v
}

function Write-Summary {
    param(
        [Parameter(Mandatory)][hashtable]$Summary,
        [TimeSpan]$Elapsed
    )
    Write-Host ''
    Write-Host '──────────── SUMMARY ────────────'
    # No -DryRun nada é instalado; sem esta linha o resumo diria "Instalado 0" logo abaixo de dezenas
    # de [DRY]. Só aparece quando há o que planejar.
    $planned = Get-PlannedStepCount
    if ($planned -gt 0) {
        Write-Host ("  Planejado : {0}" -f $planned)
    }
    Write-Host ("  Instalado : {0}" -f $Summary.Installed)
    Write-Host ("  Pulado    : {0}" -f $Summary.Skipped)
    Write-Host ("  Backup    : {0}" -f $Summary.Backup)
    # Só aparecem quando != 0: retirada é rara, e uma linha "Retirado: 0" em toda instalação
    # treinaria o olho a ignorá-la justamente na rodada em que ela importa.
    if ($Summary.ContainsKey('Retired') -and $Summary.Retired -gt 0) {
        Write-Host ("  Retirado  : {0}" -f $Summary.Retired)
    }
    if ($Summary.ContainsKey('Orphaned') -and $Summary.Orphaned -gt 0) {
        Write-Host ("  Órfãos    : {0}" -f $Summary.Orphaned) -ForegroundColor Yellow
    }
    if ($Summary.Warn -gt 0) {
        Write-Host ("  Avisos    : {0}" -f $Summary.Warn) -ForegroundColor Yellow
    }
    Write-Host ("  Falhou    : {0}" -f $Summary.Failed)
    if ($Summary.Failed -gt 0) {
        Write-Host ("  Falhas    : {0}" -f ($Summary.Failures -join ', ')) -ForegroundColor Red
    }
    if ($PSBoundParameters.ContainsKey('Elapsed')) {
        Write-Host ("  Tempo     : {0}" -f (Format-Duration $Elapsed))
    }
    Write-Host '─────────────────────────────────'
}
