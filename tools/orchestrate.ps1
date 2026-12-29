<#
.SYNOPSIS
    Gate + estado do /orchestrate: valida o resultado de uma task (gate determinístico) e
    deriva o estado resumível da orquestração a partir de um arquivo STATE. Sem engine — invocar/
    aguardar/paralelizar/resume é a ferramenta Agent nativa, conduzida pelo líder em runtime.

.DESCRIPTION
    Funções puras (read-only, determinísticas), salvo o ledger do predicado (Add-OrchestrationModeCall).

      ConvertFrom-OrchestrationState -> [pscustomobject[]]  { Id; Title; Dod; Model; Type; Deps[]; Status }
      Get-OrchestrationStatus       -> [pscustomobject]     { Objective; Total; Passed; Failed; Pending; Awaiting; IgnoredLines; Tasks[]; ReadyTasks[]; AwaitingApproval[]; NextTask }
      Test-TaskGate                 -> [pscustomobject]     { Passed=[bool]; Failed[]; Checked[] }
      Format-OrchestrationReport    -> [string]             painel determinístico (sem timestamp)
      ConvertTo-OrchestrationMermaid -> [string]            o mesmo estado como grafo Mermaid (deps = arestas)

    Checkpoint humano: uma task pode declarar `type: checkpoint` (default `agent`). Checkpoint NUNCA
    entra em ReadyTasks — ReadyTasks é "o que se pode DESPACHAR a um subagente", e despachar um ponto
    de decisão humana a um agente é justamente o erro que o tipo existe para impedir. Ele sai em
    AwaitingApproval; a aprovação é registrada no STATE como `passed` (ou `failed` = reprovado), então
    a retomada não repergunta.

    Determinismo: ordenação estável por Id; nenhuma data/timestamp na saída; quebras LF. Nada
    escreve em disco — a escrita do STATE e a invocação de Agent são runtime, conduzidas pelo líder.
#>

Set-StrictMode -Version Latest

# Critérios obrigatórios default do gate (extensível via -Required).
$script:DefaultGateCriteria = @('TestsGreen', 'LintClean', 'ArtifactConforms')

