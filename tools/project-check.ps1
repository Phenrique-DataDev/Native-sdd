<#
.SYNOPSIS
    project-check — parte determinística do /check: verifica a CONFORMIDADE dos
    artefatos `.claude/` CURADOS no projeto-alvo (KB, agentes de domínio, settings.json) e devolve
    um veredito agregado. Read-only.

.DESCRIPTION
    Funções PURAS/read-only, dot-sourceáveis e testáveis. **Reusa os lints existentes** (dot-source de
    `kb-lint.ps1`/`agent-lint.ps1`/`config-lint.ps1`) — NÃO reimplementa parsing de frontmatter/JSON:
      - KB     : Get-KbInventory (frontmatter por-entrada: Errors→error, OverBudget→warn — advisory/B7)
                 + Invoke-KbLint (relacional: dangling-related). Get-KbInventory NÃO roda no check.ps1
                 do framework (KB do scaffold é vazia) → o /check é a porta de execução dele no alvo.
      - AGENT  : Invoke-AgentLint (frontmatter + colisão + corpo + relacional, numa chamada).
      - CONFIG : Invoke-ConfigLint (forma/permissions amplo/regra de caminho ignorada pelo
                 harness/hook arriscado) sobre settings*.json.
      - SDD    : Invoke-SddLint (orphan-build-report + build-report-sem-mapa/-mapa-vazio) —
                 relatório de feature JÁ arquivada que ficou em `.claude/sdd/reports/`, o que faz o
                 /status reportar build aberto numa feature encerrada (backstop do passo 3 do
                 /sdd-ship); e BUILD_REPORT vivo sem a seção `## Não exercitado` preenchida.
      - LINK   : Invoke-LinkLint (broken-link) — link markdown RELATIVO apontando para arquivo que
                 não existe. Roda limpo num projeto recém-criado, nos dois perfis
                 (travado em `tools/tests/project-check.Tests.ps1`).
      - ENCODING: Get-EncodingFindings (no-bom-utf8 + bom-antes-do-frontmatter) — os três primeiros
                 bytes do arquivo. Só a DETECÇÃO: o `-Fix` escreve, e o /check é read-only; ele
                 aparece como próximo passo no commands/check.md. Sem git, `Get-EncodingLintTarget`
                 devolve lista VAZIA, igual a "projeto limpo"; por isso a seção sonda o git antes
                 (Test-GitEnumerable) e devolve `n/a`, nunca `ok`.
      - RULES  : Invoke-PathRulesLint (dead-glob, paths-unparsed, area-missing-in-list) — só as rules
                 de ÁREA, com `paths:` no frontmatter. O harness só as injeta quando o modelo LÊ um
                 arquivo casado, então um glob que não casa nada é rule que nunca chega, sem erro
                 visível. Tudo warn; sem rule de área → `n/a` (o `mvp` recém-criado).
      - SKILLS : Get-SkillShadowFindings — command com o mesmo nome de uma skill de usuário.

    Distinto do `tools/check.ps1` (runner do FRAMEWORK: PSScriptAnalyzer + todos os lints + Pester,
    roda no repo da metodologia). Aqui o alvo é um PROJETO scaffolded e o escopo são só os lints
    aplicáveis. Seção sem alvo (ex.: KB vazia) → 'n/a' (não falha). Veredito: error→issues,
    só-warn→warnings, senão ok.

    Compatível com PowerShell 7+.
#>

Set-StrictMode -Version Latest

# Reusa os lints aplicáveis ao alvo. Cada *-lint.ps1 só define funções (sem side-effects no boot).
# `link-lint.ps1` dot-sourceia `pii-lint.ps1` por conta própria (Select-NotGitIgnored, fonte única).
foreach ($dep in @('kb-lint.ps1', 'agent-lint.ps1', 'config-lint.ps1', 'sdd-lint.ps1', 'link-lint.ps1', 'encoding-lint.ps1', 'path-rules-lint.ps1')) {
    $p = Join-Path $PSScriptRoot $dep
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
        throw "project-check.ps1 requer tools/$dep (não encontrado em $p)."
    }
    . $p
}

