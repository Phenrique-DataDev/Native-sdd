<#
.SYNOPSIS
    Grafo do projeto (agentes, skills, KB, domínios) lido dos arquivos, sob demanda.

.DESCRIPTION
    A ligação mora em cada agente (`connects_to`, `skills`, `skills_used`) e em cada entrada de KB; nada
    aqui é gravado no projeto. Duas saídas, as duas opt-in e fora do git:
      - graph.html   : página interativa, um arquivo só, abre offline (tools/graph-view.html é o molde)
      - graph.cypher : dump idempotente (CONSTRAINT + MERGE) para quem quiser importar no neo4j

    O graph.json versionado saiu em 2026-12-31: em 1.102 transcripts ninguém o consultou, e tudo que ele
    trazia já estava no frontmatter dos agentes e no kb/_index.yaml.

    Reusa o parser do agent-lint (Read-AgentFrontmatter, ConvertFrom-InlineList). Funções puras + um
    driver de I/O fino.
#>

Set-StrictMode -Version Latest

# Reusa parsers/inventários que JÁ existem (bibliotecas, sem auto-run — os Tests.ps1 já as dot-sourceiam).
# D-005: ordem fixa; nenhum auto-run no carregamento; colisão de nome coberta por smoke no Pester.
. (Join-Path $PSScriptRoot 'agent-lint.ps1')     # Read-AgentFrontmatter, ConvertFrom-InlineList, New-AgentFinding
. (Join-Path $PSScriptRoot 'kb-lint.ps1')        # Read-KbFrontmatter
. (Join-Path $PSScriptRoot 'update-skills.ps1')  # Get-SkillInventory
. (Join-Path $PSScriptRoot 'skill-gap.ps1')      # Get-DeclaredSkills

function Get-AgentGraph {
    <#
    .SYNOPSIS  Constrói (puro) o property-graph dos agentes de um diretório.
    .OUTPUTS   [pscustomobject] @{ Nodes = [pscustomobject[]]; Edges = [pscustomobject[]] }
               Node = @{ Id; Type='Agent'; Role; Description }
               Edge = @{ From; To; Type='CONNECTS_TO' }   (ordenados p/ determinismo)
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir)

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        return [pscustomobject]@{ Nodes = @(); Edges = @() }
    }

    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()

    # Só agentes: ignora o mapa (AGENT_MAP.md) e auxiliares (_*.md) — mesma regra do Get-AgentInventory.
    $files = Get-ChildItem -LiteralPath $Dir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') }

    foreach ($f in $files) {
        $fm = Read-AgentFrontmatter -Path $f.FullName
        if ($null -eq $fm) { continue }
        $name = if ($fm.Contains('name')) { $fm['name'] } else { $null }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }

        $role = if ($fm.Contains('role')) { [string]$fm['role'] } else { '' }
        $desc = if ($fm.Contains('description')) { [string]$fm['description'] } else { '' }
        $nodes.Add([pscustomobject]@{ Id = $name; Type = 'Agent'; Role = $role; Description = $desc })

        if ($fm.Contains('connects_to')) {
            foreach ($t in (ConvertFrom-InlineList -Value $fm['connects_to'])) {
                $edges.Add([pscustomobject]@{ From = $name; To = $t; Type = 'CONNECTS_TO' })
            }
        }
    }

    return [pscustomobject]@{
        Nodes = @($nodes | Sort-Object Id)
        Edges = @($edges | Sort-Object From, To)
    }
}

