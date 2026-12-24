<#
.SYNOPSIS
    iterate (loop bounded "até o verde") — parte determinística do /iterate: elegibilidade da task,
    verificabilidade do projeto, o ELO determinístico verifier→bool, stuck-detection e o estado
    resumível do laço. Sem engine — o motor é o Workflow nativo (loop-until-green + budget +
    isolation:'worktree'); o verificador é o Test-TaskGate REUSADO de orchestrate.ps1.

.DESCRIPTION
    Funções dot-sourceáveis e testáveis. **Reusa o Test-TaskGate** (dot-source de `orchestrate.ps1`) —
    NÃO redefine o gate (é o mesmo juiz puro do /orchestrate). A convergência real do laço (corrigir →
    re-rodar até o verde) é runtime do Workflow/LLM; aqui mora só o determinístico:
      - ELEGIBILIDADE   : Test-IterateEligible  — a meta é da classe segura (determinística/reversível/
                          machine-verifiable)? Rejeita schema/IaC/dados/outward (tabela ForbiddenClasses).
      - VERIFICABILIDADE: Test-IterateVerifiable — há sinal verde/vermelho (suíte/lint)? Sem ele o
                          /iterate DEGRADA (nunca loop cego).
      - VERIFIER→BOOL   : Get-VerifierResult — o ELO determinístico (§4.2): roda o verifier e mapeia
                          exit-code → um BOOL REAL por critério (fail-closed). Alimenta o Test-TaskGate.
      - STUCK           : Test-StuckCondition — mesmo critério reprova N× consecutivas → para e escala.
      - ESTADO          : Get-IterateState/Format-IterateReport — STATE resumível (success/failed/
                          budget-exceeded), idempotente.

    Compatível com PowerShell 7+. Ver DESIGN_ITERATE.md.
#>

Set-StrictMode -Version Latest

# Reusa o Test-TaskGate (gate determinístico) do orchestrate.ps1. Só define funções (sem side-effects).
$script:IterateOrchestratePath = Join-Path $PSScriptRoot 'orchestrate.ps1'
if (-not (Test-Path -LiteralPath $script:IterateOrchestratePath -PathType Leaf)) {
    throw "iterate.ps1 requer tools/orchestrate.ps1 (não encontrado em $script:IterateOrchestratePath)."
}
. $script:IterateOrchestratePath

# Comandos que o projeto DECLAROU (project-context.md, `## Verificação`) vêm antes do detector de sinais.
. (Join-Path $PSScriptRoot 'verification.ps1')

# Lista de arquivos do projeto e evidência de teste por linguagem: a mesma do /adapt.
. (Join-Path $PSScriptRoot 'adapt.ps1')