# --- PURA: finding uniforme (mesmo shape de New-KbFinding/New-AgentFinding/New-ConfigFinding) -----
function New-CheckFinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('error', 'warn')][string]$Severity,
        [Parameter(Mandatory)][string]$Rule,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Message
    )
    [pscustomobject]@{ Rule = $Rule; Severity = $Severity; Path = $Path; Message = $Message }
}

# --- PURA: Get-KbInventory[] -> finding[] (Errors=>error, OverBudget=>warn advisory/B7, D-003) -----
function ConvertFrom-KbInventory {
    <#
    .SYNOPSIS  Converte o inventário da KB no shape de finding do /check.
    .OUTPUTS   finding[] (vazio = todas as entradas válidas e dentro do budget)
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Inventory)

    $findings = [System.Collections.Generic.List[object]]::new()
    foreach ($e in $Inventory) {
        $src = if ($e.PSObject.Properties['Path'] -and $e.Path) { [string]$e.Path } else { '<kb>' }
        if ($e.PSObject.Properties['Valid'] -and -not $e.Valid) {
            foreach ($msg in @($e.Errors)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$msg)) {
                    $findings.Add((New-CheckFinding -Severity error -Rule 'frontmatter' -Path $src -Message ([string]$msg)))
                }
            }
        }
        # OverBudget é ADVISORY (B7: educar, não barrar) -> warn, nunca error (D-003).
        if ($e.PSObject.Properties['OverBudget'] -and $e.OverBudget) {
            $findings.Add((New-CheckFinding -Severity warn -Rule 'over-budget' -Path $src `
                        -Message 'entrada acima do orçamento de tamanho sugerido (advisory)'))
        }
    }
    return $findings.ToArray()
}

# --- PURA: agrega severidades de um conjunto de findings -> veredito (D-004) ----------------------
function Get-CheckVerdict {
    <#
    .SYNOPSIS  ≥1 error => 'issues'; 0 error ∧ ≥1 warn => 'warnings'; senão 'ok'.
    .OUTPUTS   [string] ok | warnings | issues
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Findings)

    if (@($Findings | Where-Object { $_.Severity -eq 'error' }).Count -gt 0) { return 'issues' }
    if (@($Findings | Where-Object { $_.Severity -eq 'warn' }).Count -gt 0) { return 'warnings' }
    return 'ok'
}

# --- I/O: command do projeto com nome de skill de usuário -> finding[] ----------------------------
function Get-SkillShadowFindings {
    <#
    .SYNOPSIS  Command de .claude/commands/ com o mesmo nome de uma skill de usuário
               (<config>/skills/<nome>/SKILL.md). A skill vence no Skill("<nome>"), e sem o aviso a
               fase do projeto some sem erro.
    .OUTPUTS   finding[] warn; $null quando não há commands no projeto ou skills de usuário (n/a)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        # CLAUDE_CONFIG_DIR é onde o Claude Code procura a config de usuário quando definido.
        [string]$UserSkillsDir = (Join-Path $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }) 'skills')
    )

    $cmdDir = Join-Path (Join-Path $Root '.claude') 'commands'
    if (-not (Test-Path -LiteralPath $cmdDir -PathType Container)) { return $null }
    if (-not (Test-Path -LiteralPath $UserSkillsDir -PathType Container)) { return $null }

    $findings = foreach ($c in @(Get-ChildItem -LiteralPath $cmdDir -Filter '*.md' -File)) {
        $name = $c.BaseName
        if (Test-Path -LiteralPath (Join-Path (Join-Path $UserSkillsDir $name) 'SKILL.md') -PathType Leaf) {
            New-CheckFinding -Severity warn -Rule 'command-shadowed-by-user-skill' -Path ".claude/commands/$($c.Name)" `
                -Message "a skill de usuário '$name' ($UserSkillsDir) vence este command no Skill(""$name""); renomeie ou remova uma das duas, ou leia este arquivo à mão quando o conteúdo devolvido não for o dele"
        }
    }
    return @($findings)
}