function Get-HubGraph {
    <#
    .SYNOPSIS  Grafo dos agentes + o HUB (modo MAX) como nó de 1ª classe (H7, contrato de hub).
    .DESCRIPTION
        Estende Get-AgentGraph com:
          - um nó :Hub (Id=$HubId) — o orquestrador-mestre do modo MAX;
          - uma aresta DEDICADA :ORCHESTRATES do hub p/ CADA agente (distinta do peer :CONNECTS_TO).
        Esse é o "contrato de hub exclusivo": qualquer agente que seja nó válido do grafo
        (role + connects_to, o que o agent-lint exige) AUTO-ADERE — a aresta é gerada p/ ele
        sem editar lista. Adicionar um agente (base ou de domínio via /audit-agents) = o hub o
        alcança. Base pronta p/ o neo4j (H4): o nó :Hub + :ORCHESTRATES exportam p/ graph.cypher.
    .OUTPUTS   [pscustomobject] @{ Nodes; Edges }  (mesmo formato de Get-AgentGraph)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Dir,
        [string]$HubId = 'max'
    )

    $base  = Get-AgentGraph -Dir $Dir
    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()

    # Hub como nó de 1ª classe (label :Hub, distinto de :Agent).
    $nodes.Add([pscustomobject]@{ Id = $HubId; Type = 'Hub'; Role = 'orchestrator-hub'; Description = 'Modo MAX — hub orquestrador-mestre do grafo de agentes (H7)' })

    foreach ($n in @($base.Nodes)) {
        $nodes.Add($n)
        # Aresta dedicada hub -> agente (não liga o hub a si mesmo se houver colisão de nome).
        if ($n.Id -ne $HubId) {
            $edges.Add([pscustomobject]@{ From = $HubId; To = $n.Id; Type = 'ORCHESTRATES' })
        }
    }
    # Preserva as arestas peer :CONNECTS_TO entre experts.
    foreach ($e in @($base.Edges)) { $edges.Add($e) }

    return [pscustomobject]@{
        Nodes = @($nodes | Sort-Object Id)
        Edges = @($edges | Sort-Object From, To, Type)
    }
}

function Test-HubReachability {
    <#
    .SYNOPSIS  Verifica (puro) que o hub alcança TODOS os agentes do grafo (0 órfão).
    .OUTPUTS   [pscustomobject] @{ Reached=[string[]]; Orphans=[string[]] }
               Orphans = agentes :Agent SEM aresta :ORCHESTRATES vinda do hub. Deve ser @().
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Graph,
        [string]$HubId = 'max'
    )
    $agents = @(@($Graph.Nodes) | Where-Object { $_.Type -eq 'Agent' } | ForEach-Object { $_.Id })
    $reachedTo = @(@($Graph.Edges) |
        Where-Object { $_.From -eq $HubId -and $_.Type -eq 'ORCHESTRATES' } |
        ForEach-Object { $_.To })

    return [pscustomobject]@{
        Reached = @($agents | Where-Object { $_ -in $reachedTo } | Sort-Object)
        Orphans = @($agents | Where-Object { $_ -notin $reachedTo } | Sort-Object)
    }
}