function ConvertFrom-OrchestrationState {
    <#
    .SYNOPSIS
        Mini-parser do STATE (yaml): lê os itens sob a chave de topo `tasks:` (layout fixo,
        ver orchestration.md). Item sem `id` é ignorado. `deps` inline `[a, b]`. Read-only.
        -StatePath ausente/inexistente -> @() (não lança).
        `type` ausente/desconhecido -> 'agent' (retrocompat: STATE antigo continua carregando).
        `output` ausente -> '' (idem): ONDE a saída bruta do subagente foi gravada.
        `method` ausente -> '' (idem): COMO atacar a task. Fica no STATE porque a retomada lê o STATE,
        não a memória da conversa.
        Campo novo no schema entra ANTES neste parser: sem isso, conta como linha não reconhecida e o
        painel acusa perda de task que não houve.
    .PARAMETER IgnoredLines
        [ref] opcional que recebe a CONTAGEM de linhas sob `tasks:` que não casaram nenhum campo
        conhecido. O parser ignora o que não entende — e uma linha malformada (indentação errada,
        YAML corrompido) faz a task inteira sumir sem erro, com o Total mentindo para menos. Contar
        é o que permite ao painel avisar em vez de silenciar. Campo fora do schema (ex.: `notes:`)
        também conta: "não reconhecido" é literalmente o que a contagem mede.
    .OUTPUTS
        [pscustomobject[]] { Id; Title; Dod; Model; Type; Output; Method; Deps[]; Status } — ordenado por Id.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][string]$StatePath,
        [AllowNull()][ref]$IgnoredLines
    )

    if ($null -ne $IgnoredLines) { $IgnoredLines.Value = 0 }
    $ignored = 0

    if ([string]::IsNullOrWhiteSpace($StatePath) -or -not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        return @()
    }

    $lines = Get-Content -LiteralPath $StatePath -ErrorAction SilentlyContinue
    $inTasks = $false
    $cur = $null
    $tasks = [System.Collections.Generic.List[object]]::new()

    function New-TaskObject($t) {
        # Só 'checkpoint' é reconhecido; qualquer outro valor (ou ausência) vira 'agent' — um typo
        # em `type` NÃO pode virar um terceiro tipo silencioso.
        $type = if ("$($t.Type)".Trim().ToLowerInvariant() -eq 'checkpoint') { 'checkpoint' } else { 'agent' }
        [pscustomobject]@{
            Id     = $t.Id
            Title  = $t.Title
            Dod    = $t.Dod
            Model  = $t.Model
            Type   = $type
            Output = "$($t.Output)".Trim()
            Method = "$($t.Method)".Trim()
            Deps   = @($t.Deps)
            Status = if ($t.Status) { $t.Status } else { 'pending' }
        }
    }

    foreach ($line in $lines) {
        if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) { continue }

        # Chave de topo (sem indentação) → abre/fecha o bloco tasks.
        if ($line -match '^\S') {
            if ($cur -and $cur.Id) { $tasks.Add((New-TaskObject $cur)); $cur = $null }
            $inTasks = ($line -match '^\s*tasks\s*:')
            continue
        }

        if (-not $inTasks) { continue }

        # Linha sob `tasks:` antes do primeiro "- id:" não pertence a task nenhuma.
        if (-not $cur -and $line -notmatch '^\s*-\s*id\s*:') { $ignored++; continue }

        # Novo item da lista: "- id: <x>"
        if ($line -match '^\s*-\s*id\s*:\s*(.+?)\s*$') {
            if ($cur -and $cur.Id) { $tasks.Add((New-TaskObject $cur)) }
            $cur = @{ Id = $Matches[1].Trim().Trim('"').Trim("'"); Title = ''; Dod = ''; Model = ''; Type = ''; Output = ''; Method = ''; Deps = @(); Status = 'pending'; Seen = @{} }
        }
        elseif ($cur) {
            # Chave repetida no MESMO item é YAML inválido, e aqui tem uma causa concreta: quando um
            # "- id:" não casa (indentação errada, lixo antes do hífen), os campos da task seguinte
            # são absorvidos por esta — sobrescrevendo `status`/`deps` já lidos. A task não só some,
            # ela corrompe a anterior. Contar a repetição faz o aviso medir o estrago real.
            if ($line -match '^\s*(title|dod|model|type|output|method|status|deps)\s*:') {
                $key = $Matches[1]
                if ($cur.Seen.ContainsKey($key)) { $ignored++ } else { $cur.Seen[$key] = $true }
            }
            if ($line -match '^\s*title\s*:\s*(.+?)\s*$')      { $cur.Title  = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*dod\s*:\s*(.+?)\s*$')    { $cur.Dod    = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*model\s*:\s*(.+?)\s*$')  { $cur.Model  = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*type\s*:\s*(.+?)\s*$')   { $cur.Type   = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*output\s*:\s*(.+?)\s*$') { $cur.Output = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*method\s*:\s*(.+?)\s*$') { $cur.Method = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*status\s*:\s*(.+?)\s*$') { $cur.Status = $Matches[1].Trim().Trim('"').Trim("'") }
            elseif ($line -match '^\s*deps\s*:\s*\[(.*)\]\s*$') {
                $inner = $Matches[1].Trim()
                $depList = @()
                if ($inner) { $depList = @($inner -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim("'") } | Where-Object { $_ }) }
                $cur.Deps = $depList
            }
            else { $ignored++ }
        }
    }
    if ($cur -and $cur.Id) { $tasks.Add((New-TaskObject $cur)) }

    if ($null -ne $IgnoredLines) { $IgnoredLines.Value = $ignored }
    return @($tasks | Sort-Object Id)
}