# Classes PROIBIDAS no auto-loop (D-005): sinais (regex, case-insensitive) por classe. Dados, não lógica.
# Guarda COARSE e honesta: a defesa real é em camadas (guarda + humano confirma + sandbox em worktree).
# ITERATE_BARRA_META_LEGITIMA (2026-12-23): casa a AÇÃO com o ALVO, não a palavra solta. "migra", "browser",
# "produção" e "push" sozinhos barravam "migrar o player para state machine" e "colisão do browser game".
# O que o worktree não desfaz (banco, dado, cloud) segue barrado até na forma curta.
$script:ForbiddenClasses = [ordered]@{
    schema  = @(
        '/migrations?/'
        '\b(alter|drop|create)\s+(table|schema|database)\b'
        '\b(alter\w*|mud\w+|change|modify)\s+(o\s+|the\s+|de\s+|do\s+)?schema\b'
        '\bschema\b.{0,30}\b(tabelas?|tables?|banco|database|db|warehouse|sql|postgres\w*|mysql|bigquery)\b'
        '\b(tabelas?|tables?|banco|database|db|warehouse)\b.{0,30}\bschema\b'
        '\bmigra\w*\b.{0,30}\b(schema|dados|data|tabelas?|tables?|banco|database|db|colunas?|columns?)\b'
        '\b(rodar|rode|aplicar|aplique|executar|execute|run|apply)\b.{0,20}\bmigra(tions?|[cç][aãoõ]\w*)\b(?!.{0,40}\bcompil)'
        'db:migrate|\bprisma\s+migrate\b|\balembic\s+upgrade\b|\bflyway\b|\bliquibase\b'
    )
    iac     = @('\bterraform\b', '\.tf\b', 'cloudformation', '\bhelm\b', '\bkubernetes\b', '\bk8s\b', '\bkubectl\b', '\bpulumi\b', '\b(open)?tofu\b', '\bcdk\s+deploy\b', '\bansible\b')
    data    = @(
        'delete\s+from', '\btruncate\b', '\bbq\b', '\bclickhouse\b', 'aws\s+s3\s+rm'
        # "produção de madeira" é regra de jogo; "em produção" e "banco de produção" são o ambiente.
        '\b(em|na|no|para|pra)\s+(a\s+)?produ[cç][aã]o\b(?!\s+d[aeo]s?\b)'
        '\b(bancos?|dados|ambientes?|servidor(es)?|tabelas?|clusters?|bases?)\s+(de|em)\s+produ[cç][aã]o\b'
    )
    outward = @(
        '\bgit\s+push\b'
        '\b(fazer|faz|faça|dar|dê|commit\w*\s+(e|and)|then|e)\s+(o\s+|um\s+|a\s+)?push\b'
        '\bpush\b.{0,20}\b(branch|main|master|origin|remot\w+|commits?|tags?|repo\w*|github|gitlab)\b'
        'pull\s+request'
        '\b(abr\w+|open|cri\w+|create|merg\w+|submit)\b.{0,15}\bPR\b'
        '\b(abr\w+|cort\w+|public\w+|cri\w+|create|cut|publish|ship|fazer|gerar)\b.{0,15}\brelease\b'
        '\bdeploy\b', '\bpublicar\b'
        '\bpublish\b(?!\W{0,3}(e\s+|and\s+)?subscribe)'
        '\b(abr\w+|open|launch|naveg\w+|control\w+|us\w+)\b.{0,15}\bbrowser\b'
        'deep-research'
    )
}

