<#
.SYNOPSIS
    ship-gate — a pré-condição do /sdd-ship vira verificação: o BUILD_REPORT da feature está ✅, com o
    mapa de cobertura preenchido, e os comandos de verificação do projeto passam AGORA
    (SHIP_COM_PRECONDICAO_SO_EM_PROMPT, 2026-10-19).

.DESCRIPTION
    Antes, "BUILD_REPORT completo e verificado (status ✅)" era instrução em prompt: o agente que
    afirmasse o ✅ seguia para o SHIPPED. Aqui ninguém afirma; o gate lê e roda.

      - Get-BuildReportStatus : `**Geral:**` do relatório → complete / in-progress / blocked / unfilled.
      - Get-PendingCriteria   : AT/JH com ⏳ na tabela; reprova mesmo com o ✅ na linha Geral.
      - Get-FeatureBuildReports : os BUILD_REPORT da feature em `reports/`, pelo mesmo casamento por
                                  segmentos do /sdd-ship (`Resolve-ReportOwnerKey`): `F_LEVA2` é de F,
                                  `FZ` não.
      - Test-ShipReady        : junta as três provas e devolve { Ready; Failures; Warnings; Verifier }.
      - Move-FeatureToArchive : leva os documentos da feature para `archive/<FEATURE>/` e corrige os links
                                relativos deles (SHIP_QUEBRA_LINKS, 2026-12-31).

    Reusa: `Get-CoverageMapFindings` (sdd-lint.ps1), `Get-VerificationCommand` e `Get-VerifierResult`
    (iterate.ps1, que traz verification.ps1). Compatível com PowerShell 7+.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'sdd-lint.ps1')   # Get-CoverageMapFindings, Resolve-ReportOwnerKey, ConvertTo-SlugKey
. (Join-Path $PSScriptRoot 'iterate.ps1')    # Get-VerifierResult, Get-VerificationCommand

function Get-BuildReportStatus {
    <#
    .SYNOPSIS
        Lê a linha `**Geral:**` (ou `**Overall:**`). O placeholder do template `{✅ … / 🔄 … / ❌ …}`
        conta como `unfilled`, não como ✅ — ele contém o ✅.
    .OUTPUTS
        [string] complete | in-progress | blocked | unfilled
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)

    $line = @($Lines | Where-Object { $_ -match '^\s*\*\*(Geral|Overall):\*\*' }) | Select-Object -Last 1
    if (-not $line) { return 'unfilled' }
    $value = ($line -replace '^\s*\*\*(Geral|Overall):\*\*', '').Trim()
    # placeholder do template, ou as opções coladas sem escolher uma
    $options = @('✅', '🔄', '❌' | Where-Object { $value.Contains($_) }).Count
    if ($value -match '\{' -or $options -gt 1) { return 'unfilled' }
    if ($value -match '❌|BLOCKED|BLOQUEADO') { return 'blocked' }
    if ($value -match '🔄|IN PROGRESS|EM ANDAMENTO') { return 'in-progress' }
    if ($value -match '✅|COMPLETE|COMPLETO') { return 'complete' }
    return 'unfilled'
}

function Get-PendingCriteria {
    <#
    .SYNOPSIS
        IDs das linhas `| AT-nnn |`/`| JH-nnn |` cuja célula de status tem ⏳. A célula do template
        (`⏳/✅/❌`, várias opções) não conta: aí o status já sai `unfilled`.
    .OUTPUTS
        [string[]]
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)

    foreach ($l in $Lines) {
        if ($l -notmatch '^\s*\|\s*((?:AT|JH)-\d+)\s*\|([^|]*)\|') { continue }
        $cell = $Matches[2]
        $options = @('✅', '⏳', '❌' | Where-Object { $cell.Contains($_) }).Count
        if ($cell.Contains('⏳') -and $options -eq 1) { $Matches[1] }
    }
}

function Get-FeatureBuildReports {
    <#
    .SYNOPSIS  Os BUILD_REPORT_*.md em `reports/` que pertencem à feature (todas as levas).
    .OUTPUTS   [string[]] caminhos completos
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Feature
    )
    $key = ConvertTo-SlugKey $Feature
    return @(Get-BuildReportPath -Root $Root | Where-Object {
            $name = [System.IO.Path]::GetFileNameWithoutExtension($_) -replace '^BUILD_REPORT_', ''
            (Resolve-ReportOwnerKey -ReportName $name -ShippedKeys @($key)) -eq $key
        })
}