function Get-OrchestrationStatus {
    <#
    .SYNOPSIS
        Deriva o estado resumível da orquestração a partir do STATE. Read-only, determinística.
        ReadyTasks       = tasks 'pending' do tipo 'agent' com deps TODAS 'passed' — despacháveis a
                           um subagente (em paralelo).
        AwaitingApproval = tasks 'pending' do tipo 'checkpoint' com deps TODAS 'passed' — exigem
                           decisão HUMANA; nunca são despacháveis.
        MissingOutputs   = tasks 'agent' já 'passed' cujo `output` ficou vazio — a saída do
                           subagente foi julgada e não foi para o disco. Informativo: NÃO muda
                           NextTask nem reprova nada (ver a nota abaixo).
        Idempotente (não rebaixa 'passed').

        STATE que não carregou (path ausente/inexistente, ou arquivo sem task nenhuma) -> NextTask
        'no-state', NUNCA 'done'. "Não consegui ler o STATE" e "a orquestração terminou" são fatos
        opostos, e o segundo faz o líder parar de orquestrar.
    .OUTPUTS
        [pscustomobject] { Objective; Total; Passed; Failed; Pending; Awaiting; IgnoredLines; Tasks[]; ReadyTasks[]; AwaitingApproval[]; MissingOutputs[]; NextTask }
        NextTask: <id despachável> | 'awaiting-approval' | 'blocked' | 'done' | 'no-state'.
    .NOTES
        `MissingOutputs` é AVISO, não gate. O texto final de um subagente não está no transcript: chega
        pela notificação da task e some com a sessão. Reprovar por falta de `output` pararia a
        orquestração por um arquivo que talvez nem devesse existir (task trivial); avisar custa uma
        linha no painel. A regra (persistir ANTES de julgar) mora na postura, §Ciclo do líder.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$StatePath)

    $objective = ''
    if (-not [string]::IsNullOrWhiteSpace($StatePath) -and (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        foreach ($line in (Get-Content -LiteralPath $StatePath -ErrorAction SilentlyContinue)) {
            if ($line -match '^\s*objective\s*:\s*(.+?)\s*$') { $objective = $Matches[1].Trim().Trim('"').Trim("'"); break }
        }
    }

    $ignored = 0
    $tasks = @(ConvertFrom-OrchestrationState -StatePath $StatePath -IgnoredLines ([ref]$ignored))
    $passedIds = @($tasks | Where-Object { $_.Status -eq 'passed' } | ForEach-Object { $_.Id })

    $ready = [System.Collections.Generic.List[string]]::new()
    $awaiting = [System.Collections.Generic.List[string]]::new()
    foreach ($t in $tasks) {
        if ($t.Status -ne 'pending') { continue }
        $depsMet = $true
        foreach ($d in @($t.Deps)) { if ($passedIds -notcontains $d) { $depsMet = $false; break } }
        if (-not $depsMet) { continue }
        if ($t.Type -eq 'checkpoint') { $awaiting.Add($t.Id) } else { $ready.Add($t.Id) }
    }
    $ready    = @($ready | Sort-Object)
    $awaiting = @($awaiting | Sort-Object)

    # Só tasks 'agent': um checkpoint é decisão humana, não tem saída de subagente para gravar.
    $missing = @($tasks |
            Where-Object { $_.Type -eq 'agent' -and $_.Status -eq 'passed' -and [string]::IsNullOrWhiteSpace($_.Output) } |
            ForEach-Object { $_.Id } | Sort-Object)

    # Ledger das chamadas do predicado (ver Add-OrchestrationModeCall): mora ao lado do STATE, e é
    # lido aqui para o painel poder acusar re-invocação com entradas divergentes.
    $modeCalls = @()
    if (-not [string]::IsNullOrWhiteSpace($StatePath)) {
        $dir = Split-Path -Parent $StatePath
        if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) {
            $modeCalls = @(Get-OrchestrationModeCall -StateDir $dir)
        }
    }

    $passed = @($tasks | Where-Object { $_.Status -eq 'passed' }).Count
    $failed = @($tasks | Where-Object { $_.Status -eq 'failed' }).Count
    # Não-terminal, não `-eq 'pending'`: um status desconhecido (typo, estado improvisado) precisa
    # contar como trabalho aberto. Contando só 'pending', o painel dizia `done` com task em aberto.
    $pending = @($tasks | Where-Object { $_.Status -ne 'passed' -and $_.Status -ne 'failed' }).Count

    # 'no-state' ANTES de tudo: sem task nenhuma não há o que despachar, mas também não há nada
    # concluído — 0/0 não é sucesso, é ausência de STATE.
    $next =
        if ($tasks.Count -eq 0)                   { 'no-state' }
        elseif ($ready.Count -gt 0)               { $ready[0] }
        elseif ($awaiting.Count -gt 0)            { 'awaiting-approval' }
        elseif ($pending -gt 0 -or $failed -gt 0) { 'blocked' }
        else                                      { 'done' }

    return [pscustomobject]@{
        Objective        = [string]$objective
        Total            = [int]$tasks.Count
        Passed           = [int]$passed
        Failed           = [int]$failed
        Pending          = [int]$pending
        Awaiting         = [int]$awaiting.Count
        IgnoredLines     = [int]$ignored
        Tasks            = $tasks
        ReadyTasks       = @($ready)
        AwaitingApproval = @($awaiting)
        MissingOutputs   = @($missing)
        # Ledger das chamadas do predicado, lido do mesmo diretório do STATE. Fica no $Status (e não
        # dentro do Format-*) para o painel seguir sendo pura formatação do que recebe.
        ModeCalls        = @($modeCalls)
        NextTask         = [string]$next
    }
}