# Sinais de "há verificador" (D-003): ordem; para no 1º que existir. Manifesto → comando + critérios.
# Glob casa em qualquer pasta; Manifest só na raiz, porque o comando roda de lá. Tests = linguagem do
# Get-TestEvidence que precisa ter teste: `cargo test`, `go test` e `mvn test` saem com 0 sem teste nenhum,
# e o laço fecharia no verde sem ter verificado nada (medido no cargo, 2026-12-23).
$green = @('TestsGreen')
$script:VerifierSignals = @(
    [pscustomobject]@{ Glob = '*.Tests.ps1';    Cmd = 'Invoke-Pester -CI'; Required = $green }
    [pscustomobject]@{ Glob = 'pytest.ini';     Cmd = 'pytest -q';         Required = $green }
    # O pytest também se configura no pyproject.toml; só conta com a seção dele.
    [pscustomobject]@{ Glob = 'pyproject.toml'; Cmd = 'pytest -q';         Required = $green; Content = '(?m)^\s*\[tool\.pytest(\.ini_options)?\]' }
    [pscustomobject]@{ Manifest = 'package.json'; Cmd = 'npm test';        Required = $green; Content = '"test"\s*:' }
    [pscustomobject]@{ Glob = '*.csproj';       Cmd = 'dotnet test';       Required = $green }
    [pscustomobject]@{ Manifest = 'go.mod';     Cmd = 'go test ./...';     Required = $green; Tests = 'go' }
    [pscustomobject]@{ Manifest = 'Cargo.toml'; Cmd = 'cargo test';        Required = $green; Tests = 'rust' }
    # Wrapper antes do binário global: é a versão que o projeto fixou. No Windows o pwsh resolve o .bat/.cmd.
    [pscustomobject]@{ Manifest = 'gradlew';    Cmd = './gradlew test';    Required = $green; Tests = 'jvm' }
    [pscustomobject]@{ Manifest = 'build.gradle';     Cmd = 'gradle test'; Required = $green; Tests = 'jvm' }
    [pscustomobject]@{ Manifest = 'build.gradle.kts'; Cmd = 'gradle test'; Required = $green; Tests = 'jvm' }
    [pscustomobject]@{ Manifest = 'mvnw';       Cmd = './mvnw test';       Required = $green; Tests = 'jvm' }
    [pscustomobject]@{ Manifest = 'pom.xml';    Cmd = 'mvn test';          Required = $green; Tests = 'jvm' }
    [pscustomobject]@{ Manifest = 'phpunit.xml';      Cmd = 'php vendor/bin/phpunit'; Required = $green; Tests = 'php' }
    [pscustomobject]@{ Manifest = 'phpunit.xml.dist'; Cmd = 'php vendor/bin/phpunit'; Required = $green; Tests = 'php' }
    [pscustomobject]@{ Manifest = 'composer.json';    Cmd = 'composer test'; Required = $green; Tests = 'php'; Content = '"test"\s*:' }
    [pscustomobject]@{ Manifest = 'Gemfile';    Cmd = 'bundle exec rspec';     Required = $green; Tests = 'rspec' }
    [pscustomobject]@{ Manifest = 'Rakefile';   Cmd = 'bundle exec rake test'; Required = $green; Tests = 'minitest' }
    [pscustomobject]@{ Manifest = 'Package.swift'; Cmd = 'swift test';     Required = $green; Tests = 'swift' }
    [pscustomobject]@{ Manifest = 'pubspec.yaml';  Cmd = 'flutter test';   Required = $green; Tests = 'dart'; Content = '(?m)^\s+sdk:\s*flutter\b' }
    [pscustomobject]@{ Manifest = 'pubspec.yaml';  Cmd = 'dart test';      Required = $green; Tests = 'dart' }
    [pscustomobject]@{ Manifest = 'mix.exs';    Cmd = 'mix test';          Required = $green; Tests = 'elixir' }
    [pscustomobject]@{ Manifest = 'deno.json';  Cmd = 'deno test';         Required = $green; Tests = 'deno' }
    [pscustomobject]@{ Manifest = 'deno.jsonc'; Cmd = 'deno test';         Required = $green; Tests = 'deno' }
    # O ctest lê a pasta de build da raiz, então o enable_testing() precisa estar no CMakeLists da raiz.
    [pscustomobject]@{ Manifest = 'CMakeLists.txt'; Required = $green; Content = '(?im)^\s*(?:enable_testing\s*\(|include\s*\(\s*CTest\b)'
        Cmd = 'cmake -S . -B build && cmake --build build --config Debug && ctest --test-dir build -C Debug --no-tests=error --output-on-failure' }
)

# --- PURA: a meta é elegível ao auto-loop? (rejeita por CLASSE proibida) ------------------------
function Test-IterateEligible {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Goal,
        [string[]]$Paths = @()
    )

    $haystack = (@($Goal) + @($Paths)) -join "`n"
    foreach ($class in $script:ForbiddenClasses.Keys) {
        foreach ($sig in $script:ForbiddenClasses[$class]) {
            if ($haystack -imatch $sig) {
                return [pscustomobject]@{ Eligible = $false; Class = [string]$class; Matched = [string]$sig }
            }
        }
    }
    return [pscustomobject]@{ Eligible = $true; Class = ''; Matched = '' }
}