# --- I/O: roda o(s) lint(s) de uma seção -> { Name; Status; Findings } (fail-safe) ----------------
function Test-GitEnumerable {
    <#
    .SYNOPSIS  I/O: $true se `git` responde E $Root está dentro de uma work tree — ou seja, se
               `Get-EncodingLintTarget` pode de fato enumerar alguma coisa.
    .DESCRIPTION
        `Get-EncodingLintTarget` enumera por `git ls-files` e engole a falha devolvendo `@()`, o que
        é indistinguível de "projeto sem nenhum arquivo a checar". Zero achados viraria `ok` sobre um
        projeto que a seção NUNCA OLHOU, e `New-SddProject` sem `-Git` é caminho suportado.
    .OUTPUTS   [bool]
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    try {
        $out = & git -C $Root rev-parse --is-inside-work-tree 2>$null
        return ($LASTEXITCODE -eq 0 -and "$out".Trim() -eq 'true')
    }
    catch { return $false }   # git ausente do PATH: mesma resposta, mesma razão
}

function Get-CheckSection {
    <#
    .SYNOPSIS  Verifica uma seção ('kb'|'agent'|'config'|'sdd'|'link'|'encoding'|'rules'|'skills'). Alvo ausente => 'n/a' (não falha).
    .OUTPUTS   pscustomobject { Name; Status; Findings[] }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('kb', 'agent', 'config', 'sdd', 'link', 'encoding', 'rules', 'skills')][string]$Kind,
        [Parameter(Mandatory)][string]$Root
    )

    $claude = Join-Path $Root '.claude'
    try {
        switch ($Kind) {
            'kb' {
                $dir = Join-Path $claude 'kb'
                # "A KB tem entradas?" pela MESMA fonte única do lint/inventário/grafo (Get-KbEntryFile).
                $hasEntries = @(Get-KbEntryFile -Dir $dir).Count -gt 0
                if (-not $hasEntries) { return [pscustomobject]@{ Name = 'kb'; Status = 'n/a'; Findings = @() } }
                $f = @()
                $f += ConvertFrom-KbInventory -Inventory @(Get-KbInventory -Dir $dir)
                $f += @(Invoke-KbLint -Dir $dir)
            }
            'agent' {
                $dir = Join-Path $claude 'agents'
                $hasAgents = (Test-Path -LiteralPath $dir -PathType Container) -and
                    @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue |
                        Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') }).Count -gt 0
                if (-not $hasAgents) { return [pscustomobject]@{ Name = 'agent'; Status = 'n/a'; Findings = @() } }
                $f = @(Invoke-AgentLint -Dir $dir)
            }
            'config' {
                $paths = @('settings.json', 'settings.local.json') |
                    ForEach-Object { Join-Path $claude $_ } |
                    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
                if (@($paths).Count -eq 0) { return [pscustomobject]@{ Name = 'config'; Status = 'n/a'; Findings = @() } }
                $f = @(Invoke-ConfigLint -Path @($paths))
            }
            'sdd' {
                # Invariante do /sdd-ship passo 3: relatório de feature já arquivada não fica em reports/.
                $sdd = Join-Path $claude 'sdd'
                if (-not (Test-Path -LiteralPath $sdd -PathType Container)) {
                    return [pscustomobject]@{ Name = 'sdd'; Status = 'n/a'; Findings = @() }
                }
                $f = @(Invoke-SddLint -Root $Root)
            }
            'link' {
                # Varre o PROJETO inteiro: o scaffold entrega `docs/` e `inbox/` com links também.
                # `Get-LinkLintTarget` já tira o gitignored e o `.claude/sdd/archive/` (histórico imutável).
                $md = @(Get-LinkLintTarget -Root $Root)
                if ($md.Count -eq 0) { return [pscustomobject]@{ Name = 'link'; Status = 'n/a'; Findings = @() } }
                $f = @(Get-LinkLintFindings -Files $md -Root (Resolve-Path -LiteralPath $Root).Path)
                # `Targets` vai ao painel: `ok (6 arquivos)` num projeto de 82 se denuncia sozinho.
                return [pscustomobject]@{ Name = 'link'; Status = (Get-CheckVerdict -Findings $f); Findings = $f; Targets = $md.Count }
            }
            'encoding' {
                # A `Note` separa "não há o que checar" de "não consegui olhar": as duas são `n/a`, e só
                # a segunda pede ação do usuário (`git init`).
                if (-not (Test-GitEnumerable -Root $Root)) {
                    return [pscustomobject]@{
                        Name     = 'encoding'
                        Status   = 'n/a'
                        Findings = @()
                        Note     = 'sem git - nao foi possivel enumerar os arquivos do projeto; rode `git init` para ativar esta secao'
                    }
                }
                # Caminho ABSOLUTO: `Get-EncodingFindings` recorta o prefixo do root por Substring
                # para montar o path relativo do finding, e um `.` como root deixaria o recorte
                # de 1 caractere errado no painel.
                $abs = (Resolve-Path -LiteralPath $Root).Path
                $targets = @(Get-EncodingLintTarget -RepoRoot $abs)
                if ($targets.Count -eq 0) { return [pscustomobject]@{ Name = 'encoding'; Status = 'n/a'; Findings = @() } }
                # Só a DETECÇÃO: o `-Fix` escreve, e o /check é read-only.
                $f = @(Get-EncodingFindings -Path $targets -RepoRoot $abs)
            }
            'rules' {
                # Só as rules de ÁREA (`paths:` no frontmatter) — a regra sem `paths:` é always-on e
                # não tem glob a conferir. Sem nenhuma, `n/a` (o estado do `mvp` recém-criado).
                # Tudo `warn`: área que ainda vai existir é legítima.
                $res = Invoke-PathRulesLint -Root $Root
                if ($null -eq $res) { return [pscustomobject]@{ Name = 'rules'; Status = 'n/a'; Findings = @() } }
                $f = @($res)
            }
            'skills' {
                # Lê a config de USUÁRIO (fora do projeto): o mesmo projeto dá veredito diferente em
                # máquinas diferentes, e é esse o ponto: a colisão é da máquina. Tudo warn.
                $res = Get-SkillShadowFindings -Root $Root
                if ($null -eq $res) { return [pscustomobject]@{ Name = 'skills'; Status = 'n/a'; Findings = @() } }
                $f = @($res)
            }
        }
        $f = @($f)
        return [pscustomobject]@{ Name = $Kind; Status = (Get-CheckVerdict -Findings $f); Findings = $f }
    }
    catch {
        # Fail-safe: falha interna da seção não aborta o painel (D / Error Handling).
        $fin = @(New-CheckFinding -Severity error -Rule 'section-failed' -Path $Kind `
                -Message "falha ao verificar a seção '$Kind': $($_.Exception.Message)")
        return [pscustomobject]@{ Name = $Kind; Status = 'error-internal'; Findings = $fin }
    }
}

# --- I/O: monta o report agregado (8 seções + veredito global) -----------------------------------
function Get-ProjectCheckReport {
    <#
    .SYNOPSIS  Verifica kb/agent/config/sdd/link/encoding/rules do projeto em -Root e agrega o veredito. Read-only.
    .OUTPUTS   pscustomobject { Root; Sections[]; Verdict }
    #>
    [CmdletBinding()]
    param([Parameter()][string]$Root = '.')

    $sections = @(
        Get-CheckSection -Kind kb     -Root $Root
        Get-CheckSection -Kind agent  -Root $Root
        Get-CheckSection -Kind config -Root $Root
        Get-CheckSection -Kind sdd    -Root $Root
        Get-CheckSection -Kind link   -Root $Root
        Get-CheckSection -Kind encoding -Root $Root
        Get-CheckSection -Kind rules  -Root $Root
        Get-CheckSection -Kind skills -Root $Root
    )
    # Veredito global só sobre seções que rodaram (n/a não contribui).
    $allFindings = @($sections | Where-Object { $_.Status -ne 'n/a' } | ForEach-Object { $_.Findings } | Where-Object { $_ })
    return [pscustomobject]@{
        Root     = $Root
        Sections = $sections
        Verdict  = (Get-CheckVerdict -Findings @($allFindings))
    }
}

# --- PURA: formata o painel determinístico -------------------------------------------------------
function Format-ProjectCheckReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()][psobject]$Report)

    $bar = ('=' * 50)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add($bar)
    $root = if ($Report -and $Report.Root) { $Report.Root } else { '.' }
    $lines.Add("CHECK - conformidade da curadoria - $root")
    $lines.Add($bar)

    if ($null -eq $Report) {
        $lines.Add('  indisponivel (camada tools/ nao resolvida?)')
        return ($lines -join [Environment]::NewLine)
    }

    foreach ($s in @($Report.Sections)) {
        $label = $s.Name.PadRight(8)
        if ($s.Status -eq 'n/a') {
            # `Note` distingue "não há alvo" de "não consegui olhar".
            $note = if ($s.PSObject.Properties['Note'] -and $s.Note) { [string]$s.Note } else { 'sem alvo no projeto' }
            $lines.Add("  $label : n/a ($note)")
            continue
        }
        $errs = @($s.Findings | Where-Object { $_.Severity -eq 'error' }).Count
        $warns = @($s.Findings | Where-Object { $_.Severity -eq 'warn' }).Count
        # Quantos arquivos a seção olhou, quando ela sabe: um `ok` sobre pouco se denuncia sozinho.
        $scope = if ($s.PSObject.Properties['Targets']) { " ($($s.Targets) arquivos)" } else { '' }
        $lines.Add(("  {0} : {1}{2} | {3} error / {4} warn" -f $label, $s.Status, $scope, $errs, $warns))
        foreach ($f in @($s.Findings)) {
            $lines.Add(("      [{0}] {1} - {2} ({3})" -f $f.Severity, $f.Rule, $f.Message, $f.Path))
        }
    }

    $lines.Add($bar)
    $verdict = if ($Report.Verdict) { $Report.Verdict } else { 'ok' }
    switch ($verdict) {
        'issues' { $lines.Add('  VEREDITO: ISSUES - ha inconformidade (error). Corrija antes de confiar na curadoria.') }
        'warnings' { $lines.Add('  VEREDITO: CONFORME COM AVISOS - so warnings (advisory). Revisar opcional.') }
        default { $lines.Add('  VEREDITO: CONFORME - artefatos curados em ordem.') }
    }
    return ($lines -join [Environment]::NewLine)
}

# Uso por função (igual aos outros tools, ex.: status/reflect): dot-source + chamada —
#   . ./tools/project-check.ps1 ; Format-ProjectCheckReport (Get-ProjectCheckReport -Root .)
# Sem entry-point de script: o comando /check resolve $toolsRoot e dot-sources este arquivo.

# --- Guard: rodar este arquivo COMO SCRIPT não é sucesso silencioso -------
# Sem esta guarda, `pwsh tools/project-check.ps1` imprimiria nada e sairia 0, que se lê como "passou".
# exit 2 (e não 1): "uso incorreto", não "verificação reprovada".
if ($MyInvocation.InvocationName -ne '.') {
    Write-Host 'project-check.ps1 e uma BIBLIOTECA, nao um script: rodar direto nao verifica nada.'
    Write-Host 'Use:  . ./tools/project-check.ps1 ; Format-ProjectCheckReport (Get-ProjectCheckReport -Root <projeto>)'
    Write-Host 'Ou rode o /check dentro do projeto, que ja faz isso.'
    exit 2
}