function Test-TaskGate {
    <#
    .SYNOPSIS
        Gate determinístico do resultado de uma task: passa só se TODOS os critérios obrigatórios
        forem $true no -Result. Critério obrigatório ausente no -Result conta como FALHA (nunca passa
        por omissão). O gate semântico entra como mais um critério booleano (ex.: ReviewApproved) ao
        ser incluído em -Required. Puro.
    .OUTPUTS
        [pscustomobject] { Passed=[bool]; Failed=[string[]]; Checked=[string[]] }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Result,
        [string[]]$Required = $script:DefaultGateCriteria
    )

    function Get-CriterionValue($obj, [string]$key) {
        if ($obj -is [System.Collections.IDictionary]) {
            if ($obj.Contains($key)) { return [bool]$obj[$key] }
            return $null
        }
        $prop = $obj.PSObject.Properties[$key]
        if ($prop) { return [bool]$prop.Value }
        return $null
    }

    $checked = @($Required | Sort-Object -Unique)
    $failed = foreach ($c in $checked) {
        $v = Get-CriterionValue $Result $c
        if ($v -ne $true) { $c }   # ausente ($null) ou $false -> falha
    }
    $failed = @($failed)

    return [pscustomobject]@{
        Passed  = [bool]($failed.Count -eq 0)
        Failed  = $failed
        Checked = $checked
    }
}

function Get-OrchestrationMode {
    <#
    .SYNOPSIS
        Decide o REGIME antes de decompor: 'solo' | 'minimo' (+worktree/+checkpoint) | 'completo'.
        Puro, sem I/O.

        O regime sai de um PREDICADO OBSERVÁVEL, e não de "o objetivo se decompõe em N tasks?": quem
        julga isso é o líder que já quer decompor. Orquestrar sem fronteira material custa mais e não
        compra qualidade; os números estão em postures/orchestration.md §O registro das medições.

    .PARAMETER Disciplines
        Disciplinas DISTINTAS que o objetivo toca (ex.: 'code','data','infra','doc','ui').
        Contagem >= 2 pede REVISÃO (modo mínimo). Não é fronteira de decomposição: contar disciplinas
        não mede se o trabalho cabe.
    .PARAMETER FitsSingleContext
        $true se o material necessário (arquivos a ler + a produzir) cabe no contexto de UM agente.
        $false é a ÚNICA fronteira de máquina de estado, mas é auto-relato: sozinho não abre o
        'completo', precisa de -ReductionAttempted.
    .PARAMETER ReductionAttempted
        $true se a REDUÇÃO já foi tentada e falhou: você escreveu (ou tentou escrever) a ferramenta
        que resolveria o material e ela não deu conta. É o que destrava o 'completo'.

        VOLUME NÃO É A PERGUNTA; IRREDUTIBILIDADE É. Corpora feitos para não caber num contexto caíram
        para ~100 linhas de parser (o pior, 1200 funções e 186k tokens, saiu 1230/1230 no braço solo), e
        no único caso que exerceu a fronteira o regime particionado empatou em recall (1/14 contra 1/14)
        gastando 4,5x. Irredutibilidade não é computável; "você tentou reduzir?" é um fato que o
        chamador tem ou não tem, e por isso é ele que destrava o regime caro.
    .PARAMETER IsolationRequired
        $true se tasks escrevem nos MESMOS arquivos em paralelo. Exige WORKTREE, não máquina de
        estado, e por isso NÃO escala para 'completo'.
    .PARAMETER OutwardAction
        $true se o objetivo inclui ação outward (publicar, enviar, deploy, PR, push em repo público)
        — exige PARADA para o humano. Não escala para 'completo': a parada é barata, o STATE é caro.
    .OUTPUTS
        [pscustomobject] { Mode; Reason; Signals }
          solo              -> Agent direto, sem STATE, sem gate. Nenhuma fronteira observável.
          minimo            -> executor + 1 revisor fresh-context. Sem STATE de 5 tasks.
          minimo+worktree   -> idem, com cada task concorrente em worktree próprio e merge no fim.
          minimo+checkpoint -> idem, com parada obrigatória para o humano antes de cada ação outward.
          completo          -> o ciclo do protocolo (decompor/STATE/gate/checkpoint).

        Os sufixos COMPÕEM ('minimo+worktree+checkpoint' é regime legítimo): cada um nomeia um
        mecanismo ORTOGONAL e barato, e fazer um vencer o outro perderia o que o perdedor comprava.
    #>
    [CmdletBinding()]
    param(
        [string[]]$Disciplines = @(),
        [bool]$FitsSingleContext = $true,
        [bool]$ReductionAttempted = $false,
        [bool]$IsolationRequired = $false,
        [bool]$OutwardAction = $false
    )

    $distinct = @($Disciplines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                  ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object -Unique)

    $signals = [pscustomobject]@{
        DisciplineCount   = $distinct.Count
        Disciplines       = $distinct
        FitsSingleContext = $FitsSingleContext
        ReductionAttempted = $ReductionAttempted
        # Nasce SEMPRE, vazia quando não houve negativa: propriedade que só existe às vezes LANÇA
        # sob Set-StrictMode.
        CompletoNegado = ''
        IsolationRequired = $IsolationRequired
        OutwardAction     = $OutwardAction
    }

    # A ÚNICA fronteira de máquina de estado: o material não cabe no contexto de um agente E a redução
    # foi tentada e falhou. Disciplinas pedem revisão e isolamento pede worktree: os dois são baratos e
    # não puxam STATE. Sem a tentativa de redução, cai para o que os demais sinais derem.
    if (-not $FitsSingleContext -and -not $ReductionAttempted) {
        $signals.CompletoNegado = 'reducao-nao-tentada'
    }

    if (-not $FitsSingleContext -and $ReductionAttempted) {
        $motivos = @('o material não cabe no contexto de um agente E a redução foi tentada e falhou')
        # Isolamento sozinho não chega aqui, mas quando acompanha o material que não cabe ele
        # continua sendo um requisito do plano — some da Reason e o líder perde a instrução.
        if ($IsolationRequired) { $motivos += 'e tasks concorrentes exigem isolamento (worktree)' }
        return [pscustomobject]@{
            Mode    = 'completo'
            Reason  = 'fronteira de máquina de estado: ' + ($motivos -join ' · ')
            Signals = $signals
        }
    }

    # Sufixos do modo mínimo: mecanismos ORTOGONAIS e baratos (isolar escrita concorrente; parar para o
    # humano). Compõem em vez de disputar: fazer um vencer o outro descartaria o mecanismo do perdedor.
    $sufixos = @()
    $porques = @()
    # Quando o 'completo' foi negado por falta do fato, o líder tem de saber DISSO — senão lê o
    # 'minimo' como se nenhuma fronteira tivesse sido alegada, e a instrução (tente o script) some.
    $negado = if ($signals.CompletoNegado) {
        ' · `completo` NÃO liberado: -FitsSingleContext $false é auto-relato e a redução não foi tentada — escreva a ferramenta que resolveria o material (rodada 3: três corpora feitos para não caber, os três derrotados por ~100 linhas de parser) e só volte com -ReductionAttempted $true se ela falhar'
    } else { '' }
    if ($IsolationRequired) {
        $sufixos += 'worktree'
        $porques += 'escrita concorrente: cada task em worktree próprio e merge no fim (isolamento, não máquina de estado)'
    }
    if ($OutwardAction) {
        $sufixos += 'checkpoint'
        $porques += 'ação outward: PARADA obrigatória para o humano antes de cada passo que sai da máquina'
    }

    if ($sufixos.Count -gt 0) {
        return [pscustomobject]@{
            Mode    = 'minimo+' + ($sufixos -join '+')
            Reason  = 'executor + 1 revisor fresh-context · ' + ($porques -join ' · ') + $negado
            Signals = $signals
        }
    }

    # Sem fronteira estrutural: o que se paga é a revisão com repertório externo, não a decomposição.
    if ($distinct.Count -ge 2) {
        return [pscustomobject]@{
            Mode    = 'minimo'
            Reason  = "sem fronteira estrutural, mas $($distinct.Count) disciplinas: executor + 1 revisor fresh-context com checklist" + $negado
            Signals = $signals
        }
    }

    return [pscustomobject]@{
        Mode    = 'solo'
        Reason  = 'nenhuma fronteira observável — orquestrar aqui custa sem comprar (ver ORCHESTRATE_BASELINE)' + $negado
        Signals = $signals
    }
}