function ConvertTo-GraphCypher {
    <#
    .SYNOPSIS  Serializa o grafo como dump Cypher IDEMPOTENTE (CONSTRAINT IF NOT EXISTS + MERGE + SET) p/ neo4j.
    .DESCRIPTION
        Carga re-executável (`cypher-shell < graph.cypher` 2× não duplica), alinhada à doc atual do Cypher:
        (1) uma uniqueness constraint por label (acelera o MATCH/MERGE e garante identidade);
        (2) nós via MERGE pela identidade (name) + SET das propriedades;
        (3) arestas via MERGE (MATCH agnóstico de label por name).
    .OUTPUTS   [string]  (uma instrução por linha; aspas simples escapadas)
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Graph)

    $esc = { param($s) ([string]$s).Replace('\', '\\').Replace("'", "\'") }
    $out = [System.Collections.Generic.List[string]]::new()

    # (1) Constraints de unicidade por label (IF NOT EXISTS = idempotente). Ordem estável por label.
    foreach ($t in @(@($Graph.Nodes).Type | Sort-Object -Unique)) {
        $out.Add("CREATE CONSTRAINT node_$($t.ToLowerInvariant())_name IF NOT EXISTS FOR (n:$t) REQUIRE n.name IS UNIQUE;")
    }

    # (2) Nós: MERGE pela identidade (name) — re-rodar não duplica; SET aplica role/description/extras.
    foreach ($n in @($Graph.Nodes)) {
        # Label = Type do nó (Agent | Hub | KbEntry | Skill | Domain | Feature). role/description SEMPRE
        # no SET; props extras (Layer/Domain/ContentType/Status/Scope…) em ordem de definição, só não-vazias.
        $sets = [System.Collections.Generic.List[string]]::new()
        $sets.Add("n.role = '$(& $esc $n.Role)'")
        $sets.Add("n.description = '$(& $esc $n.Description)'")
        foreach ($p in $n.PSObject.Properties) {
            if ($p.Name -in @('Id', 'Type', 'Role', 'Description')) { continue }
            if ([string]::IsNullOrEmpty([string]$p.Value)) { continue }
            $sets.Add("n.$($p.Name.ToLowerInvariant()) = '$(& $esc $p.Value)'")
        }
        $out.Add("MERGE (n:$($n.Type) {name: '$(& $esc $n.Id)'}) SET $($sets -join ', ');")
    }
    # (3) Arestas: MATCH agnóstico de label (por name) p/ casar :Agent e :Hub; MERGE não duplica a aresta.
    foreach ($e in @($Graph.Edges)) {
        $from = & $esc $e.From; $to = & $esc $e.To
        $out.Add("MATCH (a {name: '$from'}), (b {name: '$to'}) MERGE (a)-[:$($e.Type)]->(b);")
    }
    return ($out -join "`n")
}

function Get-GraphNodeDetail {
    <#
    .SYNOPSIS  Caminho e descrição de cada nó que tem arquivo, para a ficha do graph.html.
    .DESCRIPTION
        O grafo guarda só o que liga os nós. A descrição da skill está no SKILL.md e a da entrada de KB é o
        título dela; ler isso aqui evita mudar os nós que o Cypher também usa.
    .OUTPUTS   [hashtable] "Tipo:Id" -> @{ Path (relativo à raiz do projeto, com /); Description }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AgentsDir,
        [Parameter(Mandatory)][string]$KbDir,
        [Parameter(Mandatory)][string]$SkillsDir
    )
    $det = @{}
    if (-not (Test-Path -LiteralPath $AgentsDir -PathType Container)) { return $det }
    $root = Split-Path -Parent (Split-Path -Parent (Resolve-Path -LiteralPath $AgentsDir).Path)
    $rel = { param($p) ([System.IO.Path]::GetRelativePath($root, $p) -replace '\\', '/') }

    foreach ($f in @(Get-ChildItem -LiteralPath $AgentsDir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue)) {
        if ($f.Name -eq 'AGENT_MAP.md' -or $f.Name.StartsWith('_')) { continue }
        $fm = Read-AgentFrontmatter -Path $f.FullName
        if ($fm -and $fm.Contains('name') -and $fm['name']) { $det["Agent:$($fm['name'])"] = @{ Path = (& $rel $f.FullName); Description = '' } }
    }
    if (Test-Path -LiteralPath $SkillsDir -PathType Container) {
        foreach ($d in @(Get-ChildItem -LiteralPath $SkillsDir -Directory -ErrorAction SilentlyContinue)) {
            $md = Join-Path $d.FullName 'SKILL.md'
            if (-not (Test-Path -LiteralPath $md -PathType Leaf)) { continue }
            $fm = Read-AgentFrontmatter -Path $md
            $desc = if ($fm -and $fm.Contains('description')) { [string]$fm['description'] } else { '' }
            $det["Skill:$($d.Name)"] = @{ Path = (& $rel $md); Description = $desc }
        }
    }
    if (Test-Path -LiteralPath $KbDir -PathType Container) {
        foreach ($f in @(Get-KbEntryFile -Dir $KbDir)) {
            $fm = Read-KbFrontmatter -Path $f.FullName
            if ($null -eq $fm -or -not $fm.Contains('id') -or -not $fm['id']) { continue }
            $h1 = Get-Content -LiteralPath $f.FullName -Encoding utf8 | Where-Object { $_ -match '^#\s+(.+?)\s*$' } | Select-Object -First 1
            $det["KbEntry:$($fm['id'])"] = @{ Path = (& $rel $f.FullName); Description = $(if ($h1) { $h1 -replace '^#\s+', '' } else { '' }) }
        }
    }
    return $det
}