# --- PURA(-ish): há sinal verde/vermelho no projeto? (-Verifier explícito vence) ----------------
function Test-IterateVerifiable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$Verifier
    )

    if (-not [string]::IsNullOrWhiteSpace($Verifier)) {
        return [pscustomobject]@{ Verifiable = $true; Verifier = [string]$Verifier; Required = @('TestsGreen') }
    }
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
        return [pscustomobject]@{ Verifiable = $false; Verifier = ''; Required = @() }
    }

    # Declarado no project-context.md vence a dedução: é o comando que o /setup rodou e confirmou.
    $declared = Get-VerificationCommand -Root $ProjectRoot
    if ($declared) {
        return [pscustomobject]@{ Verifiable = $true; Verifier = [string]$declared.Verifier; Required = @($declared.Required); Steps = @($declared.Steps) }
    }

    # Fallback: sinais de arquivo (projeto antigo, ou /setup que não registrou a seção).
    $list = Get-ProjectFileList -Root $ProjectRoot
    foreach ($sig in $script:VerifierSignals) {
        $prop = $sig.PSObject.Properties
        $hit = if ($prop['Manifest']) {
            $p = Join-Path $ProjectRoot $sig.Manifest
            if (Test-Path -LiteralPath $p -PathType Leaf) { $p }
        }
        else {
            # O mais raso primeiro: é o da raiz, não o de um exemplo aninhado.
            Get-FilesMatching -Root $ProjectRoot -Pattern $sig.Glob -FileList $list |
                Sort-Object { ($_ -split '/').Count } | Select-Object -First 1 | ForEach-Object { Join-Path $ProjectRoot $_ }
        }
        if (-not $hit) { continue }
        if ($prop['Content'] -and (Get-Content -LiteralPath $hit -Raw -ErrorAction SilentlyContinue) -notmatch $sig.Content) { continue }
        if ($prop['Tests'] -and @(Get-TestEvidence -Root $ProjectRoot -FileList $list -Tech $sig.Tests).Count -eq 0) { continue }
        return [pscustomobject]@{ Verifiable = $true; Verifier = [string]$sig.Cmd; Required = @($sig.Required) }
    }
    return [pscustomobject]@{ Verifiable = $false; Verifier = ''; Required = @() }
}

# --- SEAM (mockável nos testes): roda o verifier e devolve o exit-code; crash/timeout/spawn → $null.
# Com -PassThruOutput devolve { ExitCode; Output }: Output é o fim de stdout+stderr, que antes era
# apagado sem leitura (SHIP_GATE_DESCARTA_SAIDA_DA_VERIFICACAO, 2026-12-19).
function Invoke-VerifierCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Verifier,
        [int]$TimeoutSec = 0,   # 0 = sem teto aqui (o teto duro é o timeout do Workflow nativo).
        [switch]$PassThruOutput,
        [int]$TailLines = 30
    )

    $out = [System.IO.Path]::GetTempFileName()
    $err = "$out.err"
    $code = $null
    try {
        # -EncodedCommand só como transporte: Start-Process junta -ArgumentList sem citar, e uma célula
        # com aspas (`pytest -k "not slow"`) chegava ao pwsh sem elas (medido 2026-12-19).
        $psArgs = @('-NoProfile', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Verifier)))
        $proc = Start-Process -FilePath 'pwsh' -ArgumentList $psArgs -PassThru -NoNewWindow `
            -RedirectStandardOutput $out -RedirectStandardError $err
        if ($TimeoutSec -gt 0) {
            if ($proc.WaitForExit($TimeoutSec * 1000)) { $code = [int]$proc.ExitCode }
            else { try { $proc.Kill() } catch { $null = $_ } }   # timeout → $null, vermelho (fail-closed)
        }
        else {
            $proc.WaitForExit()
            $code = [int]$proc.ExitCode
        }
    }
    catch {
        $code = $null   # não rodou (spawn falhou) → vermelho (fail-closed)
    }
    finally {
        $tail = ''
        if ($PassThruOutput) {
            $lines = foreach ($f in $out, $err) {
                if (Test-Path -LiteralPath $f -PathType Leaf) { Get-Content -LiteralPath $f -ErrorAction SilentlyContinue }
            }
            $tail = (@($lines) | Select-Object -Last $TailLines) -join "`n"
        }
        Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue
    }
    if ($PassThruOutput) { return [pscustomobject]@{ ExitCode = $code; Output = $tail } }
    return $code
}