function Test-ShipReady {
    <#
    .SYNOPSIS
        A feature pode ser shipada? Reprova (Failures) se: não há BUILD_REPORT dela em `reports/`;
        algum não está ✅; algum tem AT/JH em ⏳; algum tem o mapa `## Não exercitado` ausente ou vazio; a verificação
        declarada no project-context.md reprova agora. Sem teste declarado, avisa (Warnings) e não
        reprova por isso: o projeto antigo não tem a seção. O lint declarado roda mesmo assim.
    .OUTPUTS
        [pscustomobject] { Ready; Failures[]; Warnings[]; Verifier }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Feature,
        [switch]$SkipVerification,
        [int]$TimeoutSec = 0
    )

    $failures = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()

    $reports = @(Get-FeatureBuildReports -Root $Root -Feature $Feature)
    if ($reports.Count -eq 0) {
        $failures.Add("nenhum BUILD_REPORT de $Feature em .claude/sdd/reports/ — volte ao /build")
    }
    foreach ($r in $reports) {
        $name  = Split-Path -Leaf $r
        $lines = @(Get-Content -LiteralPath $r -Encoding utf8 -ErrorAction SilentlyContinue)
        $status = Get-BuildReportStatus -Lines $lines
        if (-not @($lines | Where-Object { $_ -match '^\s*\*\*(Geral|Overall):\*\*' })) {
            # Sem a linha, "status unfilled" não dizia o que o gate procura (NITS_UPDATE_E_SHIP_GATE).
            $failures.Add("${name}: falta a linha ``**Geral:** ✅ COMPLETE`` (o gate lê ``**Geral:**`` ou ``**Overall:**`` no início da linha)")
        }
        elseif ($status -ne 'complete') { $failures.Add("${name}: status $status, não ✅ COMPLETE") }
        # ⏳ = AT não rodado ou juiz que não respondeu: o ✅ da linha Geral não vale por cima disso
        $pending = @(Get-PendingCriteria -Lines $lines)
        if ($pending.Count -gt 0) { $failures.Add("${name}: critério pendente (⏳): $($pending -join ', ')") }
        foreach ($f in @(Get-CoverageMapFindings -Path $r -Lines $lines)) {
            $failures.Add("${name}: $($f.Rule)")
        }
    }

    $verifier = ''
    if (-not $SkipVerification) {
        $cmd = Get-VerificationCommand -Root $Root
        if (-not $cmd) {
            # Lint declarado sem teste roda assim mesmo: antes o vermelho dele passava como "não rodou".
            $lint = (Get-ProjectVerification -Root $Root).Lint
            $ran = if ($lint) { 'só o lint rodou' } else { 'a verificação não rodou' }
            $warnings.Add("sem teste declarado em `"## Verificação`" do project-context.md: $ran")
            if ($lint) {
                $cmd = [pscustomobject]@{
                    Verifier = $lint
                    Required = @('LintClean')
                    Steps    = @([pscustomobject]@{ Criterion = 'LintClean'; Command = $lint })
                }
            }
        }
        if ($cmd) {
            # Comando em texto puro, uma célula por critério (antes: base64 do -EncodedCommand, e o
            # mesmo exit para LintClean e TestsGreen; SHIP_GATE_DESCARTA_SAIDA_DA_VERIFICACAO).
            $steps = @($cmd.Steps)
            $verifier = (@($steps | ForEach-Object { [string]$_.Command }) -join ' && ')
            $push = Push-Location -LiteralPath $Root -PassThru
            try { $result = Get-VerifierResult -Verifier ([string]$cmd.Verifier) -Required $cmd.Required -Steps $steps -TimeoutSec $TimeoutSec }
            finally { if ($push) { Pop-Location } }
            foreach ($d in @($result.Details | Where-Object { -not $_.Green })) {
                $exit = if ($null -eq $d.ExitCode) { 'não terminou (timeout ou falha ao iniciar)' } else { "exit $($d.ExitCode)" }
                $msg = "verificação reprovou ($($d.Criterion)): $($d.Command) — $exit"
                if (-not [string]::IsNullOrWhiteSpace($d.Output)) { $msg += "`n  fim da saída:`n" + (($d.Output -split "`n" | ForEach-Object { "    $_" }) -join "`n") }
                $failures.Add($msg)
            }
        }
    }

    return [pscustomobject]@{
        Ready    = ($failures.Count -eq 0)
        Failures = @($failures)
        Warnings = @($warnings)
        Verifier = $verifier
    }
}

