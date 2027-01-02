<#
.SYNOPSIS
    Driver one-shot de ressincronização dos artefatos DERIVADOS do scaffold (auto-resync) —
    regenera AGENT_MAP.md + kb/_index.yaml + docs/_index.md + sdd/archive/_index.md
    numa chamada.

.DESCRIPTION
    Fecha estruturalmente o drift dos artefatos derivados: adicionar um agente/skill/entrada de KB
    (pela curadoria OU à mão) deixa o mapa e o índice da KB stale. Este driver é a FONTE
    ÚNICA da regeneração — usado tanto na CRIAÇÃO (/audit-agents · /train-kb · /skill-gap) quanto
    pelo /sync-context (G4). Reusa os geradores que JÁ existem (zero reimplementação):
      Build-AgentMap e Build-KbIndex (sync-context.ps1) · Get-AgentInventory/Get-KbInventory
      (agent-lint.ps1 / kb-lint.ps1).

    Dois modos:
      -Check : gera cada artefato EM MEMÓRIA, compara com o commitado (normalizado p/ LF) e devolve
               um [DriftResult] por artefato. NÃO escreve (0 bytes).
      -Write : escreve só os artefatos divergentes (UTF-8 sem BOM, LF). Idempotente — 2× = mesmos bytes.

    Determinismo: os geradores são byte-determinísticos (ordenação estável, sem timestamp, LF) — é o
    que permite a comparação por string (e o staleness-lint em resync-lint.ps1 não dar falso-positivo).

    Funções puras (Get-ResyncPlan) + I/O fino (Get-ResyncContent, Invoke-Resync).
#>

Set-StrictMode -Version Latest

# Reusa os geradores existentes (bibliotecas; sem auto-run no carregamento).
# Ordem fixa; colisão de nome coberta por smoke no Pester.
. (Join-Path $PSScriptRoot 'agent-lint.ps1')     # Get-AgentInventory
. (Join-Path $PSScriptRoot 'kb-lint.ps1')        # Get-KbInventory
. (Join-Path $PSScriptRoot 'sync-context.ps1')   # Build-AgentMap, Build-KbIndex

function Get-ResyncDocsDir {
    # PURA. docs/ é IRMÃO de .claude/ (raiz do projeto), não filho — daí o Split-Path do pai.
    # '-ClaudeDir .claude' (relativo, rodado da raiz) não tem pai: o Split-Path devolve '' e o
    # Join-Path lançaria. Pai vazio = o cwd.
    param([Parameter(Mandatory)][string]$ClaudeDir)
    $parent = Split-Path -Parent $ClaudeDir
    if (-not $parent) { $parent = '.' }
    return (Join-Path $parent 'docs')
}

function Test-ForeignIndex {
    # Read-only. Este índice é do time (o projeto já o tinha antes do scaffold)? O nosso sempre se declara
    # gerado; o dele não é reescrito.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $texto = [string](Get-Content -LiteralPath $Path -Raw)
    return -not [string]::IsNullOrWhiteSpace($texto) -and $texto -notmatch 'sync-context'
}

function Get-ResyncPlan {
    <#
    .SYNOPSIS  Dado o diretório .claude, devolve os alvos derivados { Key; Paths }.
               Fonte ÚNICA dos caminhos (evita 3 paths hardcoded espalhados). Sem o índice que é do time
               (Test-ForeignIndex).
    .OUTPUTS   [pscustomobject[]] — Key ∈ {map, kb-index, docs-index, archive-index}; um caminho em cada.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ClaudeDir)

    $agents = Join-Path $ClaudeDir 'agents'
    $kb     = Join-Path $ClaudeDir 'kb'
    $docs   = Get-ResyncDocsDir -ClaudeDir $ClaudeDir
    $todos = @(
        [pscustomobject]@{ Key = 'map';        Paths = @((Join-Path $agents 'AGENT_MAP.md')) }
        [pscustomobject]@{ Key = 'kb-index';   Paths = @((Join-Path $kb '_index.yaml')) }
        [pscustomobject]@{ Key = 'docs-index'; Paths = @((Join-Path $docs '_index.md')) }
        # O catálogo do archive (uma linha por feature): o que a busca por significado lê primeiro
        # (postures/semantic-search.md).
        [pscustomobject]@{ Key = 'archive-index'; Paths = @((Join-Path (Join-Path $ClaudeDir 'sdd/archive') '_index.md')) }
    )
    return @($todos | Where-Object { -not (Test-ForeignIndex -Path $_.Paths[0]) })
}