function ConvertTo-GraphHtml {
    <#
    .SYNOPSIS  Grafo -> página HTML interativa, num arquivo só, sem rede (molde: tools/graph-view.html).
    .DESCRIPTION
        Aqui só se montam os dados; layout e interação moram no molde. O nó é identificado por "Tipo:Id":
        um domínio e um agente podem ter o mesmo nome, e pelo id puro um engoliria o outro. Ponta de aresta
        sem nó correspondente vira 'Unknown' (referência quebrada), em vez de sumir.
    .OUTPUTS   [string]  (HTML; LF)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Graph,
        [string]$Title = 'projeto',
        [hashtable]$Details = @{},
        [string]$TemplatePath = (Join-Path $PSScriptRoot 'graph-view.html')
    )

    $byId = @{}
    $nodes = [System.Collections.Generic.List[object]]::new()
    foreach ($n in @($Graph.Nodes)) {
        $key = "$($n.Type):$($n.Id)"
        if (-not $byId.ContainsKey([string]$n.Id)) { $byId[[string]$n.Id] = [System.Collections.Generic.List[string]]::new() }
        $byId[[string]$n.Id].Add([string]$n.Type)
        $det = if ($Details.ContainsKey($key)) { $Details[$key] } else { @{ Path = ''; Description = '' } }
        $meta = [ordered]@{}
        foreach ($p in $n.PSObject.Properties) {
            if ($p.Name -notin @('Id', 'Type', 'Role', 'Description') -and -not [string]::IsNullOrEmpty([string]$p.Value)) { $meta[$p.Name] = [string]$p.Value }
        }
        $nodes.Add([ordered]@{
                key = $key; id = [string]$n.Id; type = [string]$n.Type; role = [string]$n.Role
                desc = $(if ($n.Description) { [string]$n.Description } else { [string]$det.Description })
                path = [string]$det.Path; meta = $meta
            })
    }

    # Tipo esperado em cada ponta, para desempatar id repetido entre tipos.
    $ends = @{
        CONNECTS_TO  = @(@('Agent'), @('Agent'));             ORCHESTRATES = @(@('Hub'), @('Agent'))
        USES_SKILL   = @(@('Agent'), @('Skill'));             PRESUPPOSES  = @(@('Domain'), @('Skill'))
        IN_DOMAIN    = @(@('KbEntry', 'Agent'), @('Domain')); PROMOTED_FROM = @(@('KbEntry'), @('Feature'))
        RELATED_TO   = @(@('KbEntry'), @('KbEntry'));         CONSOLIDATES = @(@('KbEntry'), @('KbEntry'))
        SUPERSEDES   = @(@('KbEntry'), @('KbEntry'))
    }
    $unknown = @{}
    $resolve = {
        param([string]$Id, [string]$EdgeType, [int]$End)
        $types = if ($byId.ContainsKey($Id)) { @($byId[$Id]) } else { @() }
        $want = if ($ends.ContainsKey($EdgeType)) { @($ends[$EdgeType][$End]) } else { $types }
        foreach ($t in $want) { if ($t -in $types) { return "${t}:$Id" } }
        if (-not $unknown.ContainsKey($Id)) {
            $unknown[$Id] = $true
            $nodes.Add([ordered]@{ key = "Unknown:$Id"; id = $Id; type = 'Unknown'; role = ''; desc = ''; path = ''; meta = [ordered]@{} })
        }
        return "Unknown:$Id"
    }
    # `IN_DOMAIN` sai de agente e de KB: a KB guarda o próprio domínio, então ele diz de quem é a aresta.
    $kbDomain = @{}
    foreach ($n in @($Graph.Nodes | Where-Object { $_.Type -eq 'KbEntry' })) { $kbDomain["$($n.Id)|$($n.PSObject.Properties['Domain']?.Value)"] = $true }
    $edges = @(foreach ($e in @($Graph.Edges)) {
            $from = if ($e.Type -eq 'IN_DOMAIN' -and -not $kbDomain.ContainsKey("$($e.From)|$($e.To)") -and $byId.ContainsKey([string]$e.From) -and 'Agent' -in $byId[[string]$e.From]) { "Agent:$($e.From)" }
            else { & $resolve ([string]$e.From) ([string]$e.Type) 0 }
            [ordered]@{ from = $from; to = (& $resolve ([string]$e.To) ([string]$e.Type) 1); type = [string]$e.Type }
        })

    # EscapeHtml: descrição vem de arquivo do projeto, e um "</script>" nela fecharia o bloco de dados.
    $json = ConvertTo-Json -InputObject ([ordered]@{ title = $Title; nodes = @($nodes); edges = $edges }) -Depth 6 -Compress -EscapeHandling EscapeHtml
    $html = [System.IO.File]::ReadAllText($TemplatePath)
    $html = $html.Replace('__TITLE__', [System.Net.WebUtility]::HtmlEncode($Title)).Replace('__DATA__', $json)
    return ($html -replace "`r`n", "`n")
}