function Get-OrchestrationStateDir {
    <#
    .SYNOPSIS
        PURA (só Test-Path). Onde o STATE desta orquestração deve morar: o diretório canônico em
        `.claude/sdd/orchestration/`, ou o fallback `.sdd-orchestration/` na raiz do projeto.

    .DESCRIPTION
        Fora de sessão interativa, o harness nega a escrita em `.claude/` (caminho protegido): a
        `permissions.allow` do projeto não resolve, e só `--dangerously-skip-permissions` grava, decisão
        que é do usuário. Sem o fallback, a cadeia morreria no Passo 2, antes do primeiro `Agent`.

        O preferido continua sendo o canônico; o fallback é anunciado, nunca silencioso.
    .OUTPUTS
        [pscustomobject] { Path; IsFallback; Canonical }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        # $true quando o chamador JÁ tentou gravar no canônico e foi negado. Sem isto o fallback
        # viraria o default silencioso — e aí o estado do SDD sairia de `.claude/` sem ninguém pedir.
        [switch]$CanonicalDenied
    )
    $canonical = Join-Path (Join-Path $ProjectRoot '.claude') 'sdd/orchestration'
    if (-not $CanonicalDenied) {
        return [pscustomobject]@{ Path = $canonical; IsFallback = $false; Canonical = $canonical }
    }
    return [pscustomobject]@{
        Path       = (Join-Path $ProjectRoot '.sdd-orchestration')
        IsFallback = $true
        Canonical  = $canonical
    }
}

