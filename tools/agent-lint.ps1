<#
.SYNOPSIS
    Lint de agentes do scaffold: valida o frontmatter de arquivos .md de agente.

.DESCRIPTION
    Funções puras (sem efeitos colaterais) usadas pela validação automática do G2
    (/audit-agents) e reaproveitáveis pela curadoria/sync (G4). Não dependem de módulo
    YAML — o frontmatter de agente é plano (key: value entre as duas primeiras cercas '---').

    Contrato de formato de um agente (.claude/agents/**.md):
      - bloco frontmatter presente
      - name:        presente e kebab-case (^[a-z0-9]+(-[a-z0-9]+)*$)
      - description: presente e não-vazia
      - tools:       presente (CSV "a, b" ou array inline "[a, b]")
      - model:       presente
      - generated_by: opcional; "audit-agents" marca os gerados pela curadoria (idempotência).
#>

Set-StrictMode -Version Latest

function Read-AgentFrontmatter {
    <#
    .SYNOPSIS
        Extrai o frontmatter (hashtable key->value) de um .md. $null se não houver bloco.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }

    $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop)
    if ($lines.Count -lt 2 -or $lines[0].Trim() -ne '---') { return $null }

    $fm = [ordered]@{}
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line.Trim() -eq '---') { return $fm }   # fecha o bloco
        $idx = $line.IndexOf(':')
        if ($idx -lt 1) { continue }                  # linha de continuação/array — ignora
        $key = $line.Substring(0, $idx).Trim()
        $val = $line.Substring($idx + 1).Trim()
        # Escalar YAML entre aspas: desembrulha, como um parser estrito faria. Sem isto, pôr aspas num
        # `description:` com `: ` no meio (a forma que passa em YAML estrito) vazaria as aspas para o
        # AGENT_MAP e o graph.html, que são gerados daqui.
        if ($val.Length -ge 2 -and $val[0] -eq "'" -and $val[-1] -eq "'") { $val = $val.Substring(1, $val.Length - 2) -replace "''", "'" }
        elseif ($val.Length -ge 2 -and $val[0] -eq '"' -and $val[-1] -eq '"') { $val = $val.Substring(1, $val.Length - 2) -replace '\\"', '"' -replace '\\\\', '\' }
        if ($key) { $fm[$key] = $val }
    }
    return $null   # cerca de fechamento ausente => frontmatter malformado
}

function Test-AgentFrontmatter {
    <#
    .SYNOPSIS
        Valida o frontmatter de um agente. Retorna objeto com Valid/Generated/Name/Errors.
    .OUTPUTS
        [pscustomobject] @{ Path; Name; Valid; Generated; Errors }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $errors = [System.Collections.Generic.List[string]]::new()
    $fm = Read-AgentFrontmatter -Path $Path

    if ($null -eq $fm) {
        $errors.Add('frontmatter ausente ou malformado (esperado bloco entre cercas ---)')
        return [pscustomobject]@{
            Path = $Path; Name = $null; Valid = $false; Generated = $false
            Errors = $errors.ToArray()
        }
    }

    $name = if ($fm.Contains('name')) { $fm['name'] } else { $null }
    if ([string]::IsNullOrWhiteSpace($name)) {
        $errors.Add("chave 'name' ausente ou vazia")
    }
    elseif ($name -notmatch '^[a-z0-9]+(-[a-z0-9]+)*$') {
        $errors.Add("'name' não é kebab-case: '$name'")
    }

    if (-not $fm.Contains('description') -or [string]::IsNullOrWhiteSpace($fm['description'])) {
        $errors.Add("chave 'description' ausente ou vazia")
    }
    if (-not $fm.Contains('tools') -or [string]::IsNullOrWhiteSpace($fm['tools'])) {
        $errors.Add("chave 'tools' ausente ou vazia")
    }
    if (-not $fm.Contains('model') -or [string]::IsNullOrWhiteSpace($fm['model'])) {
        $errors.Add("chave 'model' ausente ou vazia")
    }

    $generated = $fm.Contains('generated_by') -and ($fm['generated_by'] -eq 'audit-agents')

    return [pscustomobject]@{
        Path      = $Path
        Name      = $name
        Valid     = ($errors.Count -eq 0)
        Generated = $generated
        Errors    = $errors.ToArray()
    }
}

function Get-AgentInventory {
    <#
    .SYNOPSIS
        Inventaria os agentes de um diretório (recursivo) e detecta colisão de 'name'.
    .OUTPUTS
        [pscustomobject[]] um por .md, com Path/Name/Valid/Generated/Errors.
        Colisões de name viram um erro extra em CADA agente envolvido.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir)

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }

    # Só agentes: ignora o mapa (AGENT_MAP.md) e arquivos auxiliares (_*.md).
    $files = Get-ChildItem -LiteralPath $Dir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') }
    $results = foreach ($f in $files) { Test-AgentFrontmatter -Path $f.FullName }
    $results = @($results)

    # detecta nomes duplicados (ignora os nulos/inválidos sem name)
    $dupes = $results |
        Where-Object { $_.Name } |
        Group-Object Name |
        Where-Object { $_.Count -gt 1 } |
        Select-Object -ExpandProperty Name

    if ($dupes) {
        foreach ($r in $results) {
            if ($r.Name -in $dupes) {
                $r.Errors = @($r.Errors) + "colisão de 'name': '$($r.Name)' aparece em mais de um agente"
                $r.Valid = $false
            }
        }
    }

    return $results
}

# ───────────────────────────────────────────────────────────────────────────────
# Camada de findings (B9 — agentes-base): contrato de CORPO + metadados RELACIONAIS.
# Estende o contrato de frontmatter acima com:
#   - seção de corpo "Regras críticas (faça / não faça)" (harvest);
#   - metadados relacionais 'role' (enum fechado) + 'connects_to' (grafo H4-ready).
# Espelha o shape dos demais lints (standards/config/doubt): finding{Rule;Severity;Path;Message},
# Format-/Test-Gate e um driver Invoke- com I/O fino. error bloqueia o CI; warn é advisory.
# ───────────────────────────────────────────────────────────────────────────────

# Enum fechado de papéis dos agentes base (papel universal, não stack/domínio). 'simulation' é o único
# instanciado no domínio (via /audit-agents): marca um simulador de stack (ex.: dbt-simulator) que cumpre o
# contrato do /simulate. 'observation' = caixa-preta de runtime externo (external-observer).
# 'reverse-engineering' = artefato LOCAL opaco (reverse-engineer).
$script:AgentRoles = @('search', 'review', 'testing', 'vcs', 'security', 'debug', 'validation', 'documentation', 'simulation', 'observation', 'design', 'tracking', 'reverse-engineering')

function New-AgentFinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('error', 'warn')][string]$Severity,
        [Parameter(Mandatory)][string]$Rule,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Message
    )
    [pscustomobject]@{ Rule = $Rule; Severity = $Severity; Path = $Path; Message = $Message }
}

function Get-MarkdownHeadings {
    <#
    .SYNOPSIS  Lista os headings (texto após os '#') de um Markdown, na ordem.
    .OUTPUTS   [string[]] (vazio se não houver heading)
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $headings = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($Text -split "\r?\n")) {
        if ($line -match '^\s*#{1,6}\s+(.+?)\s*$') { $headings.Add($Matches[1]) }
    }
    return $headings.ToArray()
}

function Get-MarkdownSectionBody {
    <#
    .SYNOPSIS  Texto entre o heading que casa $HeadingPattern e o próximo heading.
               '' se a seção não existir.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$HeadingPattern
    )

    $inSection = $false
    $buf = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($Text -split "\r?\n")) {
        if ($line -match '^\s*#{1,6}\s+(.+?)\s*$') {
            if ($inSection) { break }                       # próximo heading encerra a seção
            $inSection = ($Matches[1] -imatch $HeadingPattern)
            continue
        }
        if ($inSection) { $buf.Add($line) }
    }
    return ($buf -join "`n")
}

function ConvertFrom-InlineList {
    <#
    .SYNOPSIS  "[a, b]" -> @('a','b'); "" / "[]" / $null -> @(). Tolera CSV sem colchetes.
    .OUTPUTS   [string[]]
    #>
    [CmdletBinding()]
    param([Parameter()][AllowEmptyString()][AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
    $v = $Value.Trim()
    if ($v.StartsWith('[')) { $v = $v.Substring(1) }
    if ($v.EndsWith(']')) { $v = $v.Substring(0, $v.Length - 1) }
    if ([string]::IsNullOrWhiteSpace($v)) { return @() }
    return @($v -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# Heading da seção de regras críticas, nas duas grafias aceitas. UNIR aqui é seguro e foi medido:
# `critical rules` tem 0 ocorrência em todo o corpus pt-BR do repositório (83 arquivos).
$script:RxCriticalRules = 'regras\s+cr[íi]ticas|critical\s+rules'

function Get-CriticalRulesVocabulary {
    <#
    .SYNOPSIS  PURA: heading da seção -> par faça/não-faça DAQUELE idioma. $null se não reconhece.
    .DESCRIPTION
        SELEÇÃO, não união: o par EN natural é `\bdo\b`, e num predicado só ele casaria português em
        massa ("do código", "do projeto"); todo agente pt-BR satisfaria o lado "faça" sem escrevê-lo, e o
        warn `critical-rules-incomplete` ficaria inerte. Escolhendo o vocabulário PELO HEADING, o par EN
        nunca é aplicado a um documento pt-BR.
    .OUTPUTS   [pscustomobject] { Lang; Do; Dont } ou $null
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Heading)

    if ($Heading -imatch 'regras\s+cr[íi]ticas') {
        return [pscustomobject]@{ Lang = 'pt'; Do = 'fa[çc]a|fazer'; Dont = 'n[ãa]o\s+fa' }
    }
    if ($Heading -imatch 'critical\s+rules') {
        # `\bdo\b` só é seguro porque este ramo exige heading EN. Nunca mova para o ramo comum.
        return [pscustomobject]@{ Lang = 'en'; Do = '\bdo\b'; Dont = "\bdon'?t\b|\bdo\s+not\b" }
    }
    return $null
}

function Get-AgentBodyFindings {
    <#
    .SYNOPSIS  Verifica a seção de corpo "Regras críticas (faça / não faça)" — pt-BR ou inglês.
    .OUTPUTS   finding[] (vazio = conforme)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$Source
    )

    $findings = [System.Collections.Generic.List[object]]::new()

    # `Select-Object -First 1`, não `@(...)[0]`: sob `Set-StrictMode -Version Latest` indexar um
    # array vazio LANÇA (IndexOutOfRangeException) em vez de devolver $null — e o caso vazio é
    # justamente o que a linha seguinte existe para tratar (agente sem a seção).
    $heading = Get-MarkdownHeadings -Text $Text | Where-Object { $_ -imatch $script:RxCriticalRules } | Select-Object -First 1
    if (-not $heading) {
        $findings.Add((New-AgentFinding -Severity error -Rule 'missing-critical-rules' -Path $Source `
                    -Message 'sem seção "Regras críticas (faça / não faça)" nem "Critical rules (do / don''t)"'))
        return $findings.ToArray()
    }

    # O idioma do HEADING escolhe o par. Um documento nunca é avaliado com os dois vocabulários.
    $vocab = Get-CriticalRulesVocabulary -Heading $heading
    $body = Get-MarkdownSectionBody -Text $Text -HeadingPattern $script:RxCriticalRules
    # O lado NEGATIVO é recortado do corpo antes de procurar o positivo. Sem isso "Não faça X" satisfaz os
    # DOIS lados (`fa[çc]a` casa dentro de "não faça", e `\bdo\b` dentro de "do not"). O recorte usa o próprio
    # `$vocab.Dont`, e não um lookbehind por idioma: ampliar `Dont` corrige os dois ramos de uma vez.
    $hasDont = $body -imatch $vocab.Dont
    $hasDo = ($body -ireplace $vocab.Dont, '') -imatch $vocab.Do
    if (-not ($hasDo -and $hasDont)) {
        $par = if ($vocab.Lang -eq 'en') { 'do/don''t' } else { 'faça/não-faça' }
        $findings.Add((New-AgentFinding -Severity warn -Rule 'critical-rules-incomplete' -Path $Source `
                    -Message "seção `"Regras críticas`" sem par $par explícito"))
    }
    return $findings.ToArray()
}

function Get-AgentRelationalFindings {
    <#
    .SYNOPSIS  Verifica os metadados relacionais 'role' + 'connects_to' (grafo H4-ready).
    .OUTPUTS   finding[] (vazio = conforme)
    #>
    [CmdletBinding()]
    param(
        [Parameter()][System.Collections.IDictionary]$Frontmatter,
        [Parameter()][AllowNull()][string[]]$KnownNames,
        [Parameter(Mandatory)][string]$Source,
        # H9: inventário de skills conhecidas p/ validar skills_used (opcional). $null => inventário
        # indisponível => NÃO valida (degrada/silêncio, D-006). Lista (mesmo vazia) => valida dangling.
        [Parameter()][AllowNull()][string[]]$KnownSkills
    )

    $findings = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Frontmatter) {
        $findings.Add((New-AgentFinding -Severity error -Rule 'missing-role' -Path $Source `
                    -Message 'frontmatter ausente — sem metadados relacionais'))
        return $findings.ToArray()
    }
    $known = @($KnownNames)

    if (-not $Frontmatter.Contains('role') -or [string]::IsNullOrWhiteSpace($Frontmatter['role'])) {
        $findings.Add((New-AgentFinding -Severity error -Rule 'missing-role' -Path $Source `
                    -Message "chave 'role' ausente"))
    }
    elseif ($Frontmatter['role'] -notin $script:AgentRoles) {
        $findings.Add((New-AgentFinding -Severity error -Rule 'invalid-role' -Path $Source `
                    -Message "'role' fora do enum: '$($Frontmatter['role'])'"))
    }

    if (-not $Frontmatter.Contains('connects_to') -or [string]::IsNullOrWhiteSpace($Frontmatter['connects_to'])) {
        $findings.Add((New-AgentFinding -Severity error -Rule 'missing-connects-to' -Path $Source `
                    -Message "chave 'connects_to' ausente"))
    }
    else {
        foreach ($t in (ConvertFrom-InlineList -Value $Frontmatter['connects_to'])) {
            if ($t -notin $known) {
                $findings.Add((New-AgentFinding -Severity error -Rule 'dangling-connection' -Path $Source `
                            -Message "connects_to aponta a agente inexistente: '$t'"))
            }
        }
    }

    # Elo agente↔skill em DOIS campos: `skills` é o campo OFICIAL do harness (pré-carrega o conteúdo
    # integral da skill no subagente — determinístico, para skill interna sempre presente);
    # `skills_used` é metadado nosso do grafo, para skill opcional/de terceiro (listá-la em `skills`
    # geraria warning de skill ausente em projeto que não a instalou). Validação ADVISORY (warn) —
    # NUNCA barra o CI (skills são runtime/curadas, podem ser global/ausentes). $null => silêncio.
    if ($null -ne $KnownSkills) {
        foreach ($key in @('skills', 'skills_used')) {
            if (-not $Frontmatter.Contains($key) -or [string]::IsNullOrWhiteSpace($Frontmatter[$key])) { continue }
            foreach ($s in (ConvertFrom-InlineList -Value $Frontmatter[$key])) {
                if ($s -notin $KnownSkills) {
                    $findings.Add((New-AgentFinding -Severity warn -Rule 'unknown-skill-used' -Path $Source `
                                -Message "$key aponta a skill fora do inventário: '$s'"))
                }
            }
        }
    }
    return $findings.ToArray()
}

function Get-AgentLinkGap {
    <#
    .SYNOPSIS  Diferença entre o connects_to e os agentes que o corpo cita. PURA.
    .OUTPUTS   @{ Dead = declarado e não citado; Loose = citado e não declarado }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Frontmatter,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter()][AllowNull()][string[]]$KnownNames
    )
    $self = if ($Frontmatter.Contains('name')) { [string]$Frontmatter['name'] } else { '' }
    $declared = if ($Frontmatter.Contains('connects_to')) { @(ConvertFrom-InlineList -Value $Frontmatter['connects_to']) } else { @() }
    $body = Get-AgentBody -Text $Text
    $dead = [System.Collections.Generic.List[string]]::new(); $loose = [System.Collections.Generic.List[string]]::new()
    foreach ($n in @($KnownNames | Where-Object { $_ -and $_ -ne $self } | Sort-Object -Unique)) {
        $cited = Test-AgentCitation -Body $body -Name $n
        if ($n -in $declared -and -not $cited) { $dead.Add($n) }
        if ($n -notin $declared -and $cited) { $loose.Add($n) }
    }
    return @{ Dead = $dead.ToArray(); Loose = $loose.ToArray() }
}

function Get-AgentBody {
    # PURA. O texto sem o frontmatter: é só isto que chega ao subagente.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return [regex]::Replace($Text, '(?s)\A\uFEFF?---\r?\n.*?\r?\n---[ \t]*(\r?\n|\z)', '')
}

function Test-AgentCitation {
    # PURA. Citação = nome entre crases ou `@nome`; nome solto em prosa pode ser palavra comum.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Body, [Parameter(Mandatory)][string]$Name)
    return $Body -cmatch ('(?:`@?|(?<![\w`])@)' + [regex]::Escape($Name) + '(?![\w-])')
}

function Repair-AgentHandoff {
    <#
    .SYNOPSIS  Faz toda ligação entre agentes chegar ao subagente: conserta os arquivos, sem apagar texto.
    .DESCRIPTION
        Declarada e não citada: acrescenta no fim da seção `## Saída` (ou do arquivo) uma linha de próximo
        passo, com a primeira frase da description do agente de destino. Citada e não declarada: entra no
        connects_to. Idempotente. Mantém BOM e fim de linha. -Check só diz o que mudaria.

        Agente que veio do scaffold (está no `.scaffold-manifest`) fica de fora: editado aqui, viraria
        "customizado" e deixaria de receber o `-Update`, que é quem o conserta. -IncludeScaffold o inclui.
    .OUTPUTS   [pscustomobject[]] { Path; Added (corpo); Declared (cabeçalho) } dos arquivos que mudam
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir, [switch]$Check, [switch]$IncludeScaffold)

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return }
    $files = @(Get-ChildItem -LiteralPath $Dir -Filter '*.md' -File -Recurse |
            Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') })
    $fms = @{}; $about = @{}
    foreach ($f in $files) {
        $fm = Read-AgentFrontmatter -Path $f.FullName
        if (-not $fm -or -not $fm.Contains('name') -or -not $fm['name']) { continue }
        $fms[$f.FullName] = $fm
        $d = if ($fm.Contains('description')) { ([string]$fm['description']).Trim().Trim('"', "'").Replace('`', '') } else { '' }
        $d = [regex]::Match($d, '^.*?(?=\.(?:\s|$)|$)').Value
        if ($d.Length -gt 110) { $d = ($d.Substring(0, 110) -replace '[\s,;:(]+\S*$', '').TrimEnd(',', ';', ':') + '…' }
        $about[[string]$fm['name']] = $d
    }

    $manifest = Join-Path (Split-Path -Parent $Dir) '.scaffold-manifest'
    $shipped = if (-not $IncludeScaffold -and (Test-Path -LiteralPath $manifest)) {
        @(Get-Content -LiteralPath $manifest | ForEach-Object { if ($_ -match '\.claude[\\/]agents[\\/](?<rel>.+)$') { $Matches['rel'].Trim().Replace('\', '/') } })
    } else { @() }

    foreach ($f in $files) {
        $rel = [System.IO.Path]::GetRelativePath((Resolve-Path -LiteralPath $Dir).Path, $f.FullName).Replace('\', '/')
        if ($rel -in $shipped) { continue }
        $fm = $fms[$f.FullName]
        if (-not $fm -or -not $fm.Contains('connects_to')) { continue }
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $text = [System.IO.File]::ReadAllText($f.FullName)
        $gap = Get-AgentLinkGap -Frontmatter $fm -Text $text -KnownNames @($about.Keys)
        # Lista em várias linhas (`connects_to:` + `- x`) não se edita por regex: fica para o aviso do lint.
        $rxField = [regex]'(?m)^connects_to:[ \t]*\[([^\]\r\n]*)\]'
        $loose = @(if ($rxField.IsMatch($text)) { $gap.Loose })
        $dead = @($gap.Dead)
        if (-not $dead -and -not $loose) { continue }

        $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
        if ($loose) {
            $all = @(@(ConvertFrom-InlineList -Value $fm['connects_to']) + $loose | Where-Object { $_ })
            $text = $rxField.Replace($text, "connects_to: [$($all -join ', ')]", 1)
        }
        if ($dead) {
            $to = @($dead | ForEach-Object { if ($about[$_]) { "``$_`` ($($about[$_]))" } else { "``$_``" } }) -join '; '
            $line = "**Próximo passo:** feche o relatório dizendo qual destes agentes precisa rodar por causa do que você fez ou achou, e por quê, ou 'nenhum': $to."
            $out = [regex]::Match($text, '(?ms)^##[ \t]+Saída\b.*?(?=^##[ \t]|\z)')
            $at = if ($out.Success) { $out.Index + $out.Length } else { $text.Length }
            $tail = $text.Substring($at)
            $text = $text.Substring(0, $at).TrimEnd() + $nl + $nl + $line + $nl + $(if ($tail) { $nl + $tail })
        }
        if (-not $Check) { [System.IO.File]::WriteAllText($f.FullName, $text, [System.Text.UTF8Encoding]::new($bom)) }
        [pscustomobject]@{ Path = $f.FullName; Added = $dead; Declared = $loose }
    }
}

function Get-AgentHandoffFindings {
    <#
    .SYNOPSIS  Confere se o cabeçalho e o CORPO do agente dizem o mesmo sobre agentes e skills. PURA.
    .DESCRIPTION
        O subagente não recebe o próprio frontmatter: ligação que só está no `connects_to` ou no `skills_used`
        não chega a quem deveria usá-la, e a que só está no corpo falta no mapa. Citação = nome entre crases
        ou `@nome`. Um achado por regra e por agente, com todos os nomes. Sempre `warn`: agente de domínio
        antigo não pode reprovar o /check do projeto.

        handoff-not-in-body · handoff-not-declared : connects_to × agentes citados
        handoff-to-unknown                         : o corpo encaminha para agente que não existe
        skill-not-in-body · skill-not-declared     : skills_used × skills citadas (`skills` já chega
                                                     carregada, então não precisa aparecer no corpo)
    .OUTPUTS   finding[] (vazio = conforme)
    #>
    [CmdletBinding()]
    param(
        [Parameter()][AllowNull()][System.Collections.IDictionary]$Frontmatter,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter()][AllowNull()][string[]]$KnownNames,
        [Parameter(Mandatory)][string]$Source,
        # Skills de .claude/skills. $null = inventário indisponível: não confere as citadas sem declarar.
        [Parameter()][AllowNull()][string[]]$ProjectSkills,
        # Todo nome de skill conhecido (projeto + catálogo): não é agente faltando.
        [Parameter()][AllowNull()][string[]]$KnownSkills
    )

    $findings = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Frontmatter) { return $findings.ToArray() }

    $field = { param($k) if ($Frontmatter.Contains($k)) { @(ConvertFrom-InlineList -Value $Frontmatter[$k]) } else { @() } }
    $self = if ($Frontmatter.Contains('name')) { [string]$Frontmatter['name'] } else { '' }
    $body = Get-AgentBody -Text $Text
    $cites = { param($n) Test-AgentCitation -Body $body -Name $n }
    $quote = { param($l) "'" + (@($l) -join "', '") + "'" }
    $base = @{ Severity = 'warn'; Path = $Source }
    $warn = { param($rule, $msg) $findings.Add((New-AgentFinding @base -Rule $rule -Message $msg)) }

    $agents = @($KnownNames | Where-Object { $_ -and $_ -ne $self } | Sort-Object -Unique)
    if ($Frontmatter.Contains('connects_to')) {
        $gap = Get-AgentLinkGap -Frontmatter $Frontmatter -Text $Text -KnownNames $agents
        $dead = $gap.Dead; $loose = $gap.Loose
        if ($dead) { & $warn 'handoff-not-in-body' "connects_to declara $(& $quote $dead), mas o corpo não cita: o subagente não recebe o frontmatter. Conserte com Repair-AgentHandoff, ou tire a ligação" }
        if ($loose) { & $warn 'handoff-not-declared' "o corpo encaminha para $(& $quote $loose), que falta no connects_to (o mapa não vê a ligação)" }
    }

    # Só frase de encaminhamento conta; sem "agente" na frente, o nome precisa ter hífen. `x-y` solto é CLI, branch, flag.
    $rx = '(?i)(?:\bagente\s+`@?(?<n>[a-z][a-z0-9-]*)`|(?:\b(?:passe|passar|entregue|encaminhe|delegue)\b[^.`\n]{0,40}\b(?:ao|para\s+o)|\b(?:é|são|vai\s+para)\s+[do]o?)\s+`@?(?<n>[a-z][a-z0-9]*(?:-[a-z0-9]+)+)`)'
    $builtin = @('general-purpose', 'explore', 'plan', 'claude', 'claude-code-guide')
    $ghost = @([regex]::Matches($body, $rx) | ForEach-Object { $_.Groups['n'].Value } |
            Where-Object { $_ -ne $self -and $_ -notin $agents -and $_ -notin $builtin -and $_ -notin @($KnownSkills) -and $_ -notin @($ProjectSkills) } | Sort-Object -Unique)
    if ($ghost) { & $warn 'handoff-to-unknown' "o corpo encaminha para $(& $quote $ghost), que não é agente do projeto: quem receber o relatório não terá a quem chamar" }

    $used = @(& $field 'skills_used')
    $silent = @($used | Where-Object { -not (& $cites $_) })
    if ($silent) { & $warn 'skill-not-in-body' "skills_used declara $(& $quote $silent), mas o corpo não cita: o subagente não fica sabendo. Diga no corpo quando usar, ou tire do campo" }
    $undeclared = @(@($ProjectSkills) | Where-Object { $_ -and $_ -notin $used -and $_ -notin @(& $field 'skills') -and (& $cites $_) } | Sort-Object -Unique)
    if ($undeclared) { & $warn 'skill-not-declared' "o corpo usa a skill $(& $quote $undeclared), que falta em skills/skills_used (o mapa não vê a ligação)" }
    return $findings.ToArray()
}

function Format-AgentLintReport {
    [CmdletBinding()]
    param([Parameter()][AllowNull()][object[]]$Findings)

    $items = @($Findings)
    if ($items.Count -eq 0) { return 'agent-lint: 0 achados.' }

    $sb = [System.Text.StringBuilder]::new()
    foreach ($f in $items) {
        [void]$sb.AppendLine(('[{0}] {1} — {2} ({3})' -f $f.Severity, $f.Rule, $f.Message, $f.Path))
    }
    $nE = @($items | Where-Object { $_.Severity -eq 'error' }).Count
    $nW = @($items | Where-Object { $_.Severity -eq 'warn' }).Count
    [void]$sb.AppendLine(('agent-lint: {0} erro(s), {1} aviso(s).' -f $nE, $nW))
    return $sb.ToString().TrimEnd()
}

function Test-AgentLintGate {
    <#
    .SYNOPSIS  $false se houver ≥1 finding 'error'; $true caso contrário.
    #>
    [CmdletBinding()]
    param([Parameter()][AllowNull()][object[]]$Findings)
    return (@($Findings | Where-Object { $_.Severity -eq 'error' }).Count -eq 0)
}

function Invoke-AgentLint {
    <#
    .SYNOPSIS  Driver com I/O fino: varre $Dir e agrega frontmatter + colisão + corpo + relacional.
    .OUTPUTS   finding[] (vazio = tudo conforme)
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir)

    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }

    $files = Get-ChildItem -LiteralPath $Dir -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'AGENT_MAP.md' -and -not $_.Name.StartsWith('_') }

    $findings = [System.Collections.Generic.List[object]]::new()
    $fmMap = [ordered]@{}
    $names = [System.Collections.Generic.List[string]]::new()

    foreach ($f in $files) {
        $fm = Read-AgentFrontmatter -Path $f.FullName
        $fmMap[$f.FullName] = $fm
        if ($fm -and $fm.Contains('name') -and $fm['name']) { $names.Add([string]$fm['name']) }
    }
    $known = $names.ToArray()
    $dupes = $names | Group-Object | Where-Object { $_.Count -gt 1 } | Select-Object -ExpandProperty Name

    # H9: nomes de skills do projeto (pasta irmã .claude/skills) + repertório de suplementos
    # (tools/supplements.psd1, sibling deste script — dot-source direto via $PSScriptRoot, sem
    # cascata: já estamos dentro de tools/) p/ validar skills_used. NENHUMA das duas fontes
    # resolve => $null => agent-lint NÃO valida skills_used (degrada/silêncio, D-006). Identidade:
    # nome da pasta (skill do projeto) OU 'Name' do catálogo (plugin/skill de suplemento).
    $skillsDir = Join-Path (Split-Path -Parent $Dir) 'skills'
    $hasSkillsDir = Test-Path -LiteralPath $skillsDir -PathType Container
    $localSkills = @()
    if ($hasSkillsDir) {
        $localSkills = @(Get-ChildItem -LiteralPath $skillsDir -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    }
    $supplementsScript = Join-Path $PSScriptRoot 'supplements.ps1'
    $hasSupplements = Test-Path -LiteralPath $supplementsScript -PathType Leaf
    $catalogSkills = @()
    if ($hasSupplements) {
        . $supplementsScript
        $catalogSkills = @(Get-SupplementCatalog -WarningAction SilentlyContinue | ForEach-Object { $_.Name })
    }
    $knownSkills = $null
    if ($hasSkillsDir -or $hasSupplements) {
        $knownSkills = @(@($localSkills) + @($catalogSkills) | Select-Object -Unique)
    }

    foreach ($f in $files) {
        $src = $f.FullName

        $tf = Test-AgentFrontmatter -Path $src
        foreach ($e in @($tf.Errors)) {
            $findings.Add((New-AgentFinding -Severity error -Rule 'frontmatter' -Path $src -Message $e))
        }
        if ($tf.Name -and $tf.Name -in $dupes) {
            $findings.Add((New-AgentFinding -Severity error -Rule 'name-collision' -Path $src `
                        -Message "colisão de 'name': '$($tf.Name)'"))
        }

        $text = Get-Content -LiteralPath $src -Raw -ErrorAction SilentlyContinue
        if ($null -eq $text) {
            $findings.Add((New-AgentFinding -Severity error -Rule 'unreadable' -Path $src -Message 'arquivo ilegível'))
            continue
        }

        foreach ($x in (Get-AgentBodyFindings -Text $text -Source $src)) { $findings.Add($x) }
        foreach ($x in (Get-AgentRelationalFindings -Frontmatter $fmMap[$src] -KnownNames $known -Source $src -KnownSkills $knownSkills)) {
            $findings.Add($x)
        }
        foreach ($x in (Get-AgentHandoffFindings -Frontmatter $fmMap[$src] -Text $text -KnownNames $known -Source $src -ProjectSkills $localSkills -KnownSkills $knownSkills)) { $findings.Add($x) }
    }
    return $findings.ToArray()
}