function Get-KbGraph {
    <#
    .SYNOPSIS  Property-graph (puro) das entradas de KB — a "base do cérebro" (H9, Base 1).
    .DESCRIPTION
        Reusa Read-KbFrontmatter (kb-lint) — zero parser novo. Nós :KbEntry (id/layer/domain/
        content_type/status) + arestas :RELATED_TO (related), :CONSOLIDATES, :SUPERSEDES,
        :PROMOTED_FROM (→ :Feature), :IN_DOMAIN (→ :Domain). O que é entrada de KB vem de
        Get-KbEntryFile (kb-lint) — MESMA fonte única do lint/inventário/check, nunca uma cópia
        do filtro (era assim que um backup em _lessons/ virava nó duplicado aqui e invisível lá).
    .OUTPUTS   [pscustomobject] @{ Nodes; Edges }  (ordenados, determinístico)
    #>
    [CmdletBinding()]
    param([string]$Dir = (Join-Path '.claude' 'kb'))

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        return [pscustomobject]@{ Nodes = @(); Edges = @() }
    }
    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()

    $files = Get-KbEntryFile -Dir $Dir

    foreach ($f in $files) {
        $fm = Read-KbFrontmatter -Path $f.FullName
        if ($null -eq $fm) { continue }
        $id = if ($fm.Contains('id')) { [string]$fm['id'] } else { $null }
        if ([string]::IsNullOrWhiteSpace($id)) { continue }

        $domain = if ($fm.Contains('domain')) { [string]$fm['domain'] } else { '' }
        $nodes.Add([pscustomobject]@{
                Id          = $id
                Type        = 'KbEntry'
                Role        = ''
                Description = ''
                Layer       = if ($fm.Contains('layer')) { [string]$fm['layer'] } else { '' }
                Domain      = $domain
                ContentType = if ($fm.Contains('content_type')) { [string]$fm['content_type'] } else { '' }
                Status      = if ($fm.Contains('status')) { [string]$fm['status'] } else { '' }
            })

        if (-not [string]::IsNullOrWhiteSpace($domain)) {
            $edges.Add([pscustomobject]@{ From = $id; To = $domain; Type = 'IN_DOMAIN' })
        }
        foreach ($map in @(
                @{ Key = 'related'; Edge = 'RELATED_TO' },
                @{ Key = 'consolidates'; Edge = 'CONSOLIDATES' },
                @{ Key = 'supersedes'; Edge = 'SUPERSEDES' },
                @{ Key = 'promoted_from'; Edge = 'PROMOTED_FROM' }
            )) {
            if ($fm.Contains($map.Key)) {
                foreach ($t in (ConvertFrom-InlineList -Value $fm[$map.Key])) {
                    $edges.Add([pscustomobject]@{ From = $id; To = $t; Type = $map.Edge })
                }
            }
        }
    }
    return [pscustomobject]@{
        Nodes = @($nodes | Sort-Object Id)
        Edges = @($edges | Sort-Object From, To, Type)
    }
}