# --- O ELO DETERMINÍSTICO (§4.2): verifier → BOOL REAL por critério (fail-closed) ---------------
function Get-VerifierResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Verifier,
        [string[]]$Required = @('TestsGreen'),
        [int]$TimeoutSec = 0,
        # { Criterion; Command } por célula da `## Verificação` (Get-VerificationCommand). Com Steps, cada
        # comando roda sozinho e decide só o seu critério: lint verde e teste vermelho dão LintClean=True
        # e TestsGreen=False, e Details guarda comando, exit e o fim da saída de cada um. Os dois rodam
        # sempre, mesmo com o lint vermelho: o gate quer saber dos dois.
        [AllowEmptyCollection()][object[]]$Steps = @()
    )

    $result = [ordered]@{}
    $steps = @($Steps | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.Command) })
    if ($steps.Count -eq 0) {
        $code = Invoke-VerifierCommand -Verifier $Verifier -TimeoutSec $TimeoutSec
        # exit 0 = verde; ≠0 OU $null (crash/timeout) = vermelho. NUNCA falso-verde por omissão.
        $green = ($null -ne $code -and $code -eq 0)
        foreach ($c in @($Required)) { $result[$c] = [bool]$green }   # [bool] real — nunca string.
        return [pscustomobject]$result
    }

    $details = foreach ($s in $steps) {
        $r = Invoke-VerifierCommand -Verifier ([string]$s.Command) -TimeoutSec $TimeoutSec -PassThruOutput
        # Mock antigo devolve só o exit; o real devolve { ExitCode; Output }.
        $code = if ($null -ne $r -and $r.PSObject.Properties['ExitCode']) { $r.ExitCode } else { $r }
        $tail = if ($null -ne $r -and $r.PSObject.Properties['Output']) { [string]$r.Output } else { '' }
        [pscustomobject]@{
            Criterion = [string]$s.Criterion
            Command   = [string]$s.Command
            ExitCode  = $code
            Green     = [bool]($null -ne $code -and $code -eq 0)
            Output    = $tail
        }
    }
    $details = @($details)
    $allGreen = [bool](@($details | Where-Object { -not $_.Green }).Count -eq 0)
    foreach ($c in @($Required)) {
        $own = @($details | Where-Object Criterion -eq $c)
        # Critério sem célula própria (ex.: exigido por quem chama) só passa se todas passaram.
        $result[$c] = if ($own.Count -gt 0) { [bool](@($own | Where-Object { -not $_.Green }).Count -eq 0) } else { $allGreen }
    }
    $result['Details'] = $details
    return [pscustomobject]$result
}

# --- PURA: stuck? (mesmo critério reprovado em TODAS as últimas N voltas) -----------------------
function Test-StuckCondition {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$FailureHistory,
        [int]$Threshold = 5
    )

    $hist = @($FailureHistory)
    if ($Threshold -lt 1 -or $hist.Count -lt $Threshold) {
        return [pscustomobject]@{ Stuck = $false; Criterion = ''; Run = 0 }
    }

    $last = @($hist[$hist.Count - 1])   # critérios reprovados na última volta (string ou sub-array)
    foreach ($crit in $last) {
        $run = 0
        for ($i = $hist.Count - 1; $i -ge 0; $i--) {
            if (@($hist[$i]) -contains $crit) { $run++ } else { break }
        }
        if ($run -ge $Threshold) {
            return [pscustomobject]@{ Stuck = $true; Criterion = [string]$crit; Run = [int]$run }
        }
    }
    return [pscustomobject]@{ Stuck = $false; Criterion = ''; Run = 0 }
}