function Get-ResyncContent {
    <#
    .SYNOPSIS  I/O: lê os inventários e GERA o conteúdo (LF) de cada artefato em memória — não escreve.
    .OUTPUTS   [hashtable] Path -> conteúdo gerado (string). As chaves são EXATAMENTE os Paths do plano.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ClaudeDir)

    $agentsDir = Join-Path $ClaudeDir 'agents'
    $kbDir     = Join-Path $ClaudeDir 'kb'
    $cmdDir    = Join-Path $ClaudeDir 'commands'
    $docsDir   = Get-ResyncDocsDir -ClaudeDir $ClaudeDir

    $agents = @(Get-AgentInventory -Dir $agentsDir)
    # Arestas connects_to p/ o AGENT_MAP (H3): lê o frontmatter de cada agente (Read-AgentFrontmatter/
    # ConvertFrom-InlineList vêm do agent-lint, já dot-sourced). Build-AgentMap só desenha entre nós existentes.
    $connections = @{}
    foreach ($a in @($agents | Where-Object { $_.Name })) {
        $fm = Read-AgentFrontmatter -Path $a.Path
        if ($fm -and $fm.Contains('connects_to') -and -not [string]::IsNullOrWhiteSpace($fm['connects_to'])) {
            $connections[$a.Name] = @(ConvertFrom-InlineList -Value $fm['connects_to'])
        }
    }
    $cmds   = @(if (Test-Path -LiteralPath $cmdDir -PathType Container) {
            Get-ChildItem -LiteralPath $cmdDir -Filter '*.md' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName }
        })
    $kb     = @(Get-KbInventory -Dir $kbDir)
    $docs   = @(Get-DocsInventory -DocsDir $docsDir)
    $archive = @(Get-ArchiveInventory -ArchiveDir (Join-Path $ClaudeDir 'sdd/archive'))

    $content = @{}
    foreach ($t in @(Get-ResyncPlan -ClaudeDir $ClaudeDir)) {
        $content[$t.Paths[0]] = switch ($t.Key) {
            'map'           { Build-AgentMap -Agents $agents -Commands @($cmds) -Connections $connections }
            'kb-index'      { Build-KbIndex -Entries @($kb) }
            'docs-index'    { Build-DocsIndex -Docs $docs }
            'archive-index' { Build-ArchiveIndex -Entries $archive }
        }
    }
    return $content
}

function Invoke-Resync {
    <#
    .SYNOPSIS  Driver: -Check (computa drift, não escreve) ou -Write (regenera os divergentes).
    .OUTPUTS   [pscustomobject[]] de DriftResult @{ Key; Paths; InSync; Reason }.
               Reason ∈ {'', 'content-drift', 'missing-on-disk'}. Default = -Check (seguro).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ClaudeDir,
        [switch]$Check,
        [switch]$Write
    )

    # -Check (default, read-only) e -Write são mutuamente exclusivos; -Check é explícito p/ simetria de API.
    if ($Check -and $Write) { throw 'Invoke-Resync: use -Check OU -Write, não ambos.' }

    if (-not (Test-Path -LiteralPath $ClaudeDir -PathType Container)) {
        return @([pscustomobject]@{ Key = '_dir'; Paths = @($ClaudeDir); InSync = $false; Reason = 'missing-claudedir' })
    }

    $plan    = Get-ResyncPlan -ClaudeDir $ClaudeDir
    $content = Get-ResyncContent -ClaudeDir $ClaudeDir

    $drift = foreach ($t in $plan) {
        $inSync = $true
        $reason = ''
        foreach ($p in $t.Paths) {
            $gen = [string]$content[$p]
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
                $inSync = $false; $reason = 'missing-on-disk'; continue
            }
            $disk = (Get-Content -LiteralPath $p -Raw -ErrorAction SilentlyContinue) -replace "`r`n", "`n"
            if ($disk -ne $gen) { $inSync = $false; if (-not $reason) { $reason = 'content-drift' } }
        }
        [pscustomobject]@{ Key = $t.Key; Paths = $t.Paths; InSync = $inSync; Reason = $reason }
    }
    $drift = @($drift)

    if ($Write) {
        $enc = [System.Text.UTF8Encoding]::new($false)   # UTF-8 sem BOM (= Invoke-GraphExport)
        foreach ($d in @($drift | Where-Object { -not $_.InSync })) {
            foreach ($p in $d.Paths) {
                # A comparação acima resolve $p pela location do PowerShell; o WriteAllText (.NET), pelo
                # diretório do processo. Com -ClaudeDir relativo e os dois diferentes, a escrita iria para
                # fora do projeto. Resolver aqui alinha os dois.
                $abs = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)
                $dir = Split-Path -Parent $abs
                if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
                    New-Item -ItemType Directory -Path $dir -Force | Out-Null
                }
                [System.IO.File]::WriteAllText($abs, [string]$content[$p], $enc)
            }
        }
    }

    return $drift
}