function Get-SkillGraph {
    <#
    .SYNOPSIS  Property-graph (puro) das skills (H9, Base 2). Nós :Skill + arestas :PRESUPPOSES.
    .DESCRIPTION
        Reusa Get-SkillInventory (I1) e Get-DeclaredSkills (skill-gap). Default = project-scope
        (determinístico/portável p/ o artefato commitado); -IncludeGlobal soma ~/.claude/skills
        (visão local, NÃO versionar). Skill pressuposta por onda mas ausente do inventário vira nó
        :Skill status='needed' (torna o gap visível, sem dangling).
    .OUTPUTS   [pscustomobject] @{ Nodes; Edges }
    #>
    [CmdletBinding()]
    param(
        [string]$Dir = (Join-Path '.claude' 'skills'),
        [string]$WavesRoot = (Join-Path (Join-Path '.claude' 'kb') '_waves'),
        [switch]$IncludeGlobal,
        [string]$GlobalRoot
    )
    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()
    $seen = @{}

    $gRoot = if ($IncludeGlobal) {
        if ($GlobalRoot) { $GlobalRoot } else { Join-Path $HOME (Join-Path '.claude' 'skills') }
    } else { $null }

    foreach ($s in (Get-SkillInventory -ProjectRoot $Dir -GlobalRoot $gRoot)) {
        if ($seen.ContainsKey($s.Name)) { continue }
        $seen[$s.Name] = $true
        $nodes.Add([pscustomobject]@{
                Id = $s.Name; Type = 'Skill'; Role = ''; Description = ''
                Scope = $s.Scope; Status = if ($s.HasManifest) { 'valid' } else { 'scaffolded' }
            })
    }

    foreach ($d in (Get-DeclaredSkills -WavesRoot $WavesRoot)) {
        $domain = $d.Wave -replace '^\d+-[^-]+-', ''   # <NN>-<camada>-<domínio> → domínio
        $edges.Add([pscustomobject]@{ From = $domain; To = $d.Skill; Type = 'PRESUPPOSES' })
        if (-not $seen.ContainsKey($d.Skill)) {
            $seen[$d.Skill] = $true
            $nodes.Add([pscustomobject]@{
                    Id = $d.Skill; Type = 'Skill'; Role = ''; Description = ''
                    Scope = ''; Status = 'needed'
                })
        }
    }
    return [pscustomobject]@{
        Nodes = @($nodes | Sort-Object Id)
        Edges = @($edges | Sort-Object From, To, Type)
    }
}

function Get-AgentSkillLinks {
    <#
    .SYNOPSIS  (puro) Mapeia cada agente → seu domínio (pela PASTA domain/<d>/) e seu skills_used.
    .DESCRIPTION
        D-001: o domínio do agente é estrutural (1º segmento sob domain/); base agents (top-level) =
        universais (Domain=$null). skills_used (opcional) é o override do elo híbrido agente↔skill.
    .OUTPUTS   [pscustomobject[]] @{ Name; Domain; SkillsUsed }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir)

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }
    $root = (Resolve-Path -LiteralPath $Dir).Path.TrimEnd('\', '/')
    $out = [System.Collections.Generic.List[object]]::new()

    $files = Get-ChildItem -LiteralPath $Dir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') }
    foreach ($f in $files) {
        $fm = Read-AgentFrontmatter -Path $f.FullName
        if ($null -eq $fm) { continue }
        $name = if ($fm.Contains('name')) { [string]$fm['name'] } else { $null }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }

        $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/')
        $domain = if ($rel -match '(^|[\\/])domain[\\/]([^\\/]+)[\\/]') { $Matches[2] } else { $null }
        # União dos DOIS campos, por semânticas distintas: `skills` é o campo OFICIAL do harness
        # (pré-carrega o conteúdo integral da skill no contexto do subagente — disparo determinístico,
        # só serve p/ skill interna, sempre presente); `skills_used` é metadado NOSSO (elo do grafo),
        # usado onde a skill é opcional/de terceiro e listá-la em `skills` geraria warning de skill
        # ausente. Para o grafo, ambos são a mesma aresta :USES_SKILL.
        $skills = @()
        foreach ($k in @('skills', 'skills_used')) {
            if ($fm.Contains($k) -and -not [string]::IsNullOrWhiteSpace($fm[$k])) {
                $skills += @(ConvertFrom-InlineList -Value $fm[$k])
            }
        }
        $skills = @($skills | Select-Object -Unique)
        $out.Add([pscustomobject]@{ Name = $name; Domain = $domain; SkillsUsed = $skills })
    }
    return @($out | Sort-Object Name)
}