function Get-OrchestrationLedgerPath {
    # PURA. O ledger fica ao lado do STATE, no diretório da orquestração.
    param([Parameter(Mandatory)][string]$StateDir)
    return (Join-Path $StateDir 'mode-ledger.jsonl')
}

function Add-OrchestrationModeCall {
    <#
    .SYNOPSIS
        Registra UMA chamada de Get-OrchestrationMode (entrada + Mode devolvido) no ledger.

    .DESCRIPTION
        O predicado é determinístico; a entrada dele, não: o líder pode chamá-lo de novo com um sinal
        trocado e reportar só o segundo veredito. O ledger deixa o rastro, e o painel acusa a
        divergência. Mora no CHAMADOR para Get-OrchestrationMode continuar pura e sem I/O.

        Ele REGISTRA, não trava: travar a segunda chamada impediria o caso legítimo de um fato novo
        corrigir um sinal.
    .OUTPUTS
        [string] caminho do ledger.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StateDir,
        [Parameter(Mandatory)][psobject]$Mode,
        [string[]]$Disciplines = @(),
        [bool]$FitsSingleContext = $true,
        [bool]$ReductionAttempted = $false,
        [bool]$IsolationRequired = $false,
        [bool]$OutwardAction = $false
    )
    if (-not (Test-Path -LiteralPath $StateDir -PathType Container)) {
        New-Item -ItemType Directory -Path $StateDir -Force | Out-Null
    }
    $path = Get-OrchestrationLedgerPath -StateDir $StateDir
    $registro = [ordered]@{
        mode               = [string]$Mode.Mode
        disciplines        = @($Disciplines)
        fitsSingleContext  = $FitsSingleContext
        reductionAttempted = $ReductionAttempted
        isolationRequired  = $IsolationRequired
        outwardAction      = $OutwardAction
    }
    # JSONL: uma linha por chamada, append puro. Sem timestamp — o painel é determinístico, e a
    # ORDEM já é a informação (a última chamada é a que o líder reportou).
    Add-Content -LiteralPath $path -Value ($registro | ConvertTo-Json -Compress -Depth 5) -Encoding utf8
    return $path
}

function Get-OrchestrationModeCall {
    # Lê o ledger. Ausente/ilegível -> @() (não sei ≠ não houve, mas aqui o fail-safe é o silêncio:
    # acusar divergência sem dado seria pior que não acusar).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StateDir)

    $path = Get-OrchestrationLedgerPath -StateDir $StateDir
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
    $out = [System.Collections.Generic.List[psobject]]::new()
    foreach ($line in (Get-Content -LiteralPath $path -ErrorAction SilentlyContinue)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $out.Add(($line | ConvertFrom-Json)) } catch { continue }
    }
    return @($out)
}

function Test-OrchestrationModeDivergence {
    <#
    .SYNOPSIS
        PURA. Dadas as chamadas do ledger, houve re-invocação com entradas divergentes?
    .OUTPUTS
        [pscustomobject] { Diverged; Count; Modes }
        Diverged = $true quando há >1 chamada E os sinais informados mudaram entre elas.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][psobject[]]$Calls)

    $c = @($Calls)
    # Duas chamadas IDÊNTICAS não são divergência: repetir o mesmo predicado é ruído, não re-roll.
    $assinaturas = @($c | ForEach-Object {
            '{0}|{1}|{2}|{3}|{4}' -f (@($_.disciplines) -join ','), $_.fitsSingleContext,
            $_.reductionAttempted, $_.isolationRequired, $_.outwardAction
        } | Sort-Object -Unique)
    return [pscustomobject]@{
        Diverged = ($c.Count -gt 1 -and $assinaturas.Count -gt 1)
        Count    = $c.Count
        Modes    = @($c | ForEach-Object { [string]$_.mode })
    }
}