function Update-RelativeLink {
    <#
    .SYNOPSIS
        Refaz os links markdown relativos de um texto que muda de pasta. Só mexe no link que resolvia na
        pasta antiga e deixaria de resolver na nova: externo, âncora pura, placeholder (`<FEATURE>`), link já
        quebrado e o que está dentro de cerca de código ficam como estão.
    .PARAMETER Moved
        Caminho completo antigo -> novo, dos arquivos que mudam junto.
    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$FromDir,
        [Parameter(Mandatory)][string]$ToDir,
        [hashtable]$Moved = @{}
    )
    $fence = $false
    $out = foreach ($line in ($Text -split '(?<=\n)')) {
        if ($line -match '^\s*(```|~~~)') { $fence = -not $fence; $line; continue }
        if ($fence) { $line; continue }
        # De trás para a frente: trocar um link não desloca a posição dos que faltam.
        foreach ($m in @([regex]::Matches($line, '(?<=\]\()[^)\s]+') | Sort-Object Index -Descending)) {
            if ($m.Value -match '^([a-z][a-z0-9+.-]*:|#|/|\\)' -or $m.Value -match '[<>]') { continue }
            $path, $anchor = $m.Value -split '#', 2
            $rel = [uri]::UnescapeDataString($path)
            $old = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($FromDir, $rel))
            $new = if ($Moved.ContainsKey($old)) { $Moved[$old] } elseif (Test-Path -LiteralPath $old) { $old } else { continue }
            if ([System.IO.Path]::GetFullPath([System.IO.Path]::Combine($ToDir, $rel)) -eq $new) { continue }
            $link = [System.IO.Path]::GetRelativePath($ToDir, $new).Replace('\', '/').Replace(' ', '%20')
            if ($anchor) { $link += "#$anchor" }
            $line = $line.Remove($m.Index, $m.Length).Insert($m.Index, $link)
        }
        $line
    }
    return (@($out) -join '')
}

function Move-FeatureToArchive {
    <#
    .SYNOPSIS
        Move `features/{BRAINSTORM,DEFINE,DESIGN}_<FEATURE>.md` e todos os BUILD_REPORT da feature para
        `.claude/sdd/archive/<FEATURE>/`, com os links relativos corrigidos. Se algum destino já existe,
        lança antes de mover qualquer arquivo.
    .OUTPUTS
        [string[]] caminhos novos (vazio = nada a mover)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Feature
    )
    $sdd  = Join-Path (Resolve-Path -LiteralPath $Root).ProviderPath '.claude' 'sdd'
    $dest = Join-Path $sdd 'archive' $Feature
    $docs = @('BRAINSTORM', 'DEFINE', 'DESIGN' | ForEach-Object { Join-Path $sdd 'features' "${_}_$Feature.md" } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    $docs += @(Get-FeatureBuildReports -Root $Root -Feature $Feature | ForEach-Object { (Resolve-Path -LiteralPath $_).ProviderPath })
    if ($docs.Count -eq 0) { return @() }

    $moved = @{}
    foreach ($d in $docs) { $moved[$d] = Join-Path $dest (Split-Path -Leaf $d) }
    $busy = @($moved.Values | Where-Object { Test-Path -LiteralPath $_ })
    if ($busy.Count -gt 0) { throw "já existe em archive/${Feature}: $(($busy | ForEach-Object { Split-Path -Leaf $_ }) -join ', '). Nada foi movido." }

    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    foreach ($d in $docs) {
        $bytes = [System.IO.File]::ReadAllBytes($d)
        $bom   = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $text  = [System.IO.File]::ReadAllText($d)
        $fixed = Update-RelativeLink -Text $text -FromDir (Split-Path -Parent $d) -ToDir $dest -Moved $moved
        Move-Item -LiteralPath $d -Destination $moved[$d]
        if ($fixed -cne $text) { [System.IO.File]::WriteAllText($moved[$d], $fixed, [System.Text.UTF8Encoding]::new($bom)) }
        $moved[$d]
    }
}