function Get-UnifiedGraph {
    <#
    .SYNOPSIS  Funde Agent + KB + Skill num grafo multi-tipo, com :Domain como junção (H9).
    .DESCRIPTION
        Cria nós :Domain (união dedup), arestas :IN_DOMAIN (agente→domínio, pela pasta) e :USES_SKILL
        (HÍBRIDO: derivado Agente→Domínio→Skill via :PRESUPPOSES + override skills_used). Garante que
        todo alvo de skill exista como nó (0-dangling por construção). -WithHub acrescenta o hub (H7).
    .OUTPUTS   [pscustomobject] @{ Nodes; Edges }
    #>
    [CmdletBinding()]
    param(
        [string]$AgentsDir = (Join-Path '.claude' 'agents'),
        [string]$KbDir = (Join-Path '.claude' 'kb'),
        [string]$SkillsDir = (Join-Path '.claude' 'skills'),
        [string]$WavesRoot = (Join-Path (Join-Path '.claude' 'kb') '_waves'),
        [switch]$IncludeGlobal,
        [switch]$NoHub
    )
    # O HUB (orquestrador-mestre do MAX) é o ÁPICE PERMANENTE do grafo (decisão de produto): o líder sempre
    # orquestra os experts via :ORCHESTRATES; o MAX só amplifica esse hub que já está no grafo. -NoHub dá
    # a view só-pares (raro, p/ inspecionar a estrutura sem o ápice).
    $agentG = if ($NoHub) { Get-AgentGraph -Dir $AgentsDir } else { Get-HubGraph -Dir $AgentsDir }
    $kbG    = Get-KbGraph -Dir $KbDir
    $skillG = Get-SkillGraph -Dir $SkillsDir -WavesRoot $WavesRoot -IncludeGlobal:$IncludeGlobal
    $links  = Get-AgentSkillLinks -Dir $AgentsDir

    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()
    foreach ($n in @($agentG.Nodes)) { $nodes.Add($n) }
    foreach ($n in @($kbG.Nodes))    { $nodes.Add($n) }
    foreach ($n in @($skillG.Nodes)) { $nodes.Add($n) }
    foreach ($e in @($agentG.Edges)) { $edges.Add($e) }
    foreach ($e in @($kbG.Edges))    { $edges.Add($e) }
    foreach ($e in @($skillG.Edges)) { $edges.Add($e) }

    # Índice domínio → skills pressupostas (das arestas :PRESUPPOSES).
    $skillNames = @{}; foreach ($n in @($skillG.Nodes)) { $skillNames[$n.Id] = $true }
    $byDomain = @{}
    foreach ($e in @($skillG.Edges | Where-Object { $_.Type -eq 'PRESUPPOSES' })) {
        if (-not $byDomain.ContainsKey($e.From)) { $byDomain[$e.From] = [System.Collections.Generic.List[string]]::new() }
        $byDomain[$e.From].Add($e.To)
    }

    # Domínios = união (KB + agentes + ondas). Cria nós :Domain.
    $domains = @{}
    foreach ($n in @($kbG.Nodes)) { if ($n.Domain) { $domains[$n.Domain] = $true } }
    foreach ($k in $byDomain.Keys) { $domains[$k] = $true }
    foreach ($l in @($links)) { if ($l.Domain) { $domains[$l.Domain] = $true } }
    foreach ($d in @($domains.Keys)) {
        $nodes.Add([pscustomobject]@{ Id = $d; Type = 'Domain'; Role = ''; Description = '' })
    }

    # Elo híbrido agente↔skill + agente→domínio.
    $usesSeen = @{}
    foreach ($l in @($links)) {
        if ($l.Domain) {
            $edges.Add([pscustomobject]@{ From = $l.Name; To = $l.Domain; Type = 'IN_DOMAIN' })
            # (a) derivado: domínio pressupõe skill → agente usa skill
            if ($byDomain.ContainsKey($l.Domain)) {
                foreach ($sk in $byDomain[$l.Domain]) {
                    $key = "$($l.Name)|$sk"
                    if (-not $usesSeen.ContainsKey($key)) { $usesSeen[$key] = $true
                        $edges.Add([pscustomobject]@{ From = $l.Name; To = $sk; Type = 'USES_SKILL' })
                    }
                }
            }
        }
        # (b) override explícito: skills_used
        foreach ($sk in @($l.SkillsUsed)) {
            $key = "$($l.Name)|$sk"
            if (-not $usesSeen.ContainsKey($key)) { $usesSeen[$key] = $true
                $edges.Add([pscustomobject]@{ From = $l.Name; To = $sk; Type = 'USES_SKILL' })
            }
            if (-not $skillNames.ContainsKey($sk)) { $skillNames[$sk] = $true
                $nodes.Add([pscustomobject]@{ Id = $sk; Type = 'Skill'; Role = ''; Description = ''; Scope = ''; Status = 'referenced' })
            }
        }
    }
    # :Feature p/ alvos de :PROMOTED_FROM (entidades externas — features arquivadas; G7). Garante 0-dangling
    # dessas arestas. (related/consolidates/supersedes ESPELHAM refs cruzadas da KB — dangling lá é sinal de
    # higiene da KB, não defeito do grafo: candidato a um check do kb-lint, não fabricamos o nó.)
    $featSeen = @{}
    foreach ($e in @($edges | Where-Object { $_.Type -eq 'PROMOTED_FROM' })) {
        if (-not $featSeen.ContainsKey($e.To)) {
            $featSeen[$e.To] = $true
            $nodes.Add([pscustomobject]@{ Id = $e.To; Type = 'Feature'; Role = ''; Description = '' })
        }
    }

    return [pscustomobject]@{
        Nodes = @($nodes | Sort-Object Type, Id)
        Edges = @($edges | Sort-Object From, To, Type)
    }
}