function Format-OrchestrationReport {
    <#
    .SYNOPSIS
        Painel determinístico do estado da orquestração (sem timestamp). Marca por task:
        ✓ passed · ✗ failed · • ready · ⏸ awaiting-approval (checkpoint) · – pending.
    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][psobject]$Status)

    $ready = @($Status.ReadyTasks)
    # Retrocompat com um $Status montado à mão (sem o campo): trata como lista vazia.
    # O @() envolve a expressão INTEIRA: um `if` que devolve array de 1 item o desembrulha para
    # escalar, e aí `.Count` não existe sob Set-StrictMode.
    $awaiting = @(if ($Status.PSObject.Properties['AwaitingApproval']) { $Status.AwaitingApproval } else { @() })

    # Retrocompat com $Status montado à mão, igual ao AwaitingApproval acima.
    $ignoredLines = if ($Status.PSObject.Properties['IgnoredLines']) { [int]$Status.IgnoredLines } else { 0 }
    $missing = @(if ($Status.PSObject.Properties['MissingOutputs']) { $Status.MissingOutputs } else { @() })

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    $header = if ([string]::IsNullOrWhiteSpace($Status.Objective)) { '(sem objective)' } else { $Status.Objective }
    [void]$sb.Append("ORCHESTRATE — $header`n")
    if ([int]$Status.Total -eq 0) {
        [void]$sb.Append("  Nenhuma task carregada — o STATE não existe, está vazio ou não foi parseado.`n")
        [void]$sb.Append("  Confira o caminho do STATE e a indentação do bloco ``tasks:``.`n")
    }
    foreach ($t in @($Status.Tasks)) {
        $mark =
            if ($t.Status -eq 'passed')        { '✓' }
            elseif ($t.Status -eq 'failed')    { '✗' }
            elseif ($awaiting -contains $t.Id) { '⏸' }
            elseif ($ready -contains $t.Id)    { '•' }
            else                               { '–' }
        $deps = if (@($t.Deps).Count -gt 0) { ($t.Deps -join ', ') } else { '—' }
        $state =
            if ($t.Status -ne 'pending')       { $t.Status }
            elseif ($awaiting -contains $t.Id) { 'awaiting-approval' }
            elseif ($ready -contains $t.Id)    { 'ready' }
            else                               { $t.Status }
        [void]$sb.Append("  [$mark] $($t.Id)   (deps: $deps)   $state`n")
    }
    [void]$sb.Append("Progresso: $($Status.Passed)/$($Status.Total) passed · $($ready.Count) ready · $($awaiting.Count) awaiting · $($Status.Pending) pending · $($Status.Failed) failed`n")
    if ($ignoredLines -gt 0) {
        [void]$sb.Append("ATENÇÃO: $ignoredLines linha(s) do STATE não reconhecida(s) — task pode ter sido perdida. Verifique a indentação.`n")
    }
    # Retrocompat, igual aos campos acima: $Status montado à mão não tem ModeCalls.
    $modeCalls = @(if ($Status.PSObject.Properties['ModeCalls']) { $Status.ModeCalls } else { @() })
    $div = Test-OrchestrationModeDivergence -Calls $modeCalls
    if ($div.Diverged) {
        [void]$sb.Append("ATENÇÃO: o predicado de regime foi chamado $($div.Count) vezes com entradas DIVERGENTES ($($div.Modes -join ' -> ')) — a função é determinística, a entrada dela não é. Confira se o sinal que mudou é fato novo ou conveniência.`n")
    }
    if ($missing.Count -gt 0) {
        [void]$sb.Append("ATENÇÃO: $($missing.Count) task(s) aprovada(s) sem ``output`` no STATE ($($missing -join ', ')) — a saída do subagente foi julgada e não foi para o disco; o texto final NÃO está no transcript.`n")
    }
    [void]$sb.Append("Próximo: $($Status.NextTask)`n")
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    return $sb.ToString()
}

