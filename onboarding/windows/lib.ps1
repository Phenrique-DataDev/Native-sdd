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
# Toda ação simulada (-DryRun) passa pelo Write-Step DRY, então é aqui que ela se conta — fonte única
# para os ~15 pontos de emissão, inclusive os que rodam antes de existir o $summary (o `mkdir` do
# new-project). O Write-Summary exibe como "Planejado". SUMMARY_ZERADO_EM_CHECK_E_DRYRUN.
$script:PlannedSteps = 0

# O Rel dos itens é chave de comparação e guarda `\` (baseline, manifest, retirada). Na TELA, fora do
# Windows, um `hooks\secret-guard.ps1` não se cola no terminal. Troca só a `\` entre dois caracteres
# de caminho — a chave não muda, só o que se mostra. CAMINHO_WINDOWS_NA_SAIDA_POSIX.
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
    # Get-Command, mas só imprime "Python was not found" e sai 9009. Sem isto o A1 dava "já instalado".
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
# POR QUE (medido em 2026-11-02): o Claude Code descarta a janela de rate limit cujo `resets_at` já
# passou pelo relógio LOCAL. Com a máquina 10800 s adiantada, a janela de 5h sumia da statusline
# embora o servidor a enviasse, e nada apontava a causa.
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
    try {
        $response = Invoke-WebRequest -Uri $Uri -Method Head -TimeoutSec 5 -SkipHttpErrorCheck -ErrorAction Stop
        return [string]($response.Headers['Date'] | Select-Object -First 1)
    }
    catch { return $null }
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
# POR QUE (verificado em uso real, 2026-07-16): o new-project.ps1 NÃO roda no 5.1. Duas causas
# independentes, e a segunda só apareceu depois de corrigir a primeira:
#   1. o arquivo não tinha BOM UTF-8 -> o 5.1 lê .ps1 sem BOM como ANSI, os acentos viram lixo e o
#      PARSER morre. Nenhuma linha executa — por isso o BOM é pré-requisito até para este guard.
#   2. `[string[]]@($null)` devolve $null no 5.1 (array no 7) -> o manifest não gravava.
# Consertar (2) fez a CRIAÇÃO passar no 5.1, mas o -Update nunca foi exercitado lá e não há CI em
# 5.1: prometer compatibilidade total seria "regra sem mecanismo" — apodrece na primeira mudança que
# ninguém testar. Então a decisão é honesta: o 5.1 é uma PORTA DE ENTRADA (o usuário digitou nsp num
# terminal 5.1), não um runtime suportado. Detecta, relança em pwsh e segue.
function Get-RelaunchArgList {
    # PURA. Traduz o $PSBoundParameters do script em uma lista de args para `pwsh -File <script>`.
    # Switches viram '-Nome' (só quando presentes); o resto vira '-Nome' + valor. O valor NÃO é
    # aspeado aqui de propósito: `& pwsh -File x @args` passa cada elemento do array como um argumento
    # próprio, sem passar por parsing de linha de comando — aspear viraria parte do valor (um caminho
    # com espaço quebraria). Ordenado por nome para a saída ser determinística/testável.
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
# POR QUE EXISTE: o espelho copia o DISCO (Get-ChildItem), não exporta o git. O .gitignore impede o
# COMMIT, não a CÓPIA — então cache de plugin, venv e afins vazam para TODO projeto novo e o
# -Update os entrega aos existentes como arquivo "novo". Mordeu 2x com o mesmo arquivo: 2026-07-13
# (v0.8.23, 4 diretórios, 1 chegou a ser commitado) e 2026-08-04.
#
# LIMITAÇÃO DECLARADA (direção (b) do BASELINE_COPIA_NAO_VERSIONADO, escolhida em 2026-08-04): esta
# lista é gato-e-rato — cobre o que já mordeu, não o próximo plugin. A rede que pega o desconhecido
# continua sendo onboarding/tests/scaffold-higiene.Tests.ps1, que compara o disco com `git ls-files`
# e NÃO deve ser afrouxado. Item novo aqui = acrescente à lista E confira por que o teste não bastou.
$script:BaselineJunkPattern = @(
    '.impeccable/hook.cache.json'   # cache de sessão do plugin impeccable (o que mordeu 2x)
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
    # -Force é obrigatório: no Linux/macOS o PowerShell trata nome começado por '.' como OCULTO, e sem
    # ele o espelho pulava `.claude/`, `.githooks/`, `.gitignore`… — o `nsp` gerava projeto sem
    # `.claude/` e o manifest saía com 6 entradas (medido no runner macos-15, 2026-09-10). No Windows
    # nome com ponto não é oculto, por isso nunca apareceu. O lixo continua filtrado abaixo.
    Get-ChildItem -LiteralPath $root -Recurse -File -Force |
        Where-Object { $_.Name -ne 'README.md' } |
        Where-Object { -not (Test-IsBaselineJunk -RelPath $_.FullName.Substring($root.Length)) } |
        ForEach-Object {
            $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/')
            [pscustomobject]@{
                Src = $_.FullName
                Dst = (Join-Path $DestRoot $rel)
                # Rel é CHAVE (manifest, listas de gerados/retirados, -Skip), não caminho: forma
                # canônica com '\' em todo SO. No Unix o FullName vem com '/', e as constantes de
                # Get-ScaffoldGeneratedFile nunca casavam — o -Update tratava AGENT_MAP/graph.json
                # como conflito (runner macos-15, 2026-09-10). Caminho de verdade é o Dst, e o
                # Join-Path já normaliza '\' para '/' fora do Windows.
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

# --- Merge profundo de JSON, 3-way (DESIGN_MERGE_ARRAYS.md) --------------
# Overlay vence escalares; objetos recursam; ARRAYS preservam o que o usuário adicionou/editou.
# O 3º braço (Prev = overlay COMO ENTREGUE na rodada anterior) é o que distingue "o usuário
# adicionou" (fica) de "o template retirou" (sai) — sem ele, substituir arrays apagava hook custom
# do usuário a cada instalação (e foi o que apagou 855 linhas do graph.json no IAIMG, v0.8.20).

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
    # Decide entrada a entrada (tabela do DESIGN): overlay entra inteiro; do base fica o que o
    # usuário adicionou (fora do Prev e do overlay) ou editou (a versão dele difere do entregue).
    # Prev $null (máquina legada / scaffold) -> preservar tudo que não é do overlay: perder config
    # do usuário é o dano pior (mesma direção do 'desconhecido -> preserva' do scaffold-upgrade).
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
    # Objetos recursam; arrays vão ao Merge-JsonArray. Escalar (e tipo trocado) com proveniência
    # (Prev objeto): o overlay só grava se a chave falta no destino ou ainda tem o valor que nós
    # entregamos — editado pelo usuário, ou nunca entregue (chave fora do Prev), fica o dele. Antes
    # o overlay vencia sempre, e cada install devolvia defaultMode/enableWorkflows/statusLine ao
    # template (INSTALL_REIMPOE_ESCALARES_DO_SETTINGS_DO_USUARIO). Sem proveniência (Prev $null:
    # chamada com 2 argumentos, scaffold, máquina legada) fica a regra de sempre: overlay vence.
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
    # {{HOME}} → caminho absoluto do perfil, com '\' escapado p/ embutir em JSON.
    # -HomePath default = Get-UserHome (multiplataforma). ERA `$env:USERPROFILE`, que só existe no
    # Windows: em Linux/macOS o default virava STRING VAZIA e {{HOME}} expandia p/ nada. Não chegou
    # a quebrar porque apply.ps1 sempre passa -HomePath explícito — era armadilha latente, esperando
    # o primeiro chamador que confiasse no default. Trocado na varredura de 2026-07-19, junto com o
    # mesmo defeito (esse sim vivo) em Get-HerdrHostArch.
    #
    # {{SDD_WORKFLOW_HOME}} → raiz do clone do framework (SDD_WORKFLOW_HOME_SO_EM_SHELL_INTERATIVO):
    # o `env` do ~/.claude/settings.json leva a var ao Bash tool e aos hooks mesmo quando o Claude
    # Code não nasce de um shell interativo — o $PROFILE/rc só a entregava nesse caso.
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
# A dispatch-line portável (J4) `sh -c '… pwsh -File "$1" … bash "$2" …' _ "<ps1>" "<sh>"`
# depende de `sh` no PATH do Windows — que a instalação padrão do Git NÃO garante (só `usr\bin`
# tem o sh.exe, e ele costuma ficar fora do PATH). Como o onboarding roda no Windows e SEMPRE
# deixa `pwsh` instalado, aqui reescrevemos o command para a forma NATIVA `pwsh -File "<ps1>"`
# (zero dependência de `sh`, zero regressão). A dispatch-line fica no template só p/ quem consome
# sem passar por este instalador (ex.: sandbox Linux sem pwsh). Pura/testável.
#
# SÓ a dispatch-line SIMPLES é reescrita (corpo exato do Get-HookDispatchCommand sem gate). Linha
# com gate POSIX fica `sh -c`: reescrevê-la apagaria o gate, que existe para NÃO subir o pwsh. Até
# 2026-10-05 isso valia por acaso (a forma `-SkipIf` termina num 3º argumento); o gate `-GateCase`
# do bash-guards termina no `.sh` e seria reescrito. E o `sh` fora do PATH não impede o hook: o
# Claude Code roda hook pelo Git Bash dele (medido 2026-10-05 com PATH do registro, sem `sh`;
# BASH_GUARDS_SOBE_EM_TODA_CHAMADA_DE_BASH no backlog).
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

# statusLine.command usa a MESMA dispatch-line portável (sh -c '… pwsh || bash …' _ "<ps1>" "<sh>").
# No Windows, onde `sh` não é garantido no PATH, reescrevemos p/ a forma nativa `pwsh -File "<ps1>"`
# (idêntico ao tratamento dos hooks — J4). Em Linux/macOS o template portável fica intacto. Pura.
function ConvertTo-NativeStatusLine {
    param($Settings)
    if ($Settings -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    $slProp = $Settings.PSObject.Properties['statusLine']
    if (-not $slProp -or $slProp.Value -isnot [System.Management.Automation.PSCustomObject]) { return $Settings }
    $cmd = $slProp.Value.PSObject.Properties['command']
    if ($cmd) { $cmd.Value = ConvertTo-NativeHookCommand $cmd.Value }
    return $Settings
}

# -NativeHooks: o DEFAULT segue o SO (só Windows reescreve), não `$true`. Até 2026-11-09 era `$true`
# e só o apply.ps1 passava o valor pelo SO: o new-project.ps1 e o Get-ScaffoldDeliveredBytes caíam no
# default, e o projeto criado no Linux/macOS recebia o SessionStart como `pwsh -File`, sem o fallback
# para o `.sh`. Sem pwsh o hook saía com rc 127 e o aviso de degradação dos stubs nunca era chamado
# (medido em container, SESSIONSTART_DO_PROJETO_QUEBRA_SEM_PWSH no backlog).
# --- Instalação de um baseline .json (MERGE no destino; cria se faltar) ---
function Get-JsonBaselineMerge {
    # O que o instalador JSON ESCREVERIA, sem escrever: expande placeholders, reescreve hooks para
    # o runtime nativo e faz o merge com o destino (-Dst $null = destino vazio, o caso da criação).
    # Extraída do Install-JsonBaselineItem em 2026-09-25 para o plano do -Update poder hashear o
    # settings.json COMO FOI ENTREGUE — comparado ao template bruto, ele ficava 'intacto' para
    # sempre e era regravado (e, no mvp, com backup) a cada -Update.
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
    # Reescreve hooks + statusLine p/ runtime nativo (pwsh) — só no Windows (J4), onde `sh` não
    # é garantido. ANTES do merge (ADR-4 do MERGE_ARRAYS): o 3-way compara entradas do destino
    # (já nativas, gravadas por rodadas anteriores) com as do overlay — comparar dispatch-line
    # com forma nativa nunca casaria e duplicaria o template inteiro na 1ª rodada sem
    # proveniência. Entradas do usuário deixam de ser reescritas: config dele é dele.
    if ($NativeHooks) { $overObj = ConvertTo-NativeHooks $overObj; $overObj = ConvertTo-NativeStatusLine $overObj }
    $prevObj = if ($JsonBaselineDir) { Read-JsonBaselineOverlay -Dir $JsonBaselineDir -Rel $Rel } else { $null }
    # INST-01 (decisão do mantenedor, 2026-10-17): destino que já existe e sem proveniência nossa
    # (1º install sobre o settings.json de quem nunca rodou o Native-SDD, ou máquina de antes de
    # 2026-07-18) = os escalares são do usuário. Prev vazio diz "nada aqui foi entregue por nós": o
    # merge só acrescenta chave que falta, e arrays seguem a regra de união. Antes o template vencia
    # defaultMode/enableWorkflows/statusLine. O legado perde, no máximo, o valor antigo que já era nosso.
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
        # -FastForward: o destino é exatamente o que entregamos (classe 'intacto' do -Update do
        # scaffold), então o template novo o SUBSTITUI. Mesclar sem proveniência preservava a entrada
        # que o template trocou: mudar a linha de um hook deixava a antiga e a nova, e o hook rodava 2x
        # (medido 2026-10-15: SessionStart com os grupos "*" e "startup|clear|compact|fork").
        [switch]$FastForward,
        [switch]$Check,
        [switch]$DryRun
    )
    try {
        $destExists = Test-Path -LiteralPath $Item.Dst -PathType Leaf
        $r = Get-JsonBaselineMerge -Src $Item.Src -Dst $(if ($destExists -and -not $FastForward) { $Item.Dst } else { $null }) -Rel $Item.Rel `
            -HomePath $HomePath -WorkflowHome $WorkflowHome -NativeHooks $NativeHooks -JsonBaselineDir $JsonBaselineDir
        $overObj = $r.Overlay
        $newJson = $r.Json
        $current = if ($destExists) { (Get-Content -LiteralPath $Item.Dst -Raw) } else { '' }
        if ($destExists -and $newJson.Trim() -eq $current.Trim()) {
            Write-Step SKIP "baseline: $($Item.Rel) (json idêntico)"
            $Summary.Skipped++
            # Mesmo em SKIP a proveniência é gravada (só em instalação real): uma máquina legada já
            # em dia precisa dela p/ a PRÓXIMA retirada de entrada se autocorrigir (ADR-2/ADR-5).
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
        # Garante o diretório-pai (igual a Install-BaselineItem/Install-ProfileShim): num projeto
        # novo o settings.json é o 1º item a tocar .claude/, que ainda não existe — sem isto o
        # WriteAllText falha e o hook curation-nudge (J3) não é registrado.
        $destDir = Split-Path -Parent $Item.Dst
        if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        }
        # UTF-8 SEM BOM: no Windows PowerShell 5.1 'Set-Content -Encoding UTF8' grava BOM,
        # que quebra parsers JSON estritos (Node/Claude Code). WriteAllText garante no-BOM.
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
        [switch]$Check,
        [switch]$DryRun
    )
    # .json → sempre via instalador JSON: expande {{HOME}}, reescreve hooks p/ nativo (J4, só Windows)
    # e, se o destino existir, faz MERGE (preserva a config do usuário); senão, cria.
    if (([System.IO.Path]::GetExtension($Item.Dst)) -ieq '.json') {
        Install-JsonBaselineItem -Item $Item -Summary $Summary -HomePath $HomePath -WorkflowHome $WorkflowHome -NativeHooks $NativeHooks -JsonBaselineDir $JsonBaselineDir -FastForward:$JsonFastForward -Check:$Check -DryRun:$DryRun
        return
    }
    $exists = Test-Path -LiteralPath $Item.Dst -PathType Leaf
    $differs = Test-FilesDiffer -A $Item.Src -B $Item.Dst

    if ($exists -and -not $differs) {
        Write-Step SKIP "baseline: $($Item.Rel) (idêntico)"
        $Summary.Skipped++
        return
    }

    # ── Customização do usuário: PRESERVA em vez de sobrescrever ──────────────────────────────────
    # Até aqui o baseline só sabia sobrescrever (com backup). Isso comeu, numa máquina real, a seção
    # `## Identidade` do ~/.claude/CLAUDE.md pessoal — trocada pelos placeholders do template
    # sanitizado. Backup não resolve: o arquivo volta genérico a cada install e ninguém percebe.
    #
    # A classificação é a MESMA do upgrade de projeto (Get-ScaffoldFileClass, fonte única) — o
    # manifest do baseline hasheia o DESTINO, igual ao do scaffold, então as classes valem sem
    # adaptação. A premissa do repo fica intacta: só 'conflito'/'desconhecido' são preservados;
    # 'intacto' (você não editou) continua recebendo as melhorias normalmente.
    #
    #   em-dia       já é o que o template quer -> tratado acima (idêntico)
    #   novo         não existe no destino      -> instala
    #   intacto      você não editou            -> ATUALIZA (fast-forward)
    #   conflito     você editou E o template mudou -> PRESERVA e lista (-Force sobrescreve)
    #   desconhecido sem manifest, e difere     -> PRESERVA (fail-safe: não dá p/ saber)
    # -PreserveCustom e OPT-IN do chamador. O new-project.ps1 REUSA esta funcao (linha ~442) mas ja
    # classificou por conta propria com o .scaffold-manifest -- so chama aqui o que decidiu escrever.
    # Classificar de novo (sem aquele manifest) marcaria tudo 'desconhecido' e bloquearia a escrita,
    # quebrando o -Update de projeto. Quem liga o gate e' o fluxo do baseline (~/.claude), que tem o
    # .native-sdd-manifest em maos.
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
    # Idempotência robusta: comando no PATH OU pacote conhecido pelo winget.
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
        # MatchEvaluator (scriptblock) evita interpretação de '$' do replacement como
        # backreference; o argumento do match é ignorado (substituição fixa pelo bloco).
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
        'function nsp; pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/onboarding/new-project.ps1" $argv; end'
        'function sddcheck; pwsh -NoProfile -File "$SDD_WORKFLOW_HOME/tools/check.ps1" $argv; end'
        $script:ShimMarkerEnd
    ) -join "`n"
}

# Bloco do Homebrew p/ o ~/.zprofile (macOS). O brew fica em /opt/homebrew (arm64) ou /usr/local
# (Intel) e NÃO entra no PATH de um shell novo sem `brew shellenv` (doc do Homebrew): sem isto, o
# node/npx do brew some no próximo terminal, e o claude (~/.local/bin) também. ~/.zprofile porque o
# Terminal do macOS abre shell de LOGIN, e é o arquivo que o próprio instalador do Homebrew indica.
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
# Política de governança inviolável (topo da hierarquia de loading). Vive num caminho de
# SISTEMA — escrever exige elevação. NÃO é aplicada à força: o onboarding pergunta e só
# então copia (direto se já elevado; senão relança só este passo via UAC).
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
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath
    )
    $destDir = Split-Path -Parent $DestPath
    # Aspas simples escapadas ('') para embutir caminhos como literais seguros no -Command.
    $srcEsc = $SourcePath -replace "'", "''"
    $dstEsc = $DestPath   -replace "'", "''"
    $dirEsc = $destDir    -replace "'", "''"
    $inner  = "New-Item -ItemType Directory -Force -Path '$dirEsc' | Out-Null; " +
              "Copy-Item -LiteralPath '$srcEsc' -Destination '$dstEsc' -Force"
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
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath
    )
    if (-not (Test-CommandExists 'sudo')) { return $false }
    $destDir = Split-Path -Parent $DestPath
    try {
        & sudo install -d -m 755 $destDir
        if ($LASTEXITCODE -ne 0) { return $false }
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
    # O dry-run segue a MESMA decisão da execução real: antes ele anunciava "aplicaria" sem olhar o
    # -Decision, e o -NonInteractive (que vira No no apply.ps1) mostrava uma escrita em caminho de
    # sistema que não aconteceria (MANAGED_POLICY_DRYRUN_ANUNCIA_O_QUE_NAO_FARIA).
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

    if ($OS -eq 'Windows') {
        Write-Step INFO 'managed policy exige admin — solicitando elevação (UAC)...'
        $elevated = Invoke-ElevatedManagedPolicyCopy -SourcePath $SourcePath -DestPath $destPath
    }
    else {
        Write-Step INFO 'managed policy exige root — copiando via sudo...'
        $elevated = Invoke-SudoManagedPolicyCopy -SourcePath $SourcePath -DestPath $destPath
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
    # habilitando `new-project.ps1 -Update`. Recebe commit e versão já resolvidos
    # (mantém a função pura/testável, sem chamar git nem ler o VERSION do disco).
    #
    # POR QUE template_version (2026-07-13): o marcador nasceu (A6) só com framework_commit — um SHA
    # curto que NÃO serve de baseline comparável. Ele vira 'unknown' quando o framework foi baixado
    # como zip (sem git), e o espelho publicado (Native-sdd) tem histórico git PRÓPRIO, então o SHA
    # de lá não existe aqui. Resultado: dava para dizer "veio de a1b2c3d" e não dar para responder
    # "está quantas versões atrás?". A versão semântica (VERSION) é a mesma nos dois repositórios e
    # sobrevive ao zip. Os dois campos convivem: commit para rastrear, versão para comparar.
    #
    # -Version é MANDATORY de propósito: um default silencioso ('unknown') faria o chamador que o
    # esquece gravar um marcador ERRADO sem nenhum erro — a mesma armadilha que produziu o nudge
    # eterno do /sync-context (Build-AgentMap -Connections, opcional, default @{}; v0.8.15). Quem não
    # tem a versão passa 'unknown' EXPLICITAMENTE — e Get-FrameworkVersion já garante sempre um valor.
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$Version,
        [string]$Commit = 'unknown',
        [string]$Stamp,
        # NÃO nomear '$Profile': colide com a variável AUTOMÁTICA $PROFILE do PowerShell
        # (PSAvoidAssignmentToAutomaticVariable). O Alias mantém a chamada `-Profile` intacta.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full'
    )
    if (-not $Stamp) {
        $Stamp = (Get-Date).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $rootEsc = $RepoRoot -replace '\\', '/'
    @(
        '# Scaffold version — gerado por onboarding/new-project.ps1'
        '# Identifica o framework que gerou este projeto (para upgrades futuros).'
        "generated_at: $Stamp"
        "template_version: $Version"
        "framework_commit: $Commit"
        # PRECISA ser persistido: sem isto o primeiro `nsp -Update` traria de volta TODA rule que o
        # perfil mvp cortou (elas entrariam como classe 'novo') e o projeto enxuto voltaria a ser o
        # cheio sozinho — o usuário escolheu 'mvp' uma vez e o upgrade desfaria a escolha em silêncio.
        "profile: $ScaffoldProfile"
        "framework_root: $rootEsc"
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
    # RETROCOMPAT: template_version só passou a ser gravado em 2026-07-13 (v0.8.17). Projetos criados
    # ANTES não têm o campo — TemplateVersion vem 'unknown', e isso NÃO os desqualifica como projeto
    # scaffolded (o predicado de reconhecimento segue sendo framework_commit). Quem compara versões
    # precisa tratar 'unknown' como "não sei", nunca como "desatualizado".
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.claude\.scaffold-version'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }

    # var local '$prof', NÃO '$profile': $PROFILE é variável automática (colisão sinalizada pelo PSSA).
    $commit = $null; $generated = $null; $root = $null; $version = $null; $prof = $null
    foreach ($line in (Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*framework_commit\s*:\s*(.+?)\s*$')    { $commit = $Matches[1].Trim() }
        elseif ($line -match '^\s*template_version\s*:\s*(.+?)\s*$') { $version = $Matches[1].Trim() }
        elseif ($line -match '^\s*generated_at\s*:\s*(.+?)\s*$')    { $generated = $Matches[1].Trim() }
        elseif ($line -match '^\s*profile\s*:\s*(.+?)\s*$')         { $prof = $Matches[1].Trim() }
        elseif ($line -match '^\s*framework_root\s*:\s*(.+?)\s*$')  { $root = $Matches[1].Trim() }
    }
    if (-not $commit) { return $null }

    return [pscustomobject]@{
        FrameworkCommit = $commit
        TemplateVersion = if ($version) { $version } else { 'unknown' }
        GeneratedAt     = $generated
        # RETROCOMPAT: 'profile' só existe a partir da v0.8.29. Marcador sem o campo = projeto criado
        # antes do perfil existir = 'full' (era o único comportamento). Nunca tratar ausência como mvp:
        # isso faria o -Update APAGAR rules de um projeto que sempre as teve.
        Profile         = if ($prof -in @('full', 'mvp')) { $prof } else { 'full' }
        FrameworkRoot   = $root
    }
}

# --- Perfil do scaffold: 'full' (default) × 'mvp' (enxuto) ---------------
# POR QUE: o scaffold cheio entrega ~19k tokens de rules always-on + 3 hooks de processo — desenhado
# para um projeto que vai viver anos sob SDD. Num MVP/protótipo isso é imposto pago em toda sessão
# por regra que não se aplica ainda. O perfil 'mvp' entrega o NÚCLEO e nada mais.
#
# O QUE O 'mvp' NÃO CORTA — e isto não é esquecimento:
#  * `.githooks/pre-commit` (secret-scan) FICA. É a única peça de SEGURANÇA do scaffold, e MVP é
#    justamente onde se commita segredo com pressa. "Menos cerimônia" nunca significa "menos trava
#    contra dano real" (postura do repo: os guards são o que NÃO afrouxa).
#  * `secret-guard`/`destructive-guard` sequer entram nesta conta: vivem em `~/.claude` (nível de
#    usuário, instalados pelo onboarding) e o projeto os herda — verificado em 2026-07-17. Dos 3 hooks
#    do scaffold, curation-nudge e peer-heartbeat são de PROCESSO/contexto; o
#    complementary-repo-guard protege o repo alheio e entra junto com o command (2026-09-30).
# O QUE MUDOU EM 2026-09-19 (auditoria externa da v0.10.61), e são duas coisas opostas:
#
#  * SAI MAIS: os commands `/orchestrate` e `/max` e as três posturas que eles carregam. O perfil
#    recortava a camada ALWAYS-ON (`rules/orchestration.md`, `rules/agent-routing.md`) e deixava
#    intacta a camada SOB DEMANDA que depende dela — o `mvp` recebia dois commands que descrevem a
#    rule cortada como "o gatilho" e como "sempre no ar". "Só o núcleo" não é "o núcleo mais
#    comandos que apontam para o que foi cortado". Medido em sessão real (Anexo E.2): o braço mvp
#    ignorou o Passo 0 inteiro e disse isso na cara. Quem migra para `full` recebe tudo de volta
#    pelo mesmo caminho das rules.
#
#  * FICA MAIS: o hook `curation-nudge`. Ele é read-only, não-bloqueante e com cooldown — e é onde
#    moram os avisos determinísticos que substituem instrução obedecida 3/9 (projeto não
#    inicializado) e o aviso de camada 1 desatualizada. Cortá-lo deixava o perfil que virou DEFAULT
#    sem o único mecanismo que esses dois fixes têm. Os outros dois hooks de processo seguem fora.
#
#  * E EM 2026-09-25 (/verify em runtime): o `/peers` sai junto com o hook `peer-heartbeat`. O
#    command diz que o quadro é escrito pelo hook e que o id da sessão vem do anúncio dele — sem o
#    hook, o quadro nunca existe. Coordenação multi-sessão é camada de orquestração, mesma decisão
#    do `/orchestrate`. Regra que isto instancia: command e hook que o alimenta entram ou saem JUNTOS.
#
#  * E EM 2026-09-30 (MVP_ENTREGA_COMPLEMENTARY_REPOS_SEM_O_GUARD): a mesma regra, no sentido
#    oposto. O mvp entregava `/complementary-repos` e a postura, e cortava o hook
#    `complementary-repo-guard` e a rule do predicado: depois de um `add`, a postura prometia um
#    backstop read-only que não estava no disco. Aqui os dois ENTRAM, porque o guard é trava contra
#    escrita no repo alheio (dano real), não processo, e custa quase nada sem registro (o gate no sh
#    do settings.json pula o pwsh: ~81 ms por Write/Edit). A rule é ~1,7k chars e só aponta a postura.
$script:MvpHooksKeep = @(
    'curation-nudge.ps1'
    'curation-nudge.sh'
    'complementary-repo-guard.ps1'   # backstop do /complementary-repos, que o mvp entrega
    'complementary-repo-guard.sh'
    'supplement-hint.ps1'            # lembra o /supplements, que o mvp entrega (2026-10-03)
    'supplement-hint.sh'
    'supplement-hint.triggers'
)
$script:MvpOrchestrationCut = @(
    '.claude/commands/orchestrate.md'
    '.claude/commands/max.md'
    '.claude/commands/peers.md'            # o hook que o alimenta (peer-heartbeat) não vem no mvp
    '.claude/postures/orchestration.md'
    '.claude/postures/max-mode.md'
    '.claude/postures/agent-routing-advanced.md'
    '.claude/postures/documentation.md'     # o corpo da rule documentation.md, que o mvp corta (AO-09, 2026-10-17)
)
$script:MvpRulesKeep = @(
    'workflow-sdd.md'      # o ciclo SDD é a razão de o scaffold existir — sem isto não sobra projeto
    'project-context.md'   # o /setup preenche; é o que diz "que projeto é este"
    'cli-first.md'         # barata (~1,8k) e vale desde a primeira linha de código
    'tooling.md'           # os commands resolvem a camada tools/ por ela — cortar quebraria /check e cia.
    'complementary-repos.md' # predicado do /complementary-repos; sem ela a postura nunca é lida (2026-09-30)
    # As duas de área (`paths:`, carregam só ao ler `.claude/kb/`): 0 token de always-on, e cortá-las
    # deixava a KB do mvp apontando para regra ausente — _TEMPLATE.md, kb-writing, /train-kb, /learn
    # (MVP_ENTREGA_REFERENCIA_A_ARQUIVO_QUE_CORTOU, 2026-10-09).
    'docs-first.md'
    'kb-taxonomy.md'
)

function Test-ScaffoldRelInProfile {
    # PURA. Este arquivo do template entra no perfil pedido?
    # 'full' -> tudo (comportamento histórico, default: quem não pediu nada não muda de vida).
    # 'mvp'  -> corta as rules opcionais e os hooks de processo; mantém núcleo + segurança.
    # Rel vem com separador do Windows ('\'), como o Get-BaselineMap produz; normalizamos para '/'
    # antes de comparar para a função não depender do SO que rodou.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Rel,
        # '$ScaffoldProfile' (Alias 'Profile'): $PROFILE é variável automática — ver Get-ScaffoldVersionContent.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full'
    )
    if ($ScaffoldProfile -eq 'full') { return $true }
    if ([string]::IsNullOrWhiteSpace($Rel)) { return $true }

    $r = $Rel -replace '\\', '/'

    # Rules: só o núcleo. É o grosso da economia: ~10k chars (~5k tokens always-on), medido com
    # tools/rules-budget.ps1 — 19.300 tok no full contra 14.046 no mvp, sem o ~/.claude de quem mede (2026-12-24; eram 25.623 e 16.465 antes da seção 3 da auditoria de 2026-10-14). O número que estava aqui até
    # 2026-09-19 (45 mil chars, 20 mil tokens) era anterior às rules condicionais de 2026-08-10 e
    # errava ~40% a favor do produto; ele é guardado agora por tools/tests/perfil-claims.Tests.ps1.
    # Os ~24k chars de antes de 2026-10-09 contavam docs-first e kb-taxonomy, que têm `paths:` e nunca
    # foram always-on: entregá-las ao mvp tirou ~5,8k chars do delta e 0 token da economia.
    if ($r -match '^\.claude/rules/(.+)$') {
        return ($script:MvpRulesKeep -contains $Matches[1])
    }
    # Hooks do PROJETO (processo/contexto) — o pre-commit anti-segredo NÃO passa por aqui:
    # ele vive em .githooks/, fora de .claude/hooks/, e continua entrando.
    # O curation-nudge é exceção desde 2026-09-19: ver a nota do $script:MvpHooksKeep.
    if ($r -match '^\.claude/hooks/(.+)$') {
        return ($script:MvpHooksKeep -contains $Matches[1])
    }
    # Camada SOB DEMANDA que pressupõe a rule cortada (ver $script:MvpOrchestrationCut).
    if ($script:MvpOrchestrationCut -contains $r) { return $false }

    return $true
}

function Remove-JsonHookEntry {
    # PURA. Devolve uma CÓPIA do settings.json sem as entradas de hook que apontam para arquivos
    # ausentes. Substitui o `Remove-JsonProperty -Name 'hooks'` que o perfil mvp usava: enquanto
    # NENHUM hook era entregue, apagar a chave inteira era correto; com o curation-nudge entrando
    # (2026-09-19), apagar tudo desligaria justamente o mecanismo que o perfil passou a precisar.
    #
    # A poda é de baixo para cima: entrada -> matcher sem entradas -> evento sem matcher -> a chave
    # `hooks` se não sobrar nada. Config apontando para o vazio é pior que config ausente — o Claude
    # Code tentaria rodar script inexistente a cada sessão —, e matcher vazio é a mesma doença com
    # outro nome.
    param(
        [Parameter(Mandatory)][AllowNull()]$Object,
        # Nomes de arquivo (não caminhos) que NÃO foram entregues: 'peer-heartbeat.ps1', ...
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$MissingFileName
    )
    if (-not $Object) { return $Object }
    $missing = @($MissingFileName | Where-Object { $_ })
    if ($missing.Count -eq 0) { return $Object }
    $hooks = $Object.PSObject.Properties['hooks']
    if (-not $hooks -or -not $hooks.Value) { return $Object }

    $novosEventos = [ordered]@{}
    foreach ($evento in $hooks.Value.PSObject.Properties) {
        $matchersVivos = @(foreach ($matcher in @($evento.Value)) {
                $entradasVivas = @(foreach ($h in @($matcher.hooks)) {
                        $cmd = [string](Get-JsonPropertyValue -Object $h -Name 'command')
                        if (@($missing | Where-Object { $cmd -like "*$_*" }).Count -gt 0) { continue }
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
        $out[$p.Name] = if ($p.Name -eq 'hooks') { [pscustomobject]$novosEventos } else { $p.Value }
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

function Get-ScaffoldProfileRewrite {
    # PURA. Reescreve um CONTRATO entregue (AGENTS.md, CLAUDE.md, um command) para o conjunto de
    # arquivos que o perfil de fato entrega.
    #
    # POR QUE EXISTE (auditoria externa da v0.10.61, 2026-09-19): o perfil recortava `rules/` e
    # `hooks/` e não tocava em quem os CITA. Um projeto 'mvp' recém-criado nascia com 51 links
    # quebrados e um `AGENTS.md` mandando o agente seguir 8 rules que não estão no disco — o
    # primeiro `/check` do usuário saía vermelho sem culpa dele, e o contrato canônico descrevia
    # um projeto que não era aquele. Resolver só o veredito do lint (ensinar o link-lint a ignorar
    # alvo cortado) deixaria a metade que importa de pé: o contrato mentindo para o agente.
    #
    # Três transformações, e a diferença entre elas é deliberada — o que decide é a FORMA da linha:
    #  1. ENTRADA DE CATÁLOGO (item de lista ou célula de tabela que COMEÇA com o link, e qualquer
    #     linha dentro do bloco `<!-- sync-context:start:rules -->`): a linha SAI. Um catálogo
    #     responde "o que existe aqui" — citar o ausente ali é afirmação falsa, não link pendurado.
    #  2. PROSA: o link vira TEXTO com a ausência dita em voz alta. Apagar a frase inteira perderia
    #     conteúdo que ainda faz sentido; deixar o link faria o lint reprovar e o agente procurar um
    #     arquivo que não existe. O meio-termo honesto é dizer que não veio.
    #  3. LINHA DE TABELA cuja primeira célula é um COMMAND removido (`` `/orchestrate` ``): sai
    #     também. A tabela de commands do CLAUDE.md não usa link nenhum — sem esta regra, o perfil
    #     continuaria anunciando comandos que não entregou, e nenhum lint pegaria (não há link a
    #     quebrar). O token é derivado do próprio RemovedRel, não hardcoded.
    #
    # Alvo casa por SUFIXO normalizado, então serve tanto para `.claude/rules/x.md` (AGENTS.md na
    # raiz) quanto para `../postures/x.md` (um command citando de dentro de .claude/).
    # $ProfileName É usado — dentro do scriptblock passado a [regex]::Replace (a transformação 2,
    # que escreve "(nao entregue no perfil <x>)"). O PSReviewUnusedParameter não rastreia uso em
    # scriptblock-argumento; falso positivo, suprimido. Mesmo caso do $Guid em install-default-shell.ps1.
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
    # Normaliza só o separador e um './' inicial. TrimStart('./') seria armadilha: ele come CHARS,
    # não o prefixo — '.claude/rules/x.md' viraria 'claude/rules/x.md' e nenhum alvo casaria.
    $removed = @($RemovedRel | Where-Object { $_ } | ForEach-Object { ($_ -replace '\\', '/') -replace '^\./', '' })
    if ($removed.Count -eq 0) { return $Text }

    # $true quando o alvo de um link markdown aponta para algo que o perfil não entrega.
    $isRemoved = {
        param([string]$Target)
        # Com -FromRel, o alvo é resolvido a partir da pasta do arquivo — é o único jeito de pegar o
        # link de mesma pasta (`[/peers](peers.md)` no handoff.md), que o casamento por sufixo abaixo
        # recusa por não ter '/'. Achado pelo project-check E2E quando o /peers saiu do mvp.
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

    # Commands que saíram viram token de tabela: '.claude/commands/orchestrate.md' -> '`/orchestrate`'.
    $cmdTokens = @($removed | ForEach-Object {
            if ($_ -match '(^|/)commands/([^/]+)\.md$') { '`/' + $Matches[2] + '`' }
        })

    # ATALHO (2026-10-01): toda transformação abaixo exige que o texto cite o NOME de um arquivo
    # removido (link morto: o sufixo/caminho resolvido termina nele) ou o token de um command removido
    # (linha de tabela). Sem nenhum dos dois, o laço só normalizaria o fim de linha — e é isso que
    # sai daqui. Medido: o laço custava ~0,85 ms/linha (scriptblock como MatchEvaluator a cada linha)
    # e era ~6 s de cada new-project mvp e ~7 s do plano de cada -Update; a maioria dos .md não cita
    # nada removido. Comparação sem caixa: superconjunto do `-contains`/`-like` lá de baixo.
    $citaAlgo = $false
    foreach ($nome in @(@($removed | ForEach-Object { Split-Path $_ -Leaf }) + $cmdTokens)) {
        if ($Text.IndexOf($nome, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $citaAlgo = $true; break }
    }
    if (-not $citaAlgo) { return ($Text -replace "`r`n", "`n") }

    $linkRx = '\[([^\]]+)\]\(([^)]+)\)'
    $avaliador = [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        if (& $isRemoved $m.Groups[2].Value) { "$($m.Groups[1].Value) (nao entregue no perfil $ProfileName)" }
        else { $m.Value }
    }
    # Code span: caminho com '/' casa como o alvo de link; nome solto (`` `agent-routing.md` ``) só
    # quando é uma RULE removida — é o referente dos nomes soltos no scaffold, e casar qualquer pasta
    # marcaria `semantic-search.md` da postura, que o mvp entrega.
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
    $folhas = @($removed | ForEach-Object { Split-Path $_ -Leaf })
    $out = [System.Collections.Generic.List[string]]::new()
    $dentroDaLista = $false
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '<!--\s*sync-context:start:rules\s*-->') { $dentroDaLista = $true; $out.Add($line); continue }
        if ($line -match '<!--\s*sync-context:end:rules\s*-->')   { $dentroDaLista = $false; $out.Add($line); continue }

        $m = [regex]::Match($line, $linkRx)
        $temLinkMorto = $m.Success -and (& $isRemoved $m.Groups[2].Value)

        # Catálogo: a linha começa com o link (item de lista ou célula de tabela), ou está na lista
        # de rules. Fora disso, um link no MEIO da frase é prosa e não justifica apagar a linha.
        $ehEntradaDeCatalogo = $line -match '^\s*([-*+]|\|)\s*\[' -or $dentroDaLista
        if ($temLinkMorto -and $ehEntradaDeCatalogo) { continue }

        # Tabela sem link: a primeira célula nomeia um command que o perfil não entrega.
        if ($cmdTokens.Count -gt 0 -and $line -match '^\s*\|([^|]*)\|') {
            $primeiraCelula = $Matches[1]
            # Contains, NÃO `-like "*$_*"`: no -like a crase é o escape do curinga, e o token É crase
            # (`` `/orchestrate` ``) — o padrão nunca casava e a regra não disparou desde que nasceu. Um
            # projeto mvp anunciava /orchestrate e /peers na tabela do CLAUDE.md (achado 2026-10-01).
            if (@($cmdTokens | Where-Object { $primeiraCelula.Contains($_) }).Count -gt 0) { continue }
        }

        # Sem link na linha, o Replace devolveria a própria linha: pula o custo do avaliador.
        $linha = if ($m.Success) { [regex]::Replace($line, $linkRx, $avaliador) } else { $line }

        # CODE SPAN (MVP_ENTREGA_REFERENCIA_A_ARQUIVO_QUE_CORTOU, 2026-10-09): `` `.claude/rules/x.md` ``
        # é tão referência quanto o link, e escapava das três regras acima — o mvp entregava o /build
        # mandando ler `.claude/postures/orchestration.md` e o documenter mandando ler
        # `.claude/rules/documentation.md`, os dois ausentes. Mesmas duas formas: célula de tabela que
        # É o caminho sai (é catálogo de ponteiros); no meio da frase, ganha o aviso. O span que já
        # vem seguido do aviso é o texto de um link reescrito acima e fica como está.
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
    # PURA. Os bytes que o perfil ENTREGA para um arquivo do template: .md passa pela reescrita dos
    # contratos, o settings.json perde as entradas de hook não entregues, o resto sai como veio.
    # Devolve o MESMO array quando não há nada a mudar.
    #
    # POR QUE EXISTE (/verify em runtime, 2026-09-25): a transformação morava só no new-project, e o
    # plano do -Update comparava o disco com o template BRUTO. Como o manifest grava o arquivo já
    # transformado, todo contrato reescrito caía em 'intacto' (disco = baseline ≠ template) e era
    # regravado a cada -Update — 22 arquivos e 22 .bak-* para um resultado byte-idêntico. Uma função
    # só, usada pelos dois lados, é o que impede a escrita e a comparação de divergirem de novo.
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

    if ($r -eq '.claude/settings.json') {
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
    # Usada para tirar a chave "hooks" do settings.json no perfil mvp: os arquivos de hook não são
    # entregues, e deixar a config apontando para script inexistente faria o Claude Code reclamar a
    # cada sessão — config órfã é pior que config ausente.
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
    # PURA. O nome vira PASTA no disco, então o que o Windows recusa aqui vira erro feio lá na frente
    # (ou, pior, uma pasta com nome quebrado). Valida só o SEGMENTO final digitado — caminho completo
    # (C:\dev\x) e '.' são responsabilidade do Resolve-Path, não daqui.
    # Retorna [pscustomobject] { Valid; Reason } — Reason vazio quando válido.
    #
    # Os nomes RESERVADOS do Windows (CON, PRN, AUX, NUL, COM1-9, LPT1-9) não são folclore: criar uma
    # pasta 'con' falha com um erro que não explica nada. Valem também com extensão ('con.txt') e são
    # case-insensitive.
    param([Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Name)

    $r = { param($ok, $why) [pscustomobject]@{ Valid = $ok; Reason = $why } }

    if ([string]::IsNullOrWhiteSpace($Name)) { return (& $r $false 'nome vazio') }
    # NÃO usar .Trim() aqui: era o bug. Trimar antes de checar 'termina com espaço' apagava justamente
    # a evidência — 'projeto ' passava como válido e o Windows criava 'projeto'. Quem chama já trima o
    # que vem do Read-Host; esta função valida o nome COMO PEDIDO.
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
    # `nsp meu-projeto` — o -Path é relativo ao cwd, então o destino vira 'meu-projeto\meu-projeto'
    # (projeto ANINHADO: a raiz não é a pasta que o usuário acha, e o Claude Code passa a carregar
    # dois CLAUDE.md/AGENTS.md). Verdadeiro só no caso inequívoco: -Path RELATIVO, um NOME simples
    # (sem separador), diferente de '.'/'..', e igual ao nome da pasta atual (case-insensitive no
    # Windows). Não toca o disco — quem chama decide o que fazer (e checa se o alvo já existe).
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
    # PURA. Mapeia a resposta do menu de aninhamento -> ação. Separada do Read-Host de propósito:
    # o I/O fica numa linha só no new-project.ps1 e a DECISÃO (inclusive o default seguro) é
    # testável. Qualquer coisa que não seja '1'/'2' (vazio, Enter, lixo, Ctrl-C→'') = 'cancel':
    # fail-closed — na dúvida não escreve nada.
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
    # Usado para avisar que o destino cairia DENTRO de outro projeto (scaffold aninhado).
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
# O QUE É: o SHA-256 de cada arquivo COMO ELE FICOU NO DESTINO no momento em que o projeto foi
# criado/atualizado. É a memória de "o que nós entregamos" — sem ela, um update não consegue
# distinguir "este arquivo mudou porque o TEMPLATE evoluiu" de "mudou porque o USUÁRIO editou",
# e a única saída segura seria sobrescrever tudo (perdendo customização) ou nada (upgrade morto).
#
# POR QUE O HASH DO DESTINO, E NÃO O DO TEMPLATE-FONTE: (1) os .json passam por MERGE na instalação,
# então o arquivo no destino NUNCA é byte-idêntico ao do template — hashear a fonte marcaria
# settings.json como "customizado" para sempre; (2) o hash do destino torna o projeto AUTO-CONTIDO:
# a classificação não precisa recuperar o template antigo, logo funciona sem git, sem tags e mesmo
# que a pasta do framework tenha sumido. Um projeto que veio de .zip atualiza igual.
function Test-BinaryContent {
    # Heurística padrão (a mesma do git): há um NUL byte nos primeiros 8k? Então é binário.
    # Só arquivo de TEXTO tem line-ending para normalizar — normalizar um .png o corromperia.
    #
    # AllowEmptyCollection: arquivo VAZIO (todo .gitkeep do scaffold é 0 byte) chega aqui como array
    # vazio, e um [byte[]] Mandatory o REJEITA no binding. Sem isto o manifest não era gravado — e
    # pior, em silêncio: o try/catch de cima engolia o erro e o resumo ainda dizia "Falhou: 0".
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)
    $limite = [Math]::Min($Bytes.Length, 8000)
    for ($i = 0; $i -lt $limite; $i++) { if ($Bytes[$i] -eq 0) { return $true } }
    return $false
}

function Get-FileSha256 {
    # $null se o arquivo não existir — "ausente" é um estado normal aqui, não um erro.
    #
    # NORMALIZA CRLF -> LF em arquivos de TEXTO antes de hashear (v0.8.25). Sem isto o manifest é
    # frágil a algo que acontece em TODO projeto versionado: o new-project escreve CRLF (Windows) e
    # grava esse hash como baseline; o git então reescreve o arquivo no disco como LF (autocrlf/
    # .gitattributes). No update seguinte baseline != disco, e o classificador conclui "o usuário
    # editou" -> FALSO CONFLITO, num arquivo que ninguém tocou. Medido no IAIMG: 4 dos 14 conflitos
    # eram exatamente isto (3 .gitkeep + um template de skill), byte-a-byte idênticos ao template.
    #
    # -Raw devolve o hash do byte bruto (sem normalizar) — usado só para RECONHECER manifest antigo,
    # gravado antes desta mudança. Ver Get-ScaffoldUpgradePlan.
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Raw
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-BytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($Path)) -Raw:$Raw)
}

function Get-BytesSha256 {
    # O corpo do Get-FileSha256, separado do disco (2026-09-25): o plano do -Update precisa hashear o
    # template COMO O PERFIL O ENTREGA (Get-ScaffoldProfileContent), que não existe em arquivo nenhum.
    # Hashear por outro caminho seria um segundo predicado da mesma normalização CRLF.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes,
        [switch]$Raw
    )
    $bytes = $Bytes
    if (-not $Raw -and -not (Test-BinaryContent -Bytes $bytes)) {
        # CRLF -> LF, preservando qualquer byte. Latin1/ISO-8859-1 (codepage 28591) mapeia byte
        # 0..255 <-> char U+0000..U+00FF de forma 1:1 e REVERSÍVEL — ao contrário de UTF8.GetString,
        # que mandaria todo byte não-UTF-8 para U+FFFD e corromperia o hash. Só o CRLF vira LF; um CR
        # solto (Mac clássico) casa fora do padrão e fica intacto — igual ao loop byte-a-byte anterior.
        #
        # POR QUE VETORIZADO (v0.8.30): o loop byte-a-byte em PowerShell interpretado custava ~130x o
        # próprio SHA256 (medido v0.8.29: 6,57s vs 0,05s / 95 arquivos) e dominava o `-Update` (~22s ->
        # ~2s). Equivalência de hash provada byte-a-byte — ver lib.Tests.ps1 'Get-FileSha256 — CRLF'.
        # GetEncoding(28591), NÃO Encoding.Latin1: esta só existe no .NET 5+/pwsh 7; a 28591 vale no 5.1.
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
    # -Skip: os arquivos que NÃO foram escritos (preservados por serem customizados). Para eles, o
    # manifest MANTÉM a entrada anterior (-Previous) ou OMITE — jamais fotografa o disco.
    #
    # POR QUE (bug de PERDA DE DADOS achado ao validar no IAIMG, 2026-07-13): a primeira versão
    # hasheava TODO o destino, inclusive o customizado que acabara de preservar. Efeito: no update
    # seguinte, a customização do usuário estava gravada como "foi isto que entregamos" -> classe
    # 'intacto' -> SOBRESCRITA EM SILÊNCIO. O -Update era seguro na 1ª rodada e destrutivo na 2ª.
    # O e2e não pegou porque só rodava UM update. Regra: o manifest registra o que NÓS escrevemos,
    # nunca o que o usuário escreveu.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [AllowNull()][hashtable]$Previous,
        [string[]]$Skip = @()
    )
    # 5.1-SAFE de propósito (achado em uso real, 2026-07-16, ao rodar o new-project no Windows
    # PowerShell 5.1): a forma anterior era
    #   ::new([string[]]@($Skip), [System.StringComparer]::OrdinalIgnoreCase)
    # e estourava com "Valor não pode ser nulo. Nome do parâmetro: collection". Motivo: quando $Skip
    # chega $null (o `$x = if (...) {...} else { @() }` do chamador devolve $null nos DOIS runtimes),
    # `[string[]]@($Skip)` devolve **$null no 5.1** e um array no 7 — mesma expressão, resultados
    # diferentes. O ctor recebia null e o manifest NÃO era gravado: projeto nascia sem baseline.
    # Construir vazio e popular no laço não depende desse comportamento em runtime nenhum, e de quebra
    # descarta entradas nulas/vazias em vez de admiti-las no set.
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
            # Preservado: mantém o baseline ANTIGO (se havia). Sem baseline anterior, fica FORA do
            # manifest — "não sei o que foi entregue aqui" segue sendo a verdade, e o arquivo
            # continua caindo em 'desconhecido' (preservado) até uma decisão humana.
            if ($Previous -and $Previous.ContainsKey($item.Rel)) {
                $lines.Add("$($Previous[$item.Rel])  $($item.Rel)")
            }
            continue
        }
        $hash = Get-FileSha256 -Path $item.Dst
        if ($hash) { $lines.Add("$hash  $($item.Rel)") }
    }
    # Newline final: sem ela, um append (Add-Content) cola a linha nova na última existente e
    # corrompe as duas em silêncio. Custa 2 bytes.
    return (($lines -join "`r`n") + "`r`n")
}

function Read-ScaffoldManifest {
    # Lê <Path>/.claude/.scaffold-manifest -> hashtable Rel -> Hash. Devolve $null (não @{}) se o
    # arquivo não existir: "não tenho manifest" é diferente de "manifest vazio", e quem classifica
    # PRECISA distinguir os dois — sem baseline, nada pode ser declarado intacto.
    param([Parameter(Mandatory)][string]$Path)

    $file = Join-Path $Path '.claude\.scaffold-manifest'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }

    # Parse em fonte única com o manifest do baseline — mesmo formato de linha (ADR-002).
    return (ConvertTo-CanonicalRelMap -Map (ConvertFrom-ManifestText -Lines (Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)))
}

function Test-ScaffoldedProject {
    # Reconhece um projeto scaffolded PELO CONTEÚDO, não pelo marcador. Read-only.
    #
    # POR QUE EXISTE (achado em uso real, 2026-07-13): o -Update exigia .claude/.scaffold-version e
    # RECUSAVA o IAIMG — o único projeto real do usuário — porque ele nasceu ANTES do marcador (A6).
    # O caminho de upgrade não funcionava no único lugar onde ele importava. Pior: a mensagem mandava
    # "rode sem -Update", e o modo CRIAÇÃO sobrescreve tudo que difere SEM classificar — ou seja, a
    # saída sugerida era a destrutiva.
    #
    # O predicado é o MESMO que o AGENTS.md já usa na "Guarda de escopo" para decidir se uma sessão
    # está dentro de um projeto scaffolded — de propósito: um só conceito de "isto é um projeto SDD",
    # não dois que podem divergir.
    param([Parameter(Mandatory)][string]$Path)

    foreach ($rel in @('.claude\rules\workflow-sdd.md', '.claude\rules\project-context.md')) {
        if (Test-Path -LiteralPath (Join-Path $Path $rel) -PathType Leaf) { return $true }
    }
    return $false
}

function Get-ScaffoldFileClass {
    # PURA — o coração do upgrade. Recebe só hashes e devolve a classe do arquivo. Sem disco, sem I/O:
    # toda a decisão de "posso sobrescrever isto?" mora aqui, e é exercível caso a caso no teste.
    #
    # BaselineHash = o que entregamos (manifest, $null se projeto legado/arquivo novo no template)
    # DiskHash     = o que está lá agora  ($null se o arquivo não existe no projeto)
    # TemplateHash = o que queremos entregar ($null se o arquivo saiu do template)
    #
    # NÃO HÁ CASO ESPECIAL PARA .json — e isso é deliberado. A v0.8.18 tinha uma classe 'merge' que
    # dava passe livre a todo .json, sob a premissa de que "o merge preserva a config do usuário por
    # construção". FALSO: Merge-JsonObject SUBSTITUI arrays. Ao validar no IAIMG, isso apagou 855
    # linhas do .claude/agents/graph.json (o grafo do projeto, todo feito de arrays) trocando-o pelo
    # do template. E a proteção era DESNECESSÁRIA: ela existia para o settings.json não ficar
    # "customizado para sempre" — o que só aconteceria se o manifest hasheasse a FONTE. Como ele
    # hasheia o DESTINO (pós-merge), o settings.json intacto bate com o baseline e cai em 'intacto'
    # naturalmente. A salvaguarda cobria um problema que o desenho já resolvia, e abriu um buraco.
    param(
        [AllowNull()][string]$BaselineHash,
        [AllowNull()][string]$DiskHash,
        [AllowNull()][string]$TemplateHash
    )
    # ── O template NÃO tem mais este arquivo (v0.8.23) ────────────────────────────────────────────
    # Sem isto, o upgrade só sabia ADICIONAR: uma rule que o framework removeu ficava no projeto
    # PARA SEMPRE, e o corte de always-on nunca chegava a quem já tinha projeto criado. O manifest é
    # o que torna a remoção segura — ele diz o que NÓS entregamos, e só isso é nosso para apagar.
    if (-not $TemplateHash) {
        if (-not $DiskHash)     { return 'ausente' }   # não existe em lugar nenhum: nada a fazer
        if (-not $BaselineHash) { return 'local' }     # nunca foi nosso -> é do usuário. NÃO TOCAR.
        # Entregamos e o usuário não mexeu -> podemos retirar com segurança.
        if ($DiskHash -eq $BaselineHash) { return 'removido' }
        # Entregamos, o template retirou, MAS o usuário editou. Apagar aqui é apagar trabalho:
        # preserva e reporta (fail-safe, mesma disciplina do 'conflito').
        return 'orfao'
    }

    # Ausente no projeto. Aqui moram DUAS coisas diferentes, e até 2026-09-19 só uma tinha nome.
    if (-not $DiskHash) {
        # Nunca esteve no baseline: é adição pura, não há o que preservar.
        if (-not $BaselineHash) { return 'novo' }
        # ESTAVA no baseline e sumiu do disco: nós entregamos e o usuário apagou. Recriar aqui é
        # desfazer uma escolha dele em silêncio — e era o que acontecia: apagar uma rule para
        # reduzir o always-on "funcionava" até o próximo -Update, que a trazia de volta sem dizer
        # nada. O produto MEDE o imposto de contexto (rules-budget), ARGUMENTA sobre ele no
        # AGENTS.md do scaffold e não oferecia alavanca nenhuma além do perfil escolhido no dia da
        # criação; as duas saídas que sobravam (apagar, esvaziar) foram testadas e as duas falham.
        # Esta classe é o espelho exato da 'removido', usando o mesmo manifest, na direção oposta.
        #
        # O PREÇO, declarado: o -Update deixa de repor arquivo apagado por acidente — é preciso
        # -Force. Opt-out sem essa propriedade não é opt-out, é sugestão.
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

    # Mexeram no arquivo, mas o TEMPLATE NÃO MUDOU desde a entrega: não há o que reaplicar. Chamar
    # isto de 'conflito' fazia o -Update mandar "compare à mão e reaplique o que quiser" sobre um
    # upstream idêntico ao baseline — trabalho inexistente pedido no momento em que o usuário está
    # decidindo se atualiza. Terceiro caso desta família de falso-positivo (v0.8.21 e o recorte de
    # 'gerado' foram os dois primeiros): preserva igual, e a mensagem passa a dizer a verdade.
    if ($TemplateHash -eq $BaselineHash) { return 'customizado' }

    # Mexeram no arquivo E o template quer outra coisa: única classe que exige decisão humana.
    return 'conflito'
}

function Get-ScaffoldGeneratedFile {
    # Artefatos DERIVADOS: o próprio projeto os regenera (`/sync-context` -> Invoke-Resync). Divergem
    # do template POR CONSTRUÇÃO, em 100% dos projetos, assim que a curadoria roda — chamar isso de
    # 'conflito' é ruído: pede atenção humana para algo que nunca vai precisar dela. No IAIMG eram 4
    # dos 10 conflitos restantes.
    #
    # E o template nunca precisa entregá-los de volta: o resync os reconstrói a partir dos agentes/KB
    # REAIS do projeto — inclusive dos agentes novos que o próprio upgrade acabou de trazer.
    #
    # FONTE: tools/resync.ps1 (Get-ResyncPlan). Não dá para dot-source dali — o onboarding é
    # standalone, não depende da camada tools/. A concordância entre as duas listas é VERIFICADA em
    # onboarding/tests/scaffold-upgrade.Tests.ps1, que deriva os caminhos do próprio Get-ResyncPlan:
    # se o resync ganhar um derivado novo e esta lista não, o CI reprova. (Até 2026-12-19 o teste
    # fixava 3 nomes, e docs-index e archive-index ficaram de fora: DERIVADOS_DO_RESYNC_FORA_DO_UPGRADE.)
    return @(
        '.claude\agents\AGENT_MAP.md'
        '.claude\agents\graph.json'
        '.claude\kb\_index.yaml'
        'docs\_index.md'
        '.claude\sdd\archive\_index.md'
    )
}

function Get-ScaffoldRetiredGeneratedFile {
    # Derivados que o template JA NAO entrega. Existem porque retirar um derivado tem um modo de
    # falha proprio: no disco do projeto ele SEMPRE diverge do baseline (foi o /sync-context que o
    # escreveu, a partir dos agentes reais), entao a classificacao normal o chama de 'orfao' e pede
    # atencao humana -- para um arquivo que o usuario nunca editou e que ninguem le. E o mesmo ruido
    # que a v0.8.25 tirou dos derivados VIVOS, agora pela porta de saida.
    #
    # Aqui a divergencia PROVA o contrario de customizacao: prova que o gerador rodou. Entao o item
    # sai como 'removido' (delete), nao 'orfao' (hold). A lista e curta e explicita de proposito --
    # so entra caminho que ESTEVE em Get-ScaffoldGeneratedFile.
    #
    # graph.cypher: retirado em 2026-08-14. ~2 meses sem nenhum consumidor; a capacidade ficou em
    # `Invoke-GraphExport -Cypher`, sob demanda.
    return @(
        '.claude\agents\graph.cypher'
    )
}

function Get-ScaffoldDeliveredBytes {
    # O arquivo do template COMO O PROJETO O RECEBE: .json pelo instalador JSON (é o caminho que o
    # Install-BaselineItem toma para eles) e todo arquivo pelo recorte do perfil. Fonte única para o
    # plano do -Update e para a criação sem -Update (ONB-01): comparado ao arquivo bruto, o que essas
    # duas etapas mudam parecia sempre diferente — 'intacto' para sempre no plano, e um .bak idêntico
    # por arquivo ao rodar o new-project de novo sobre um mvp (18 medidos em 2026-10-15).
    param(
        [Parameter(Mandatory)][pscustomobject]$Item,
        [AllowEmptyCollection()][string[]]$RemovedRel = @(),
        [ValidateSet('full', 'mvp')][string]$ProfileName = 'full'
    )
    # Atribuição direta, não `$x = if (...)`: o if DESENROLA o byte[] vazio de um .gitkeep em
    # $null, e o binding do -Bytes o rejeita (medido no primeiro e2e do plano por perfil).
    [byte[]]$tplBytes = [System.IO.File]::ReadAllBytes($Item.Src)
    if ([System.IO.Path]::GetExtension($Item.Src) -ieq '.json') {
        $tplBytes = [System.Text.UTF8Encoding]::new($false).GetBytes((Get-JsonBaselineMerge -Src $Item.Src -Dst $null -Rel $Item.Rel).Json)
    }
    [byte[]]$entregue = Get-ScaffoldProfileContent -Bytes $tplBytes -Rel $Item.Rel -RemovedRel $RemovedRel -ProfileName $ProfileName
    return , $entregue
}

function Get-ScaffoldUpgradePlan {
    # Classifica CADA arquivo do template para o destino. Read-only, determinístico (ordena por Rel).
    # -Manifest $null = projeto legado (sem baseline) -> tudo que difere cai em 'desconhecido'.
    # Devolve { Rel; Class; Action } — Action: 'apply' (escreve), 'skip' (nada), 'hold' (humano).
    param(
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$DestRoot,
        [AllowNull()][hashtable]$Manifest,
        # O template é comparado COMO O PERFIL O ENTREGA (Get-ScaffoldProfileContent), não bruto: é
        # assim que o manifest o registrou. No 'full' nada é transformado e o hash é o do arquivo.
        # '$ScaffoldProfile' (Alias 'Profile'): $PROFILE é variável automática.
        [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'full'
    )

    $map = @(Get-BaselineMap -SourceRoot $SourceRoot -DestRoot $DestRoot)
    $foraDoPerfil = @($map | Where-Object { -not (Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile) } |
            ForEach-Object { $_.Rel })
    $gerados = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@(Get-ScaffoldGeneratedFile), [System.StringComparer]::OrdinalIgnoreCase)
    $retirados = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@(Get-ScaffoldRetiredGeneratedFile), [System.StringComparer]::OrdinalIgnoreCase)

    # UNIÃO template ∪ manifest — não só o template. O que o template REMOVEU só aparece no baseline;
    # iterar apenas a fonte torna a remoção invisível (o upgrade só sabia adicionar). v0.8.23.
    $doTemplate = @{}
    foreach ($item in $map) { $doTemplate[$item.Rel] = $true }
    $sumidos = @()
    if ($Manifest) {
        $sumidos = @($Manifest.Keys | Where-Object { -not $doTemplate.ContainsKey($_) } | ForEach-Object {
            [pscustomobject]@{
                Rel = $_
                Src = $null                                   # não existe mais no template
                Dst = (Join-Path $DestRoot $_)
            }
        })
    }

    $plan = foreach ($item in ($map + $sumidos)) {
        $baseline = if ($Manifest -and $Manifest.ContainsKey($item.Rel)) { $Manifest[$item.Rel] } else { $null }
        # Src é $null para o que saiu do template. Get-FileSha256 tem -Path [string] Mandatory: passar
        # $null vira '' e o BINDING LANÇA antes de a função rodar — o guarda tem de ser aqui.
        # O template é hasheado COMO É ENTREGUE (2026-09-25): .json passa pelo instalador JSON (é o
        # caminho que o Install-BaselineItem toma para eles), e todo arquivo pelo recorte do perfil.
        # Comparado ao arquivo bruto, o que essas duas etapas mudam ficava 'intacto' para sempre.
        $tplHash = $null
        if ($item.Src) {
            [byte[]]$entregue = Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $foraDoPerfil -ProfileName $ScaffoldProfile
            $tplHash = Get-BytesSha256 -Bytes $entregue
        }
        $diskHash = Get-FileSha256 -Path $item.Dst

        # RETROCOMPAT (v0.8.25): manifest gravado ANTES da normalização guarda o hash BRUTO. Sem
        # isto, todo projeto existente veria seus arquivos 'intacto' virarem 'conflito' na primeira
        # rodada — o upgrade pararia de entregar exatamente onde era seguro entregar. Se o baseline
        # bate com o hash bruto do disco, o arquivo ESTÁ intacto: só o hash mudou de forma, não o
        # conteúdo. O manifest é regravado normalizado ao fim, então isto se resolve numa rodada.
        if ($baseline -and $diskHash -ne $baseline -and (Get-FileSha256 -Path $item.Dst -Raw) -eq $baseline) {
            $diskHash = $baseline
        }

        $class    = Get-ScaffoldFileClass -BaselineHash $baseline `
                                          -DiskHash $diskHash `
                                          -TemplateHash $tplHash

        # DERIVADO que já existe no projeto: o resync manda nele, não o template. Só reclassifica se
        # o disco TEM o arquivo — se ainda não existe (projeto novo), 'novo' vale e ele é entregue,
        # senão o dia 0 ficaria sem mapa nenhum.
        if ($gerados.Contains($item.Rel) -and $class -notin @('novo', 'ausente')) { $class = 'gerado' }

        # DERIVADO RETIRADO: divergir do baseline é a assinatura do gerador, não do usuário — então
        # 'orfao' (hold) aqui seria pedir decisão humana sobre trabalho que nenhum humano fez.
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
        [pscustomobject]@{ Rel = $item.Rel; Class = $class; Action = $action }
    }
    return @($plan | Sort-Object Rel)
}

# NOTA (v0.8.18): Get-ScaffoldUpdatePlan (A7) foi REMOVIDA — devolvia { Rel; Status=new|changed },
# um "plano de update" que só sabia dizer QUE difere, não POR QUE difere, e por isso mandava
# sobrescrever customização do usuário. Get-ScaffoldUpgradePlan (acima) a substitui inteira. Deixar
# as duas seria manter dois predicados do mesmo fato — a duplicação que já produziu drift 3x aqui.

# --- Marcador de versão instalada (~/.claude/.native-sdd-version) --------
# Idempotência versionada do próprio instalador (DESIGN_INSTALADOR_UPDATE.md): distinto do
# .claude/.scaffold-version acima (aquele marca o framework_commit que gerou um PROJETO
# scaffolded; este marca a versão do Native-SDD instalada NUMA MÁQUINA). Mesmo molde de
# arquivo `key: value`, propósito e leitor diferentes — não reusar um pelo outro.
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
# Os DOIS manifests (.scaffold-manifest do projeto e .native-sdd-manifest do ~/.claude) usam o mesmo
# formato de linha `<sha256>  <rel>`. O PARSE/SERIALIZE mora aqui, em fonte única; a LOCALIZAÇÃO e a
# POLÍTICA de cada um ficam no seu domínio (ADR-002 do DESIGN_BASELINE_RETIREMENT). Compartilhar o
# formato evita a classe `fonte-unica` (que já mordeu na v0.8.7/v0.8.12/v0.8.15); NÃO compartilhar o
# ciclo de vida evita que uma mudança no upgrade de projeto quebre a instalação de máquina.

function ConvertFrom-ManifestText {
    # Texto do manifest -> hashtable Rel -> Hash (maiúsculo). Pura.
    # Linhas de comentário (#) e lixo são ignorados: manifest parcialmente corrompido degrada para
    # "menos entradas", nunca para exceção. Quem chama decide o que fazer com um manifest ausente —
    # e "ausente" é $null, decidido lá, não aqui.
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
    # Mora nos LEITORES de arquivo (Read-BaselineManifest/Read-ScaffoldManifest), não no parser: o
    # parser devolve o texto como está (ADR-002). O que isto protege: manifest gravado no Linux antes
    # de 2026-09-10 tem chave com '/'. Sem normalizar, TODAS as chaves ficariam fora da fonte e o
    # plano de retirada marcaria o baseline inteiro como "o framework não entrega mais".
    param([AllowNull()][hashtable]$Map)
    if ($null -eq $Map) { return $null }
    $out = @{}
    foreach ($k in $Map.Keys) { $out[([string]$k -replace '/', '\')] = $Map[$k] }
    return $out
}

function ConvertTo-ManifestText {
    # hashtable Rel -> Hash (+ cabeçalho) -> texto determinístico, ordenado por Rel. Pura.
    # Newline final: sem ela um append cola a linha nova na última existente e corrompe as duas em
    # silêncio (lição herdada do Get-ScaffoldManifestContent). Custa 2 bytes.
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
# POR QUE EXISTE: sem ele o instalador só sabe ADICIONAR. Get-BaselineMap itera SÓ o source, então um
# arquivo que o framework retira fica no ~/.claude PARA SEMPRE (caso real: commit 2111872, 2026-06-20,
# retirou o main-push-guard.ps1/.sh — nenhuma máquina instalada antes disso o perdeu). O manifest é o
# que torna a retirada SEGURA: ele diz o que NÓS entregamos, e só isso é nosso para apagar.

function Read-BaselineManifest {
    # Lê <Path>/.native-sdd-manifest -> hashtable Rel -> Hash.
    # Devolve $null (NÃO @{}) se o arquivo não existir OU não puder ser lido. A distinção é a
    # guarda central desta feature: "não tenho manifest" obriga 0 deleções, "manifest vazio" diz que
    # não entregamos nada. Colapsar os dois apagaria arquivo de toda máquina instalada antes da
    # v0.8.31 — inclusive a única máquina real conhecida (installed_version: 0.8.28).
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
    # POR QUE EXISTE (auditoria externa da v0.10.61, 2026-09-19): a idempotência do instalador é
    # VERSIONADA, não por conteúdo. Com o marcador batendo, A1/A2/shim/context7 são pulados inteiros
    # — e o manifest, que já existe e já sabe o que foi entregue, não era consultado nesse ramo.
    # Medido: apagando ~/.claude/hooks/secret-guard.ps1, o instalador respondia "já atualizado" com
    # `Instalado: 0 / Pulado: 0 / Backup: 0 / Falhou: 0` em 0,2s, e o arquivo continuava ausente. O
    # `/guards-check` contra o mesmo settings.json devolvia exit 1 e apontava o guard morto: o detector
    # está certo, quem o usuário chama para CONSERTAR é que não olhava. E nada na saída do caso
    # quebrado mencionava -Force, que é o que repara.
    #
    # Falha silenciosa em camada de segurança é o pior modo de falha para uma ferramenta de
    # produtividade — a promessa violada é a do próprio doctor.ps1: "o usuário acredita estar
    # protegido e não está".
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
    # POR QUE O DESTINO: o .json passa por merge (Install-JsonBaselineItem), então o conteúdo em
    # ~/.claude é a UNIÃO do nosso com o do usuário. Hashear a fonte marcaria todo .json como
    # divergente para sempre. Hasheando o destino, o que entregamos é exatamente o que registramos.
    # Mesmo raciocínio do Get-ScaffoldFileClass (ver a nota do .json lá).
    #
    # Retirados/órfãos simplesmente NÃO estão no Map, então saem do manifest por construção.
    # -Skip: arquivos NÃO escritos (preservados por serem customizados). Para eles o manifest MANTÉM
    # a entrada anterior (-Previous) ou OMITE — jamais fotografa o disco.
    #
    # POR QUE: é o mesmo bug de PERDA DE DADOS que mordeu o scaffold em 2026-07-13 (ver a nota do
    # Get-ScaffoldManifestContent) e que se repetiu aqui ao preservar o baseline. Hashear o destino
    # inclusive do que se acabou de preservar grava a CUSTOMIZAÇÃO do usuário como "foi isto que
    # entregamos": na rodada seguinte o arquivo cai em 'intacto' e é SOBRESCRITO EM SILÊNCIO.
    # Seguro na 1ª rodada, destrutivo na 2ª — e um teste de uma rodada só não vê.
    # Regra: o manifest registra o que NÓS escrevemos, nunca o que o usuário escreveu.
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Map,
        [AllowNull()][hashtable]$Previous,
        [string[]]$Skip = @()
    )

    # 5.1-SAFE: construir vazio e popular no laço (ver a nota do Get-ScaffoldManifestContent).
    $skipSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($Skip)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$skipSet.Add([string]$s) }
    }

    $entries = @{}
    foreach ($item in @($Map)) {
        if ($skipSet.Contains($item.Rel)) {
            # Preservado: mantém o baseline ANTIGO se havia; sem ele, fica FORA do manifest — "não
            # sei o que foi entregue aqui" segue sendo a verdade, e o arquivo continua caindo em
            # 'desconhecido' (preservado) até uma decisão humana.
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
    # Função PURA — toda a decisão de "posso apagar isto do ~/.claude?" mora aqui, e é exercível
    # caso a caso no teste, sem tocar disco.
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
    # FAIL-SAFE: manifest $null (máquina instalada antes desta feature) => plano VAZIO, sempre.
    # Sem baseline não dá para distinguir "nosso" de "do usuário", e o custo de errar é apagar
    # trabalho alheio em silêncio.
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

        # .json NUNCA é deletável (ADR-005): passa por merge, logo o hash no destino não bate com o
        # que entregamos e ele cairia em 'orfao' eterno; e apagar um settings.json levaria a config
        # do usuário junto. A retirada de ENTRADA de .json se autocorrige no próprio merge — via
        # 3-way com a proveniência armazenada (.native-sdd-json-baseline; ver MERGE_ARRAYS): entrada
        # ∈ Prev e ∉ overlay novo sai, entrada do usuário fica.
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
    # Os ganchos de git que o projeto JÁ usa e que parariam se o core.hooksPath virasse .githooks
    # (HOOKSPATH_SOBRESCREVE_HUSKY, 2026-12-23): o git lê uma pasta só. Três sinais, do mais forte ao
    # mais fraco: hooksPath de outro dono (Husky usa .husky/_), gancho solto em .git/hooks (Lefthook,
    # pre-commit, Git LFS) e config de gerenciador num clone em que ele ainda não foi instalado.
    # Devolve $null quando não há nada a preservar; senão { Source; Edit; HasScan; OnlyLfs }.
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