function Invoke-GraphExport {
    <#
    .SYNOPSIS  Lê o projeto e grava o graph.html (padrão) e/ou o graph.cypher (-Cypher). Nada é versionado.
    .OUTPUTS   [pscustomobject] @{ Graph; HtmlPath; CypherPath }  ($null na saída não pedida)
    #>
    [CmdletBinding()]
    param(
        [string]$Dir = (Join-Path '.claude' 'agents'),
        [string]$OutDir = '',
        [string]$KbDir = '',
        [string]$SkillsDir = '',
        [string]$WavesRoot = '',
        [switch]$IncludeGlobal,
        [switch]$NoHub,
        [switch]$Html,
        [switch]$Cypher,
        [switch]$Open,
        [switch]$DryRun
    )

    if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = $Dir }
    # O WriteAllText (.NET) resolve caminho relativo pelo diretório do processo, que não acompanha o
    # Set-Location: sem isto o arquivo ia para outra pasta, ou falhava. Mesmo caso do Invoke-Resync.
    $OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
    # Irmãos de .claude/agents por default: .claude/kb, .claude/skills, .claude/kb/_waves.
    $claudeRoot = Split-Path -Parent $Dir
    if ([string]::IsNullOrWhiteSpace($KbDir))     { $KbDir     = Join-Path $claudeRoot 'kb' }
    if ([string]::IsNullOrWhiteSpace($SkillsDir)) { $SkillsDir = Join-Path $claudeRoot 'skills' }
    if ([string]::IsNullOrWhiteSpace($WavesRoot)) { $WavesRoot = Join-Path $KbDir '_waves' }

    $graph      = Get-UnifiedGraph -AgentsDir $Dir -KbDir $KbDir -SkillsDir $SkillsDir -WavesRoot $WavesRoot -IncludeGlobal:$IncludeGlobal -NoHub:$NoHub
    $wantHtml   = $Html -or $Open -or -not $Cypher
    $htmlPath   = if ($wantHtml) { Join-Path $OutDir 'graph.html' } else { $null }
    $cypherPath = if ($Cypher) { Join-Path $OutDir 'graph.cypher' } else { $null }
    $paths      = @(@($htmlPath, $cypherPath) | Where-Object { $_ })
    $resumo     = "$(@($graph.Nodes).Count) nós, $(@($graph.Edges).Count) arestas"
    $result     = [pscustomobject]@{ Graph = $graph; HtmlPath = $htmlPath; CypherPath = $cypherPath }

    if ($DryRun) {
        Write-Host "[DRY] $($paths -join ' + ') ($resumo)"
        return $result
    }

    if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
    $enc = [System.Text.UTF8Encoding]::new($false)
    if ($wantHtml) {
        $raiz = if (Test-Path -LiteralPath $Dir) { Split-Path -Parent (Split-Path -Parent (Resolve-Path -LiteralPath $Dir).Path) } else { '' }
        $nome = if ($raiz) { Split-Path -Leaf $raiz } else { 'projeto' }
        $det = Get-GraphNodeDetail -AgentsDir $Dir -KbDir $KbDir -SkillsDir $SkillsDir
        [System.IO.File]::WriteAllText($htmlPath, (ConvertTo-GraphHtml -Graph $graph -Title $nome -Details $det), $enc)
    }
    if ($Cypher) { [System.IO.File]::WriteAllText($cypherPath, (ConvertTo-GraphCypher -Graph $graph), $enc) }
    Write-Host "gerado: $($paths -join ' + ') ($resumo)"
    if ($Open) { Invoke-Item -LiteralPath $htmlPath }
    return $result
}