function ConvertTo-OrchestrationMermaid {
    <#
    .SYNOPSIS
        O mesmo estado do Format-OrchestrationReport, como grafo Mermaid (`flowchart TD`): um nó por
        task, uma aresta `dep --> task` por dependência, uma classe por estado. Pura e determinística:
        mesma entrada, mesmo texto (ordem das tasks como veio do Status, sem timestamp, quebras LF).
    .DESCRIPTION
        O estado de cada nó segue a MESMA precedência do painel em texto, para os dois nunca
        discordarem: status não-pending vence; pending vira awaiting-approval (checkpoint pronto),
        ready (despachável) ou fica pending. Status fora do conjunto conhecido ganha a classe
        `unknown` em vez de sumir: é o mesmo modo de falha que a contagem não-terminal corrige.

        Dep que aponta para task inexistente vira nó `missing` (tracejado) — no grafo, a aresta para o
        vazio é justamente o que o leitor precisa ver.

        Id de task vira id de nó Mermaid só com [A-Za-z0-9_] (prefixo `t_`); o rótulo mostra o Id
        original. Aspas e `<>` do rótulo são trocadas por entidades para não quebrar o parser.
    .PARAMETER Fenced
        Envolve a saída num bloco ```mermaid, pronto para colar em Markdown.
    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Status,
        [switch]$Fenced
    )

    $ready    = @($Status.ReadyTasks)
    $awaiting = @(if ($Status.PSObject.Properties['AwaitingApproval']) { $Status.AwaitingApproval } else { @() })
    $tasks    = @($Status.Tasks)
    $known    = @('passed', 'failed', 'pending', 'ready', 'awaiting-approval', 'running', 'blocked')

    # Id -> id de nó, com desempate: `a-b` e `a_b` sanitizam igual e virariam UM nó só.
    $nodeMap  = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    $usedIds  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $nodeId = {
        param([string]$Id)
        if ($nodeMap.ContainsKey($Id)) { return $nodeMap[$Id] }
        $base = 't_' + ($Id -replace '[^A-Za-z0-9_]', '_')
        $cand = $base; $n = 2
        while (-not $usedIds.Add($cand)) { $cand = "${base}_$n"; $n++ }
        $nodeMap[$Id] = $cand
        return $cand
    }
    $label = {
        param([string]$Text)
        $Text.Replace('&', '&amp;').Replace('"', '&quot;').Replace('<', '&lt;').Replace('>', '&gt;')
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    if ($Fenced) { $lines.Add('```mermaid') }
    $lines.Add('flowchart TD')
    # accTitle/accDescr: sintaxe padrão do Mermaid, viram <title>/<desc> do SVG.
    $lines.Add('  accTitle: Estado do orchestrate')
    $lines.Add("  accDescr: $($tasks.Count) tasks do STATE, uma aresta por dependência; o rótulo e a cor de cada nó dão o estado.")
    $lines.Add('  classDef passed fill:#d7f0dd,stroke:#2e7d32,color:#1b3d20')
    $lines.Add('  classDef failed fill:#f8d7da,stroke:#c62828,color:#5c1a1a')
    $lines.Add('  classDef ready fill:#dbe9f8,stroke:#1565c0,color:#0d2c4d')
    $lines.Add('  classDef awaiting fill:#fff3cd,stroke:#b7791f,color:#4d3800')
    $lines.Add('  classDef pending fill:#eeeeee,stroke:#757575,color:#333333')
    $lines.Add('  classDef unknown fill:#ffffff,stroke:#6a1b9a,color:#3c0f57,stroke-width:2px')
    $lines.Add('  classDef missing fill:#ffffff,stroke:#9e9e9e,color:#616161,stroke-dasharray:4 3')

    if ($tasks.Count -eq 0) {
        $lines.Add('  vazio["sem tasks: o STATE não existe, está vazio ou não foi parseado"]:::unknown')
        if ($Fenced) { $lines.Add('```') }
        return (($lines -join "`n") + "`n")
    }

    $ids = @($tasks | ForEach-Object { [string]$_.Id })
    foreach ($t in $tasks) {
        $state =
            if ($t.Status -ne 'pending')       { [string]$t.Status }
            elseif ($awaiting -contains $t.Id) { 'awaiting-approval' }
            elseif ($ready -contains $t.Id)    { 'ready' }
            else                               { 'pending' }
        $class =
            switch ($state) {
                'passed'            { 'passed' }
                'failed'            { 'failed' }
                'ready'             { 'ready' }
                'awaiting-approval' { 'awaiting' }
                'pending'           { 'pending' }
                default             { if ($known -contains $state) { 'pending' } else { 'unknown' } }
            }
        $text = (& $label ([string]$t.Id)) + '<br/>' + (& $label $state)
        $lines.Add("  $(& $nodeId ([string]$t.Id))[""$text""]:::$class")
    }

    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($t in $tasks) {
        foreach ($d in @($t.Deps)) {
            if ([string]::IsNullOrWhiteSpace([string]$d)) { continue }
            if (($ids -notcontains [string]$d) -and -not $missing.Contains([string]$d)) { $missing.Add([string]$d) }
        }
    }
    foreach ($m in $missing) {
        $lines.Add("  $(& $nodeId $m)[""$(& $label $m)<br/>inexistente""]:::missing")
    }

    foreach ($t in $tasks) {
        foreach ($d in @($t.Deps)) {
            if ([string]::IsNullOrWhiteSpace([string]$d)) { continue }
            $lines.Add("  $(& $nodeId ([string]$d)) --> $(& $nodeId ([string]$t.Id))")
        }
    }

    if ($Fenced) { $lines.Add('```') }
    return (($lines -join "`n") + "`n")
}