# --- PURA: estado resumível do laço a partir do STATE (idempotente) -----------------------------
function Get-IterateState {
    [CmdletBinding()]
    param([AllowNull()][string]$StatePath)

    $state = [ordered]@{
        Goal = ''; Status = 'running'; TerminalReason = ''
        Iteration = 0; Streak = 0; StuckCriterion = ''
        MaxIter = 0; StreakRequired = 1; StuckThreshold = 5
        Iterations = @()
    }
    if ([string]::IsNullOrWhiteSpace($StatePath) -or -not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        return [pscustomobject]$state
    }

    $lines = Get-Content -LiteralPath $StatePath -ErrorAction SilentlyContinue
    $inIter = $false
    $cur = $null
    $iters = [System.Collections.Generic.List[object]]::new()

    foreach ($line in $lines) {
        if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) { continue }

        if ($line -match '^\S') {
            if ($cur) { $iters.Add([pscustomobject]$cur); $cur = $null }
            $inIter = ($line -match '^\s*iterations\s*:')
            if (-not $inIter) {
                if     ($line -match '^\s*goal\s*:\s*(.+?)\s*$')            { $state.Goal = $Matches[1].Trim().Trim('"').Trim("'") }
                elseif ($line -match '^\s*status\s*:\s*(.+?)\s*$')          { $state.Status = $Matches[1].Trim().Trim('"').Trim("'") }
                elseif ($line -match '^\s*terminal_reason\s*:\s*(.+?)\s*$') { $state.TerminalReason = $Matches[1].Trim().Trim('"').Trim("'") }
                elseif ($line -match '^\s*max_iter\s*:\s*(\d+)\s*$')        { $state.MaxIter = [int]$Matches[1] }
                elseif ($line -match '^\s*streak_required\s*:\s*(\d+)\s*$') { $state.StreakRequired = [int]$Matches[1] }
                elseif ($line -match '^\s*stuck_threshold\s*:\s*(\d+)\s*$') { $state.StuckThreshold = [int]$Matches[1] }
            }
            continue
        }
        if (-not $inIter) { continue }

        if ($line -match '^\s*-\s*n\s*:\s*(\d+)\s*$') {
            if ($cur) { $iters.Add([pscustomobject]$cur) }
            $cur = [ordered]@{ N = [int]$Matches[1]; GatePassed = $false; Failed = @() }
        }
        elseif ($cur) {
            if ($line -match '^\s*gate_passed\s*:\s*(.+?)\s*$') {
                $cur.GatePassed = ($Matches[1].Trim().Trim('"').Trim("'") -ieq 'true')
            }
            elseif ($line -match '^\s*failed\s*:\s*\[(.*)\]\s*$') {
                $inner = $Matches[1].Trim()
                $cur.Failed = if ($inner) { @($inner -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim("'") } | Where-Object { $_ }) } else { @() }
            }
        }
    }
    if ($cur) { $iters.Add([pscustomobject]$cur) }

    $state.Iterations = @($iters)
    $state.Iteration = if ($iters.Count -gt 0) { [int]$iters[$iters.Count - 1].N } else { 0 }

    # Streak = nº de gate_passed=true consecutivos no fim.
    $streak = 0
    for ($i = $iters.Count - 1; $i -ge 0; $i--) {
        if ($iters[$i].GatePassed) { $streak++ } else { break }
    }
    $state.Streak = [int]$streak

    # Stuck = mesmo critério reprovado nas últimas StuckThreshold voltas (sub-arrays preservados).
    $histList = [System.Collections.Generic.List[object]]::new()
    foreach ($it in $iters) { $histList.Add(@($it.Failed)) }
    $stuck = Test-StuckCondition -FailureHistory $histList.ToArray() -Threshold $state.StuckThreshold
    $state.StuckCriterion = if ($stuck.Stuck) { [string]$stuck.Criterion } else { '' }

    # Status derivado — idempotente: se o STATE já declara terminal, respeita; senão deriva.
    if ($state.Status -notin @('success', 'failed', 'budget-exceeded')) {
        if ($iters.Count -gt 0 -and $streak -ge $state.StreakRequired) {
            $state.Status = 'success'; $state.TerminalReason = 'green-streak'
        }
        elseif ($stuck.Stuck) {
            $state.Status = 'failed'; $state.TerminalReason = 'stuck'
        }
        elseif ($state.MaxIter -gt 0 -and $state.Iteration -ge $state.MaxIter) {
            $state.Status = 'failed'; $state.TerminalReason = 'max-iter'
        }
        else {
            $state.Status = 'running'
        }
    }
    return [pscustomobject]$state
}

# --- PURA: painel determinístico do laço (sem timestamp; estilo Format-OrchestrationReport) -----
function Format-IterateReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][psobject]$State)

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    [void]$sb.Append("ITERATE — $($State.Goal)`n")
    $reason = if ($State.TerminalReason) { " ($($State.TerminalReason))" } else { '' }
    [void]$sb.Append("status: $($State.Status)$reason`n")
    [void]$sb.Append("iteração: $($State.Iteration)/$($State.MaxIter) · streak: $($State.Streak)/$($State.StreakRequired)`n")
    if ($State.StuckCriterion) {
        [void]$sb.Append("⚠ stuck: '$($State.StuckCriterion)' reprovou em sequência — para e escala`n")
    }
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    return $sb.ToString()
}
