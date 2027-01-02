<#
.SYNOPSIS
  Cria/equipa um projeto com o scaffold SDD (.claude/ + AGENTS.md + CLAUDE.md). Roda em pwsh,
  multiplataforma.

.DESCRIPTION
  Ponte instalador -> scaffold: espelha templates/project-scaffold para o diretório-alvo,
  reutilizando as funções puras do instalador (Get-BaselineMap, Install-BaselineItem) —
  mesma idempotência, backup e merge de .json. Cria o diretório se não existir e,
  opcionalmente, inicializa um repositório git.

  Seguro em diretório já existente: cada arquivo é comparado por hash; idênticos são
  pulados e os que diferem recebem backup antes de sobrescrever. README.md do template
  não é copiado (descreve o scaffold, não o projeto).

.PARAMETER Path
  Diretório do projeto. Criado se não existir. Default: diretório atual.

.PARAMETER Update
  Atualiza um projeto EXISTENTE, PRESERVANDO o que você customizou. Exige o marcador
  .claude/.scaffold-version — recusa diretórios que não sejam um projeto scaffolded.

  Cada arquivo é classificado contra o .claude/.scaffold-manifest (o hash do que foi ENTREGUE
  na criação), o que torna o upgrade auto-contido — não precisa do template antigo, nem de git:
    intacto      você nunca mexeu          -> atualizado (fast-forward)
    novo         não existe no projeto     -> criado
    em-dia       já é o que o template quer-> pulado
    conflito     VOCÊ editou e o template também mudou -> PRESERVADO e listado, com o comando que mostra
                 a mudança do template (use -Force p/ sobrescrever). Só volta se o template mudar de novo
    customizado  VOCÊ editou e o template não mudou desde o último -Update -> PRESERVADO
    desconhecido projeto sem manifest (anterior à v0.8.18) -> PRESERVADO (fail-safe: não dá p/ saber)

  Arquivos SEUS, fora do template, nunca são tocados. O marcador e o manifest são reescritos ao fim.

.PARAMETER Force
  Só com -Update: sobrescreve TAMBÉM os arquivos que você customizou ('conflito'/'customizado'/
  'desconhecido') e recria os que você dispensou ('dispensado'), sempre com backup .bak-*. Sem esta
  flag, arquivos customizados são PRESERVADOS e apenas listados, e os dispensados seguem fora.

.PARAMETER AllowNested
  Aceita, sem perguntar, criar o projeto numa SUBPASTA de mesmo nome (ex.: estar em 'meu-projeto\'
  e rodar -Path meu-projeto -> 'meu-projeto\meu-projeto'). Sem esta flag, esse caso pede confirmação
  (e, em modo não-interativo, é recusado) — evita o projeto aninhado criado por engano.

.PARAMETER Profile
  Perfil do scaffold: mvp (default) | full.

  mvp   O DEFAULT. Entrega as rules do NÚCLEO (workflow-sdd, project-context, cli-first, tooling), o
        predicado do /complementary-repos e as 2 rules de área (docs-first, kb-taxonomy, que têm
        `paths:` e custam 0 de always-on); dos hooks, o curation-nudge, o supplement-hint e o
        complementary-repo-guard. Não entrega /orchestrate, /max nem as posturas da
        orquestração. São ~8k chars de rules a menos, e ~4,3k tokens a menos de contexto always-on:
        ~15,6k tok no full contra ~11,3k no mvp (estimativa, sem o ~/.claude de quem mede).
  full  Tudo. Opt-in, para projeto que já sabe que vai viver sob SDD por muito tempo.

  POR QUE mvp É O DEFAULT: nas medições pareadas o full custou mais (+32,9% em 9 tarefas, +40% por
  subagente em fan-out) com obediência idêntica às regras do núcleo. O número por tamanho de sessão está
  no docs/USO.md: em contexto grande o overhead cai a ~3,5%, e aí este eixo deixa de decidir.

  O que o mvp NÃO corta (de propósito): o pre-commit anti-segredo (.githooks/) continua — é a única
  peça de segurança do scaffold, e MVP é justo onde se commita segredo com pressa. Os guards
  secret-guard/destructive-guard vivem em ~/.claude (nível de usuário) e são herdados de qualquer jeito.

  O perfil é GRAVADO em .claude/.scaffold-version e o -Update o respeita. Para migrar depois: nsp <path> -Update -Profile full.

.PARAMETER Personal
  Para usar o Native-SDD num repositório cujo time não o adotou: nada do que ele cria aparece no git.
  Exige um repositório git que já exista. Tudo vai para .git/info/exclude (local do seu clone), os ganchos
  ficam em .claude/settings.local.json e o contrato em .claude/rules/native-sdd.md. O modo é gravado em
  .claude/.scaffold-version e o -Update o respeita.
  Limites: um worktree ou clone novo não leva os arquivos, e o git não guarda histórico deles.

  Sem -Personal, num projeto que já existe: arquivo do time nunca é trocado. Se ele já tem CLAUDE.md ou
  AGENTS.md, o contrato vai para .claude/rules/native-sdd.md, e as regras dele vencem em conflito.

.PARAMETER Git
  Inicializa git (init + commit inicial) se ainda não for um repositório.

.PARAMETER Open
  Abre o VS Code (code) no projeto ao terminar, se ele estiver no PATH (o onboarding não o
  instala). Ignorado em -Check/-DryRun.

.PARAMETER Check
  Não escreve nada; só relata o que falta.

.PARAMETER DryRun
  Mostra cada ação que faria, sem executar.

.PARAMETER Help
  Mostra esta ajuda.

.EXAMPLE
  .\new-project.ps1 -Path C:\dev\meu-projeto        # cria e equipa
  .\new-project.ps1 -Path . -Git                    # no dir atual + git init
  .\new-project.ps1 -Path C:\dev\do-time -Personal # num repositório do time, sem nada aparecer no git
  .\new-project.ps1 -Path C:\dev\x -Check           # só verifica
  .\new-project.ps1 -Path C:\dev\x -DryRun          # simula
  .\new-project.ps1 -Path C:\dev\x -Update          # atualiza, preservando o que você customizou
  .\new-project.ps1 -Path C:\dev\x -Update -DryRun  # mostra o que o update mudaria
  .\new-project.ps1 -Path C:\dev\x -Update -Force   # sobrescreve TAMBÉM o customizado (com backup)

.NOTES
  Depois de criado, abra o Claude Code no projeto e rode /setup para preencher o contexto (ou /adapt, se o
  projeto já tem código).
#>
[CmdletBinding()]
param(
    [string]$Path = '.',
    # Variável '$ScaffoldProfile' (o usuário digita -Profile): $Profile colidiria com a automática $PROFILE.
    # O -Update herda o perfil do .scaffold-version; só um -Profile explícito o altera.
    [ValidateSet('full', 'mvp')][Alias('Profile')][string]$ScaffoldProfile = 'mvp',
    [switch]$Update,
    [switch]$Force,
    [switch]$AllowNested,
    [switch]$Personal,
    [switch]$Git,
    [switch]$Open,
    [switch]$Check,
    [switch]$DryRun,
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Help) {
    Get-Help $PSCommandPath -Detailed
    return
}

# Reusa os helpers puros/testados do instalador.
. (Join-Path $PSScriptRoot 'windows\lib.ps1')

# --- Guarda de runtime: Windows PowerShell 5.1 -> relança em pwsh --------
# O 5.1 ainda é o `powershell.exe` padrão em muita máquina, mas não é runtime suportado: reexecuta em pwsh.
# Este bloco só é alcançável porque o arquivo tem BOM UTF-8: sem ele o PARSER do 5.1 morre. Ver
# Get-RelaunchArgList em windows/lib.ps1.
if ($PSVersionTable.PSVersion.Major -lt 6) {
    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if (-not $pwshCmd) {
        Write-Step FAIL "Windows PowerShell $($PSVersionTable.PSVersion) não é suportado, e o pwsh (PowerShell 7) não está instalado."
        Write-Step INFO 'Instale com: winget install Microsoft.PowerShell — ou rode o onboarding (onboarding\install.ps1), que já o instala.'
        exit 2
    }
    # Sem $pwshCmd.Version: para um .exe o Get-Command devolve 0.0.0.0.
    Write-Step INFO "Windows PowerShell $($PSVersionTable.PSVersion) não é suportado — relançando em $($pwshCmd.Source)..."
    $fwd = Get-RelaunchArgList -Bound $PSBoundParameters -ScriptPath $PSCommandPath
    # O processo filho herda o diretório atual, então -Path relativo continua resolvendo igual.
    & $pwshCmd.Source @fwd
    exit $LASTEXITCODE
}

Write-Host ''
Write-Host '╔══════════════════════════════════════════╗'
if ($Update) {
    Write-Host '║   Atualizar projeto · scaffold SDD (A7)   ║'
} else {
    Write-Host '║   Novo projeto · scaffold SDD (A5)        ║'
}
Write-Host '╚══════════════════════════════════════════╝'

$RepoRoot   = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$SourceRoot = Join-Path $RepoRoot 'templates\project-scaffold'
$FrameworkVersion = Get-FrameworkVersion -RepoRoot $RepoRoot
# Commit do framework (se o clone for um repo git); senão 'unknown'.
$FrameworkCommit = 'unknown'
if (Test-CommandExists 'git') {
    $rev = git -C $RepoRoot rev-parse --short HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $rev) { $FrameworkCommit = $rev.Trim() }
}

if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container)) {
    Write-Step FAIL "Scaffold não encontrado: $SourceRoot"
    exit 2
}

$action = if ($Update) { 'ATUALIZAÇÃO' } else { 'CRIAÇÃO' }
$mode = if ($Check) { 'CHECK (sem alterações)' } elseif ($DryRun) { 'DRY-RUN (sem alterações)' } else { $action }

Write-Host ''
Write-Step INFO "Modo: $mode | Git: $Git"
Write-Step INFO "PowerShell: $($PSVersionTable.PSVersion) | ExecutionPolicy: $(Get-ExecutionPolicy)"
Write-Step INFO "Origem: $SourceRoot"

# Terminal de verdade = pode perguntar. SDD_ASSUME_INTERACTIVE=1 é o seam de teste (stdin por pipe).
$script:IsInteractive = ($env:SDD_ASSUME_INTERACTIVE -eq '1') -or
                        ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected)

# --- Nome do projeto: pergunta em vez de assumir --------------------------
# `nsp` sem -Path pergunta em vez de equipar a pasta atual em silêncio; Enter equipa a atual.
# Só na CRIAÇÃO interativa: -Update opera sobre projeto existente, e -Check/-DryRun não escrevem.
if (-not $Update -and -not $Check -and -not $DryRun -and
    -not $PSBoundParameters.ContainsKey('Path') -and $script:IsInteractive) {

    Write-Host ''
    Write-Host '  Nome do projeto ' -NoNewline
    Write-Host '(vira a pasta e o nome do projeto)' -ForegroundColor DarkGray
    Write-Host "  Enter = equipar a pasta atual ($((Get-Location).Path))" -ForegroundColor DarkGray
    $resposta = (Read-Host '  Nome').Trim()

    if ($resposta) {
        $nomeOk = Test-ProjectNameValid -Name $resposta
        if (-not $nomeOk.Valid) {
            Write-Step FAIL "nome inválido — $($nomeOk.Reason)"
            exit 2
        }
        $Path = $resposta
        Write-Step OK "projeto: $Path"
    }
    else {
        Write-Step OK "equipando a pasta atual: $((Get-Location).Path)"
    }
}

# --- Validação do nome (venha do prompt, de -Path, ou do default) ---------
# Vale também para -Path: um nome que o Windows recusa viraria erro obscuro de filesystem.
$nomeFinal = Split-Path -Leaf ($Path.TrimEnd('\', '/'))
$valid = Test-ProjectNameValid -Name $nomeFinal
if (-not $valid.Valid) {
    Write-Step FAIL "nome de projeto inválido ('$nomeFinal') — $($valid.Reason)"
    exit 2
}

# --- Guarda de aninhamento por nome duplicado -----------------------------
# `nsp meu-projeto` rodado DENTRO de 'meu-projeto\' criaria 'meu-projeto\meu-projeto', com dois CLAUDE.md
# carregados. Confirma (interativo) ou recusa (não-interativo, salvo -AllowNested).
$cwd = (Get-Location).Path
if (-not $Update -and
    -not (Test-Path -LiteralPath $Path -PathType Container) -and
    (Test-SameNameNesting -Path $Path -CurrentDir $cwd)) {

    $wouldBe = Join-Path $cwd $Path
    Write-Host ''
    Write-Step WARN "Você está em '$cwd' e pediu -Path '$Path'."
    Write-Step WARN "Isso criaria '$wouldBe' — projeto ANINHADO (a raiz não seria a pasta atual)."

    # Uma fonte só para o predicado: duplicar é como o drift nasce.
    $interactive = $script:IsInteractive
    if ($Check -or $DryRun) {
        Write-Step INFO "Em execução real, isto pediria confirmação (ou use -Path . para equipar a pasta atual)."
    }
    elseif ($AllowNested) {
        Write-Step INFO '-AllowNested: seguindo com a subpasta, como pedido.'
    }
    elseif (-not $interactive) {
        Write-Step FAIL 'Ambíguo em modo não-interativo. Use -Path . (equipar a pasta atual) ou -AllowNested (criar a subpasta mesmo).'
        exit 2
    }
    else {
        Write-Host ''
        Write-Host "  [1] Equipar a pasta ATUAL   -> $cwd   (provavelmente o que você quer)"
        Write-Host "  [2] Criar a subpasta mesmo  -> $wouldBe"
        Write-Host '  [3] Cancelar'
        # I/O numa linha; a decisão (e o default fail-closed) vive em Resolve-NestingChoice (testada).
        switch (Resolve-NestingChoice -Choice (Read-Host 'Escolha [1/2/3]')) {
            'use-current' { $Path = '.'; Write-Step OK "equipando a pasta atual: $cwd" }
            'nested'      { Write-Step OK "criando a subpasta: $wouldBe" }
            default       { Write-Step INFO 'cancelado — nada foi escrito.'; exit 0 }
        }
    }
}

# --- Resolve o diretório-alvo (pode ainda não existir) -------------------
$dirExists = Test-Path -LiteralPath $Path -PathType Container
if ($Update -and -not $dirExists) {
    # -Update opera sobre um projeto EXISTENTE; nunca cria diretório.
    Write-Step FAIL "diretório não existe: $Path — use o modo de criação (sem -Update)"
    exit 2
}
if (-not $dirExists) {
    if ($Check)      { Write-Step INFO "diretório alvo faltando: $Path (seria criado)" }
    elseif ($DryRun) { Write-Step DRY  "mkdir $Path" }
    else {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        Write-Step OK "diretório criado: $Path"
        $dirExists = $true
    }
}
# Caminho absoluto. Em Check/DryRun o dir pode não existir: resolve à mão.
$DestRoot = if (Test-Path -LiteralPath $Path) {
    (Resolve-Path -LiteralPath $Path).Path
} elseif ([System.IO.Path]::IsPathRooted($Path)) {
    [System.IO.Path]::GetFullPath($Path)
} else {
    [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path))
}
Write-Step INFO "Destino: $DestRoot"

# Scaffold dentro de scaffold: legítimo em monorepo, mas o Claude Code carrega os DOIS contratos. Avisa,
# nunca barra.
if (-not $Update) {
    $ancestor = Find-ScaffoldedAncestor -Dir $DestRoot
    if ($ancestor) {
        Write-Step WARN "'$DestRoot' fica DENTRO de um projeto scaffolded ('$ancestor')."
        Write-Step WARN 'O agente pode carregar os dois AGENTS.md/CLAUDE.md na mesma sessão. Intencional? (monorepo) Senão, cancele e escolha outro destino.'
    }
}

function Update-Placement {
    # Os parâmetros que o Add-ScaffoldTeamFile tira do disco e do git.
    param([AllowNull()][hashtable]$Manifest)
    $todos = @(Get-BaselineMap -SourceRoot $SourceRoot -DestRoot $DestRoot)
    $fora = @($todos | Where-Object { -not (Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile) } | ForEach-Object { $_.Rel })
    $doGit = @(if ($Placement -and $Placement.Personal) { git -C $DestRoot -c core.quotePath=false ls-files 2>$null | ForEach-Object { $_ -replace '/', '\' } })
    Add-ScaffoldTeamFile -Map @($todos | Where-Object { $_.Rel -notin $fora }) -Manifest $Manifest -Placement $Placement `
        -ProfileName $ScaffoldProfile -RemovedRel $fora -Tracked $doGit
}

# --- Projeto que já existia: o que é do time e para onde vai o contrato ---
$prev = Read-ScaffoldVersion -Path $DestRoot
$PrimeiraVez = -not $Update -and -not $prev -and -not (Read-ScaffoldManifest -Path $DestRoot)
$Placement = if ($prev) { $prev.Placement } else { $null }
$temRepo = Test-Path -LiteralPath (Join-Path $DestRoot '.git')
if ($Personal) {
    if (-not $temRepo -or -not (Test-CommandExists 'git')) {
        Write-Step FAIL "-Personal é para um repositório git que já existe, e $DestRoot não é a raiz de um."
        Write-Step INFO 'projeto novo: rode sem -Personal (com -Git, se quiser o repositório criado).'
        exit 2
    }
    if (-not $PrimeiraVez -and -not ($Placement -and $Placement.Personal)) {
        Write-Step FAIL 'este projeto já tem o Native-SDD no modo compartilhado: -Personal só vale na primeira instalação.'
        exit 2
    }
}
elseif (-not $Update -and $Placement -and $Placement.Personal) {
    Write-Step INFO 'este clone está no modo pessoal, e continua nele. Para instalar para o time, rode num clone novo, sem -Personal.'
}

# --- Guarda + relatório do modo -Update (upgrade dirigido por diff) -------
if ($Update) {

    # O -Update HERDA o perfil gravado. PSBoundParameters usa o nome canônico ('ScaffoldProfile'), mesmo
    # quando o usuário digita o alias `-Profile`.
    if (-not $PSBoundParameters.ContainsKey('ScaffoldProfile')) {
        if ($prev) {
            $ScaffoldProfile = $prev.Profile
            Write-Step INFO "perfil do projeto: $ScaffoldProfile (do .scaffold-version; use -Profile para mudar)"
        }
        else {
            # SEM marcador o default não vale: 'mvp' recortaria o plano e daria como ausente rule que está no disco.
            $ScaffoldProfile = 'full'
            Write-Step INFO 'sem perfil gravado (projeto anterior à v0.8.29): tratando como full — use -Profile mvp para enxugar'
        }
    }
    if (-not $prev) {
        # ADOÇÃO: projeto scaffolded anterior ao marcador. Adotar é seguro: sem manifest, tudo que difere cai em
        # 'desconhecido' -> preservado. O modo CRIAÇÃO sobrescreveria sem classificar.
        if (Test-ScaffoldedProject -Path $DestRoot) {
            Write-Step WARN "sem .claude\.scaffold-version, mas isto É um projeto scaffolded (tem .claude\rules\)."
            Write-Step OK   'ADOTANDO: nada que você tenha editado será sobrescrito; o marcador e o manifest são gravados ao fim.'
        }
        else {
            Write-Step FAIL "não é um projeto scaffolded: nem .claude\.scaffold-version nem .claude\rules\ em $DestRoot"
            Write-Step INFO 'para equipar um projeto do zero, rode sem -Update.'
            exit 2
        }
    }
    else {
        Write-Step INFO "Projeto gerado do framework commit: $($prev.FrameworkCommit) (em $($prev.GeneratedAt))"
        # 'unknown' = o campo não existia: "não sei", não "igual".
        $fromLabel = if ($prev.TemplateVersion -eq 'unknown') { 'desconhecida (projeto anterior à v0.8.17)' } else { "v$($prev.TemplateVersion)" }
        Write-Step INFO "Versão do template: $fromLabel -> v$FrameworkVersion (framework atual)"
    }

    # Classificação por arquivo (manifest $null = projeto legado, sem baseline -> tudo vira 'hold').
    $manifest = Read-ScaffoldManifest -Path $DestRoot
    if (-not $manifest) {
        Write-Step WARN 'sem .claude\.scaffold-manifest (projeto anterior à v0.8.18): não dá para saber o que VOCÊ editou.'
        Write-Step WARN 'Nada que difira será sobrescrito. O manifest é gravado ao fim — o próximo -Update já classifica.'
    }
    # Só onde já se registrou o que é do time: num projeto criado do zero, o homônimo segue 'desconhecido' e o
    # -Force continua podendo trocá-lo.
    if ($Placement) { $Placement = Update-Placement -Manifest $manifest }
    $upgrade = @(Get-ScaffoldUpgradePlan -SourceRoot $SourceRoot -DestRoot $DestRoot -Manifest $manifest -Profile $ScaffoldProfile -Placement $Placement)

    # O perfil filtra o PLANO, e não só a escrita: senão o -DryRun anunciaria ações que nunca executaria.
    # Filtra SÓ o que vem do template ($comFonte): filtrar o plano inteiro desligaria a RETIRADA de arquivo
    # entregue no passado e hoje fora do perfil.
    #
    # $comFonte = classes com fonte no template; as demais só existem no destino (Src $null).
    # 'customizado' e 'dispensado' entram para o -Force alcançá-las.
    $comFonte = @('novo', 'intacto', 'em-dia', 'conflito', 'desconhecido', 'customizado', 'dispensado')

    $upgrade = @($upgrade | Where-Object {
            $_.Class -notin $comFonte -or (Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile)
        })

    $script:UpgradeApply = @{}   # Rel -> $true para os que PODEM ser escritos
    foreach ($p in $upgrade | Where-Object { $_.Class -in $comFonte -and ($_.Action -eq 'apply' -or $Force) }) {
        $script:UpgradeApply[$p.Rel] = $true
    }

    # Rel -> Class, para a mensagem do SKIP dizer a verdade: nem tudo que não é 'apply' foi customizado
    # ('em-dia' e 'gerado' o usuário não editou).
    $script:UpgradeClass = @{}
    foreach ($p in $upgrade) { $script:UpgradeClass[$p.Rel] = $p.Class }

    # RETIRADAS: 'removido' sai; 'orfao' (o usuário editou) só sai com -Force, com backup.
    $script:UpgradeDelete = @($upgrade |
        Where-Object { $_.Action -eq 'delete' -or ($_.Class -eq 'orfao' -and $Force) } |
        ForEach-Object { $_.Rel })

    # SÓ os 'hold' ficam fora do manifest: fotografá-los viraria a customização em baseline, e o próximo
    # -Update a sobrescreveria como 'intacto'. Com -Force a lista fica vazia.
    # 'em-dia' NÃO entra: o disco é o que o template entrega, e manter o hash antigo daria falso 'conflito'.
    # 'dispensado' ENTRA (embora seja 'skip'): fora do disco, a linha seria omitida e ele voltaria como 'novo'.
    # ForEach-Object e não @(...).Rel: sob StrictMode, .Rel em coleção VAZIA lança.
    $script:ManifestSkip = @($upgrade | Where-Object { ($_.Action -eq 'hold' -or $_.Class -eq 'dispensado') -and -not $Force } | ForEach-Object { $_.Rel })
    $script:ManifestPrev = $manifest
    # Avisado agora: esta versão do template vira o baseline do arquivo, e o mesmo conflito não volta.
    $script:ManifestOffered = @{}
    foreach ($p in $upgrade | Where-Object Class -eq 'conflito') { $script:ManifestOffered[$p.Rel] = $p.TemplateHash }

    $hold  = @($upgrade | Where-Object Action -eq 'hold')
    $write = @($upgrade | Where-Object { $_.Action -eq 'apply' -and $_.Class -ne 'merge' })
    $del   = @($upgrade | Where-Object Action -eq 'delete')
    $ger   = @($upgrade | Where-Object Class -eq 'gerado')

    Write-Step INFO "Plano: $(@($write).Count) a atualizar, $(@($del).Count) a remover, $(@($hold).Count) preservado(s), $(@($upgrade | Where-Object Class -eq 'dispensado').Count) dispensado(s), $(@($upgrade | Where-Object Class -eq 'em-dia').Count) em dia, $(@($ger).Count) gerado(s)"
    foreach ($p in ($upgrade | Where-Object Class -in @('novo', 'intacto'))) {
        Write-Step INFO "  [$($p.Class)] $($p.Rel)"
    }
    foreach ($p in $del) {
        Write-Step INFO "  [removido do template] $($p.Rel)"
    }
    if ($ger.Count -gt 0) {
        # Fora da lista de "preservados": estes não pedem decisão, o /sync-context os regenera.
        Write-Step SKIP "Gerados pelo projeto (o /sync-context cuida deles — nada a decidir):"
        foreach ($p in $ger) { Write-Step SKIP "  [gerado] $($p.Rel)" }
    }
    # Três razões diferentes para NÃO tocar, cada uma com sua mensagem e sua saída.
    $holdConflito    = @($hold | Where-Object Class -in @('conflito', 'desconhecido'))
    $holdCustomizado = @($hold | Where-Object Class -eq 'customizado')
    $holdOrfao       = @($hold | Where-Object Class -eq 'orfao')
    $dispensados     = @($upgrade | Where-Object Class -eq 'dispensado')

    if ($holdConflito.Count -gt 0) {
        Write-Host ''
        Write-Step WARN 'NÃO serão tocados — você editou estes arquivos E o template também mudou:'
        foreach ($p in $holdConflito) { Write-Step WARN "  [$($p.Class)] $($p.Rel)" }
        if ($Force) { Write-Step WARN '-Force: serão SOBRESCRITOS mesmo assim (com backup .bak-*).' }
        else {
            Write-Step INFO 'Veja o que mudou e reaplique o que quiser; ou use -Force para sobrescrever (com backup):'
            $oldCommit = if ($prev) { $prev.FrameworkCommit } else { 'unknown' }
            # Sem prefixo [INFO]: a linha inteira se cola no terminal.
            foreach ($p in $holdConflito) {
                Write-Host "  $(Get-ScaffoldDiffCommand -Item $p -RepoRoot $RepoRoot -OldCommit $oldCommit -NewCommit $FrameworkCommit)"
            }
            if ($script:ManifestOffered.Count -gt 0) {
                Write-Step INFO 'O aviso de [conflito] sai uma vez: depois deste -Update, só volta se o template mudar de novo.'
            }
        }
    }
    if ($holdCustomizado.Count -gt 0) {
        Write-Host ''
        Write-Step OK 'PRESERVADOS — customização sua; o template não mudou desde o último -Update, nada novo a reaplicar:'
        foreach ($p in $holdCustomizado) { Write-Step OK "  [customizado] $($p.Rel)" }
        if ($Force) { Write-Step WARN '-Force: serão SOBRESCRITOS mesmo assim (com backup .bak-*) — sua edição volta ao template.' }
    }
    if ($holdOrfao.Count -gt 0) {
        Write-Host ''
        Write-Step WARN 'PRESERVADOS — o template REMOVEU estes arquivos, mas você os editou (decisão sua):'
        foreach ($p in $holdOrfao) { Write-Step WARN "  [orfao] $($p.Rel)" }
        Write-Step INFO 'Apague-os à mão se não quiser mais; o -Force não os toca (não há fonte para repor).'
    }
    if ($dispensados.Count -gt 0) {
        Write-Host ''
        Write-Step SKIP 'DISPENSADOS — nós entregamos, você apagou; não vamos recriar:'
        foreach ($p in $dispensados) { Write-Step SKIP "  [dispensado] $($p.Rel)" }
        Write-Step INFO 'Use -Force para trazê-los de volta.'
    }
}
Write-Host ''

$summary = New-InstallSummary
$watch   = [System.Diagnostics.Stopwatch]::StartNew()

# --- Espelha o scaffold (CLAUDE.md -> raiz; .claude/** -> .claude/**) -----
$map = Get-BaselineMap -SourceRoot $SourceRoot -DestRoot $DestRoot

# Filtro de PERFIL no $map, então vale para tudo depois, inclusive o MANIFEST (só o que entregamos).
$RemovidosDoPerfil = @()
if ($ScaffoldProfile -eq 'mvp') {
    $antes = @($map).Count
    # A lista do que SAI é guardada: quem cita esses arquivos é reescrito mais abaixo.
    $RemovidosDoPerfil = @($map | Where-Object { -not (Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile) } | ForEach-Object { $_.Rel })
    $map = @($map | Where-Object { Test-ScaffoldRelInProfile -Rel $_.Rel -Profile $ScaffoldProfile })
    $cortados = $antes - @($map).Count
    Write-Step INFO "perfil mvp: $cortados arquivo(s) fora (rules e commands opcionais); o pre-commit anti-segredo continua"
}

if ($PrimeiraVez) {
    $Placement = New-ScaffoldPlacement -Map $map -DestRoot $DestRoot -ProfileName $ScaffoldProfile -RemovedRel $RemovidosDoPerfil -Personal:$Personal
}
elseif (-not $Update) { $Placement = Update-Placement -Manifest (Read-ScaffoldManifest -Path $DestRoot) }
$map = @(Get-ScaffoldPlacedMap -Map $map -DestRoot $DestRoot -Placement $Placement)
$JsonDoTime = @(if ($Placement) { $Placement.TeamFiles | Where-Object { $_ -like '*.json' } })
$NossosHooks = @(if ($Update) { Get-ManifestHookName -Manifest $script:ManifestPrev })
if ($Placement) {
    # Arquivo que o time apagou volta a ser nosso: sai da lista, senão o -Update pararia de cuidar dele.
    $Placement.TeamFiles = [string[]]@($Placement.TeamFiles | Where-Object { Test-Path -LiteralPath (Join-Path $DestRoot $_) -PathType Leaf })
}
if (-not $Update -and $Placement) {
    $intocados = @($Placement.TeamFiles | Where-Object { $_ -notlike '*.json' })
    if ($intocados.Count -gt 0) {
        Write-Step OK "projeto existente: $($intocados.Count) arquivo(s) do time ficam como estão"
        foreach ($rel in $intocados) { Write-Step SKIP "  [do time] $rel" }
    }
    foreach ($rel in $JsonDoTime) { Write-Step INFO "  [mesclado] $rel — as permissões e os ganchos do time continuam" }
    if ($Placement.ContractInRules) { Write-Step INFO "contrato do Native-SDD em $($script:ContractRuleRel); em conflito, vencem as regras do time" }
}
if ($PrimeiraVez -and -not $Personal -and $temRepo -and (Test-CommandExists 'git')) {
    git -C $DestRoot rev-parse --verify --quiet HEAD 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Step INFO 'o time não usa o Native-SDD? Com -Personal, nada do que ele cria aparece no git.' }
}

# Modo pessoal: a exclusão entra ANTES da cópia, para nada aparecer no git status nem por um instante.
if ($Placement -and $Placement.Personal) {
    if ($Check)      { Write-Step INFO 'modo pessoal: .git/info/exclude' }
    elseif ($DryRun) { Write-Step DRY  'modo pessoal: acrescenta os arquivos ao .git/info/exclude' }
    else {
        # No -Update as pastas já existem: só entra o que o git ainda não ignora.
        $foraDoGit = if ($PrimeiraVez) { @($map) } else {
            $ignorados = @(@($map | ForEach-Object { $_.Rel -replace '\\', '/' }) | git -C $DestRoot check-ignore --no-index --stdin 2>$null)
            @($map | Where-Object { ($_.Rel -replace '\\', '/') -notin $ignorados })
        }
        $linhas = @(if ($PrimeiraVez -or @($foraDoGit).Count -gt 0) { Get-PersonalExcludeLine -Map $foraDoGit -DestRoot $DestRoot })
        $n = Add-GitExclude -Root $DestRoot -Line $linhas -Title '# Native-SDD (modo pessoal)'
        if ($n -gt 0) { Write-Step OK "modo pessoal: $n entrada(s) em .git/info/exclude" }
    }
}

if (-not $map -or @($map).Count -eq 0) {
    Write-Step INFO 'Nenhum artefato no scaffold.'
}
else {
    foreach ($item in $map) {
        # No -Update, só escreve o que a classificação liberou ('apply').
        if ($Update -and -not $script:UpgradeApply.ContainsKey($item.Rel)) {
            # A mensagem sai da CLASSE, nunca de "não é apply".
            $classe = $script:UpgradeClass[$item.Rel]
            $motivo = switch ($classe) {
                'em-dia'       { 'já em dia (idêntico ao template)' }
                'gerado'       { 'gerado pelo projeto (o /sync-context cuida)' }
                'local'        { 'só existe no seu projeto' }
                'conflito'     { 'PRESERVADO — você editou e o template mudou' }
                'desconhecido' { 'PRESERVADO — sem baseline para comparar' }
                'orfao'        { 'PRESERVADO — saiu do template, mas você editou' }
                default        { "preservado ($classe)" }
            }
            Write-Step SKIP "$motivo`: $($item.Rel)"
            $summary.Skipped++
            continue
        }
        # Sem -Update, sobre projeto existente: o Install-BaselineItem compara com o template BRUTO, e o que o
        # perfil reescreve pareceria diferente. Igual ao que o perfil entrega (CRLF não conta) = nada a fazer.
        if (-not $Update -and (Test-Path -LiteralPath $item.Dst -PathType Leaf)) {
            try {
                [byte[]]$entregue = Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $RemovidosDoPerfil -ProfileName $ScaffoldProfile
                if ((Get-BytesSha256 -Bytes $entregue) -eq (Get-FileSha256 -Path $item.Dst)) {
                    Write-Step SKIP "já igual ao que o perfil entrega: $($item.Rel)"
                    $summary.Skipped++
                    continue
                }
            }
            catch { Write-Verbose "comparação com o entregue falhou, segue o caminho normal: $($_.Exception.Message)" }
        }
        # 'intacto': o .json novo substitui em vez de mesclar (ver -FastForward). Com -Force, segue no merge.
        $ff = $Update -and $script:UpgradeClass[$item.Rel] -eq 'intacto'
        $fonte = $item
        if ($item.Rel -eq $script:ContractRuleRel) {
            # O texto é montado, e não copiado: a escrita usa o mesmo conteúdo que o -Update compara.
            $tmpContrato = [System.IO.Path]::GetTempFileName()
            [System.IO.File]::WriteAllBytes($tmpContrato, (Get-ScaffoldDeliveredBytes -Item $item -RemovedRel $RemovidosDoPerfil -ProfileName $ScaffoldProfile))
            $fonte = [pscustomobject]@{ Src = $tmpContrato; Dst = $item.Dst; Rel = $item.Rel }
        }
        Install-BaselineItem -Item $fonte -Summary $summary -JsonFastForward:$ff -JsonKeepExisting:($item.Rel -in $JsonDoTime) -OurHook $NossosHooks -Check:$Check -DryRun:$DryRun
        if ($fonte -ne $item) { Remove-Item -LiteralPath $tmpContrato -Force -ErrorAction SilentlyContinue }
    }
}

# --- Retiradas: o template deixou de entregar o arquivo -------------------
# Só apagamos o que NÓS entregamos e o usuário não editou (ver Get-ScaffoldFileClass).
if ($Update -and $script:UpgradeDelete.Count -gt 0) {
    foreach ($rel in $script:UpgradeDelete) {
        $target = Join-Path $DestRoot $rel
        if (-not (Test-Path -LiteralPath $target)) { continue }
        if ($Check)      { Write-Step INFO "removeria (saiu do template): $rel"; continue }
        if ($DryRun)     { Write-Step DRY  "remove (saiu do template): $rel"; continue }
        try {
            Backup-File -Path $target      # nunca apaga sem deixar o .bak-*
            Remove-Item -LiteralPath $target -Force
            Write-Step OK "removido (saiu do template): $rel"
            $summary.Installed++
        }
        catch {
            Write-Step WARN "falhou ao remover ${rel}: $($_.Exception.Message)"
        }
    }
    # O settings.json que o usuário editou fica PRESERVADO, e seguiria chamando o hook que acabou de sair:
    # erro em toda sessão. Sai só a entrada desse hook.
    $hooksRetirados = @($script:UpgradeDelete | Where-Object { $_ -like '.claude\hooks\*' } | ForEach-Object { Split-Path $_ -Leaf })
    foreach ($rel in '.claude\settings.json', '.claude\settings.local.json') {
        $alvo = Join-Path $DestRoot $rel
        if ($hooksRetirados.Count -eq 0 -or -not (Test-Path -LiteralPath $alvo -PathType Leaf)) { continue }
        try {
            $texto = [System.IO.File]::ReadAllText($alvo)
            if (@($hooksRetirados | Where-Object { $texto.Contains($_) }).Count -eq 0) { continue }
            if ($Check)  { Write-Step INFO "tiraria do $rel a chamada aos hooks que saíram do template"; continue }
            if ($DryRun) { Write-Step DRY  "tira do $rel a chamada aos hooks que saíram do template"; continue }
            $limpo = Remove-JsonHookEntry -Object ($texto | ConvertFrom-Json) -MissingFileName $hooksRetirados
            Backup-File -Path $alvo
            [System.IO.File]::WriteAllText($alvo, ($limpo | ConvertTo-Json -Depth 20), [System.Text.UTF8Encoding]::new($false))
            Write-Step OK "${rel}: sem a chamada aos hooks que saíram do template"
        }
        catch {
            Write-Step WARN "não consegui tirar do $rel a chamada aos hooks retirados: $($_.Exception.Message)"
            $summary.Warn++
        }
    }
    # O export do Codex é cópia nossa, feita sob pedido: só avisa, porque reexportar o reescreve inteiro.
    $exportCodex = Join-Path $DestRoot '.codex\hooks.json'
    if ($hooksRetirados.Count -gt 0 -and (Test-Path -LiteralPath $exportCodex -PathType Leaf)) {
        $texto = [System.IO.File]::ReadAllText($exportCodex)
        $citados = @($hooksRetirados | Where-Object { $texto.Contains($_) })
        if ($citados.Count -gt 0) {
            Write-Step WARN ".codex\hooks.json ainda chama hook que saiu do template ($($citados -join ', ')): refaça o export do Codex (Export-CodexHarness)."
            $summary.Warn++
        }
    }
}

# --- Perfil mvp: o settings.json só aponta para hook que foi entregue -----
# Config apontando para hook inexistente faria o Claude Code falhar a cada sessão; a poda é seletiva, só
# do que ficou fora. Roda ANTES do manifest: o hash precisa refletir o arquivo COMO FICOU.
if ($ScaffoldProfile -eq 'mvp' -and -not $Check -and -not $DryRun) {
    # Get-ScaffoldProfileContent é a MESMA do plano do -Update: escrita e comparação não podem divergir.
    $settingsRel = if ($Placement -and $Placement.Personal) { '.claude\settings.local.json' } else { '.claude\settings.json' }
    $settingsFile = Join-Path $DestRoot $settingsRel
    if (Test-Path -LiteralPath $settingsFile -PathType Leaf) {
        try {
            $sAntes = [System.IO.File]::ReadAllBytes($settingsFile)
            $sDepois = Get-ScaffoldProfileContent -Bytes $sAntes -Rel $settingsRel -RemovedRel $RemovidosDoPerfil -ProfileName $ScaffoldProfile
            # Por CONTEÚDO: o JSON é reserializado sempre, e regravar bytes iguais só mexe no mtime.
            if (-not [System.Linq.Enumerable]::SequenceEqual($sAntes, $sDepois)) {
                [System.IO.File]::WriteAllBytes($settingsFile, $sDepois)
                Write-Step OK 'perfil mvp: settings sem as entradas dos hooks não entregues'
            }
        }
        catch {
            Write-Step WARN "perfil mvp: não consegui limpar os hooks do settings.json — $($_.Exception.Message)"
            $summary.Warn++
        }
    }
}

# --- Perfil mvp: os CONTRATOS param de citar o que o perfil não entregou --
# Senão o projeto 'mvp' nasce com links quebrados e um AGENTS.md mandando seguir rules ausentes. Varre TODO
# .md entregue (commands, posturas, skills e kb também citam rules). Roda ANTES do manifest, senão o
# próximo -Update classificaria a nossa reescrita como 'conflito'.
if ($ScaffoldProfile -eq 'mvp' -and -not $Check -and -not $DryRun -and @($RemovidosDoPerfil).Count -gt 0) {
    $reescritos = 0
    foreach ($alvo in @($map | Where-Object { $_.Rel -like '*.md' -and $_.Rel -ne $script:ContractRuleRel } | ForEach-Object { $_.Dst })) {
        if (-not (Test-Path -LiteralPath $alvo -PathType Leaf)) { continue }
        $rel = $alvo.Substring($DestRoot.Length).TrimStart('\', '/')
        try {
            $antes = [System.IO.File]::ReadAllBytes($alvo)
            $depois = Get-ScaffoldProfileContent -Bytes $antes -Rel $rel -RemovedRel $RemovidosDoPerfil -ProfileName $ScaffoldProfile
            if (-not [object]::ReferenceEquals($antes, $depois)) {
                [System.IO.File]::WriteAllBytes($alvo, $depois)
                $reescritos++
            }
        }
        catch {
            Write-Step WARN "perfil mvp: não consegui reescrever ${rel} — $($_.Exception.Message)"
            $summary.Warn++
        }
    }
    if ($reescritos -gt 0) {
        Write-Step OK "perfil mvp: $reescritos contrato(s) reescrito(s) — nenhum aponta para arquivo que este perfil não entrega"
    }
}

# --- Perfil mvp: os DERIVADOS descrevem o projeto que o perfil entregou ---
# O AGENT_MAP.md sai do template com o conteúdo do 'full' (um nó de mermaid não é link). Regenera pela
# fonte única (tools/resync.ps1), SÓ o que já está no disco e diverge: ausente é assunto do /curate.
# Processo filho: resync.ps1 liga StrictMode e dot-sourcea bibliotecas. Roda ANTES do manifest.
if ($ScaffoldProfile -eq 'mvp' -and -not $Update -and -not $Check -and -not $DryRun -and @($RemovidosDoPerfil).Count -gt 0) {
    $resyncPs1 = Join-Path $PSScriptRoot '..\tools\resync.ps1'
    if (-not (Test-Path -LiteralPath $resyncPs1 -PathType Leaf)) {
        Write-Step WARN 'perfil mvp: tools\resync.ps1 não encontrado — AGENT_MAP.md segue com o conteúdo do full; rode /sync-context no projeto'
        $summary.Warn++
    }
    else {
        $hostExe = (Get-Process -Id $PID).Path
        $regen = & $hostExe -NoProfile -NonInteractive -Command {
            param($ResyncPs1, $ClaudeDir)
            . $ResyncPs1
            $content = Get-ResyncContent -ClaudeDir $ClaudeDir
            $enc = [System.Text.UTF8Encoding]::new($false)
            # A mesma regra de 'content-drift' do Invoke-Resync -Check, sem chamá-lo: ele geraria
            # de novo o conteúdo que já está em $content.
            foreach ($p in @(Get-ResyncPlan -ClaudeDir $ClaudeDir | ForEach-Object { $_.Paths })) {
                if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
                $disco = (Get-Content -LiteralPath $p -Raw) -replace "`r`n", "`n"
                if ($disco -eq [string]$content[$p]) { continue }
                [System.IO.File]::WriteAllText($p, [string]$content[$p], $enc)
                Split-Path $p -Leaf
            }
        } -args $resyncPs1, (Join-Path $DestRoot '.claude') 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Step WARN "perfil mvp: a regeneração dos derivados falhou — rode /sync-context no projeto ($(@($regen) -join ' '))"
            $summary.Warn++
        }
        elseif (@($regen).Count -gt 0) {
            Write-Step OK "perfil mvp: derivados regenerados para o que o perfil entrega ($(@($regen) -join ', '))"
        }
    }
}

# --- Manifest do scaffold (.claude/.scaffold-manifest) --------------------
# Gravado DEPOIS de espelhar: hash de cada arquivo COMO FICOU, o baseline do próximo -Update.
if ($Check)      { Write-Step INFO 'baseline: .claude\.scaffold-manifest (gerado)' }
elseif ($DryRun) { Write-Step DRY  'escreve: .claude\.scaffold-manifest' }
else {
    try {
        $manifestFile = Join-Path $DestRoot '.claude\.scaffold-manifest'
        # Na CRIAÇÃO nada é preservado (escrevemos tudo) -> Skip vazio, sem baseline anterior.
        $mSkip = if ($Update) { $script:ManifestSkip } else { @() }
        $mPrev = if ($Update) { $script:ManifestPrev } else { $null }
        $mOffer = if ($Update) { $script:ManifestOffered } else { $null }
        $mContent = Get-ScaffoldManifestContent -Map $map -Previous $mPrev -Skip $mSkip -Offered $mOffer
        $mDir = Split-Path -Parent $manifestFile
        if (-not (Test-Path -LiteralPath $mDir)) { New-Item -ItemType Directory -Path $mDir -Force | Out-Null }
        [System.IO.File]::WriteAllText($manifestFile, $mContent, [System.Text.UTF8Encoding]::new($false))
        Write-Step OK "baseline: .claude\.scaffold-manifest ($(@($map).Count) arquivos)"
        $summary.Installed++
    }
    catch {
        # Sem manifest o próximo -Update trata tudo como 'desconhecido': por isso FAIL, não WARN.
        Write-Step FAIL ".scaffold-manifest NÃO gravado — $($_.Exception.Message)"
        Write-Step FAIL 'Sem baseline, o próximo -Update não saberá o que você customizou. Isto precisa ser corrigido.'
        $summary.Failed++
    }
}

# --- Marcador de versão do scaffold (.claude/.scaffold-version) -----------
# Não está no scaffold-fonte (é gerado), então não passa pelo Get-BaselineMap.
$versionFile = Join-Path $DestRoot '.claude\.scaffold-version'
if ($Check)      { Write-Step INFO 'baseline: .claude\.scaffold-version (gerado)' }
elseif ($DryRun) { Write-Step DRY  "escreve: .claude\.scaffold-version (template_version: $FrameworkVersion)" }
else {
    $commit = $FrameworkCommit
    try {
        $content = Get-ScaffoldVersionContent -RepoRoot $RepoRoot -Commit $commit -Version $FrameworkVersion -Profile $ScaffoldProfile -Placement $Placement
        $vDir = Split-Path -Parent $versionFile
        if (-not (Test-Path -LiteralPath $vDir)) { New-Item -ItemType Directory -Path $vDir -Force | Out-Null }
        [System.IO.File]::WriteAllText($versionFile, $content, [System.Text.UTF8Encoding]::new($false))
        Write-Step OK "baseline: .claude\.scaffold-version (v$FrameworkVersion, commit $commit)"
        $summary.Installed++
    }
    catch {
        Write-Step WARN ".scaffold-version não gravado — $($_.Exception.Message)"
        $summary.Warn++
    }
}

# --- Modo pessoal: conferir, e não supor, que nada aparece no git ---------
# O .gitignore do time vence o info/exclude (`!/.claude/`), e arquivo já versionado ignora os dois.
if ($Placement -and $Placement.Personal -and -not $Check -and -not $DryRun) {
    $nossos = @($map | ForEach-Object { $_.Rel -replace '\\', '/' }) + '.claude/.scaffold-version', '.claude/.scaffold-manifest'
    $visiveis = @(git -C $DestRoot -c core.quotePath=false status --porcelain --untracked-files=all 2>$null |
            ForEach-Object { $_.Substring(3).Trim('"') } | Where-Object { $_ -in $nossos })
    if ($visiveis.Count -eq 0) { Write-Step OK 'modo pessoal: conferido, nada do Native-SDD aparece no git status' }
    else {
        Write-Step WARN "modo pessoal: $($visiveis.Count) arquivo(s) do Native-SDD APARECEM no git status. Não os commite:"
        foreach ($v in $visiveis | Select-Object -First 10) { Write-Step WARN "  $v" }
        if ($visiveis.Count -gt 10) { Write-Step WARN "  ... e mais $($visiveis.Count - 10)" }
        Write-Step INFO 'O .gitignore do time traz de volta (linha com !) o que o .git/info/exclude tira, ou o arquivo já é versionado.'
        $summary.Warn++
    }
}

# --- -Update: CLAUDE.md e AGENTS.md preservados ainda combinam? -----------
# Os dois quase sempre caem em 'conflito' (o /setup e o /sync-context os editam) e são preservados inteiros.
if ($Update -and -not $Check -and -not $DryRun -and -not ($Placement -and $Placement.ContractInRules)) {
    $lerDoc = {
        param([string]$Nome)
        $p = Join-Path $DestRoot $Nome
        if (Test-Path -LiteralPath $p -PathType Leaf) { Get-Content -LiteralPath $p -Raw -Encoding utf8 } else { '' }
    }
    foreach ($aviso in @(Get-ClaudeMdAdvice -ClaudeMd (& $lerDoc 'CLAUDE.md') -AgentsMd (& $lerDoc 'AGENTS.md'))) {
        Write-Step WARN $aviso
        $summary.Warn++
    }
}

# --- pre-commit EXECUTÁVEL (Linux/macOS) ----------------------------------
# O git IGNORA hook sem bit de execução, e o pre-commit anti-segredo ficaria inativo em SILÊNCIO no Unix.
# Roda também no -Update, para consertar projeto já criado. Idem o pre-merge-commit (merge automático).
$gitHookNames = @('pre-commit', 'pre-merge-commit')
if ((Get-OnboardingOS) -ne 'Windows' -and -not $Check -and -not $DryRun) {
    foreach ($hookName in $gitHookNames) {
        $hookPath = Join-Path (Join-Path $DestRoot '.githooks') $hookName
        if (-not (Test-Path -LiteralPath $hookPath -PathType Leaf)) { continue }
        & chmod +x $hookPath 2>$null
        if ($LASTEXITCODE -ne 0) {
            Write-Step WARN "nao consegui marcar .githooks/$hookName como executavel — rode: chmod +x .githooks/$hookName"
            $summary.Warn++
        }
    }
}

# --- git init opcional ----------------------------------------------------
if ($Git) {
    Write-Host ''
    $isRepo = Test-Path -LiteralPath (Join-Path $DestRoot '.git')
    if ($isRepo) {
        Write-Step SKIP 'git já inicializado'
        $summary.Skipped++
    }
    elseif (-not (Test-CommandExists 'git')) {
        Write-Step WARN 'git ausente — pulei a inicialização do repositório'
        $summary.Warn++
    }
    elseif ($Check)  { Write-Step INFO 'git init (faltando)' }
    elseif ($DryRun) { Write-Step DRY  'git init + commit inicial' }
    else {
        # git é exe nativo: não lança exceção, só seta $LASTEXITCODE.
        # --initial-branch=main: senão a "main protegida" do AGENTS.md dependeria do init.defaultBranch. Git 2.28+.
        $saidaInit = @(git -C $DestRoot init --quiet --initial-branch=main 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Trim() })
        if ($LASTEXITCODE -ne 0) {
            $motivo = if ($saidaInit.Count -gt 0) { ": $($saidaInit[0].Trim())" } else { '' }
            Write-Step FAIL "git init (exit $LASTEXITCODE)$motivo"
            # No macOS sem as Command Line Tools, /usr/bin/git é um stub que só falha: 'git ausente' não o pega.
            if (($saidaInit -join "`n") -match 'xcode-select|xcrun') {
                Write-Step INFO 'faltam as Command Line Tools do macOS — rode: xcode-select --install; depois repita este comando com -Git'
            }
            $summary.Failed++
            $summary.Failures += 'git:init'
        }
        else {
            # O Finder larga .DS_Store em toda pasta e o 'add -A' o levaria. Vai no info/exclude (lixo de SO não
            # é do projeto). O `n inicial: o exclude de um init.templateDir pode vir sem quebra no fim.
            if ((Get-OnboardingOS) -eq 'macOS') {
                $infoDir = Join-Path $DestRoot '.git/info'
                New-Item -ItemType Directory -Path $infoDir -Force | Out-Null
                Add-Content -LiteralPath (Join-Path $infoDir 'exclude') -Value "`n# lixo do Finder (macOS)`n.DS_Store"
            }
            git -C $DestRoot add -A 2>&1 | Out-Null
            # 100755 no índice em QUALQUER SO: no Windows o git grava 100644, e o clone Unix ficaria sem pre-commit.
            foreach ($hookName in $gitHookNames) {
                if (Test-Path -LiteralPath (Join-Path (Join-Path $DestRoot '.githooks') $hookName) -PathType Leaf) {
                    git -C $DestRoot update-index --chmod=+x -- ".githooks/$hookName" 2>&1 | Out-Null
                }
            }
            git -C $DestRoot commit --quiet -m 'chore: scaffold SDD inicial' 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-Step OK 'git inicializado + commit inicial'
                $summary.Installed++
            }
            else {
                # Causa comum: user.name/email não configurados. Init valeu; commit fica p/ o usuário.
                Write-Step WARN 'git init feito, mas o commit inicial falhou — configure user.name/email e commite manualmente'
                $summary.Warn++
            }
        }
    }
}

# --- Ativa o git pre-commit anti-segredo (core.hooksPath) -----------------
# Apontar core.hooksPath para .githooks/ liga o pre-commit anti-segredo. Só em repo git.
if (Test-Path -LiteralPath (Join-Path $DestRoot '.git')) {
    Write-Host ''
    if (-not (Test-CommandExists 'git')) {
        Write-Step WARN 'git ausente — core.hooksPath nao configurado (pre-commit anti-segredo inativo)'
        $summary.Warn++
    }
    else {
        # Consulta ANTES de ramificar: com o hooksPath já certo, o -DryRun e o -Check não planejam nada.
        $current = (git -C $DestRoot config --local --get core.hooksPath 2>$null)
        $jaAponta = ($LASTEXITCODE -eq 0 -and $current -and $current.Trim() -eq '.githooks')
        # O git lê uma pasta de ganchos só: não troca por cima de Husky, Lefthook etc.; diz como somar.
        $alheio = if ($jaAponta) { $null } else { Get-ForeignGitHook -Root $DestRoot }
        if ($jaAponta) {
            Write-Step SKIP 'core.hooksPath ja aponta para .githooks'
            $summary.Skipped++
        }
        elseif ($alheio -and $alheio.HasScan) {
            Write-Step SKIP "o projeto usa os proprios ganchos, e $($alheio.Edit) ja chama a varredura de segredos"
            $summary.Skipped++
        }
        elseif ($alheio) {
            $comoSomar = if ($alheio.OnlyLfs) { 'sao so os do Git LFS; rode: git config core.hooksPath .githooks && git lfs install (e commite os que ele gravar em .githooks/)' }
                         else { "para ligar a varredura, chame isto no pre-commit, em $($alheio.Edit): sh .githooks/pre-commit" }
            $aviso = "o projeto ja tem ganchos de git [$($alheio.Source)]: core.hooksPath mantido, e o pre-commit anti-segredo NAO esta ativo. $comoSomar"
            if ($Check -or $DryRun) { Write-Step INFO $aviso }
            else { Write-Step WARN $aviso; $summary.Warn++ }
        }
        elseif ($Check)  { Write-Step INFO 'git config core.hooksPath .githooks (faltando/atualizar)' }
        elseif ($DryRun) { Write-Step DRY  'git config core.hooksPath .githooks' }
        else {
            git -C $DestRoot config --local core.hooksPath .githooks 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-Step OK 'pre-commit anti-segredo ativado (core.hooksPath -> .githooks)'
                $summary.Installed++
            }
            else {
                Write-Step WARN "nao consegui setar core.hooksPath (exit $LASTEXITCODE) — rode: git config core.hooksPath .githooks"
                $summary.Warn++
            }
        }
    }

    # O .claude/.gitignore não cobre os .bak-* de .githooks/, docs/ e raiz, e um `git add -A` os levaria. Vai no
    # info/exclude (local do clone); --git-path resolve dentro de worktree.
    if ($Update -and -not $Check -and -not $DryRun -and (Test-CommandExists 'git')) {
        if ((Add-GitExclude -Root $DestRoot -Line '*.bak-*' -Title '# backups do -Update do Native-SDD') -gt 0) {
            Write-Step OK 'backups .bak-* fora do git status (.git/info/exclude)'
        }
    }
}
elseif (-not $Git) {
    # Sem repo git e sem -Git o pre-commit fica INATIVO: avisa com a próxima ação.
    Write-Host ''
    $hooksHint = "sem repositorio git: o pre-commit anti-segredo NAO esta ativo. Apos 'git init', rode: git config core.hooksPath .githooks (ou crie/equipe com -Git)."
    if ($Check)      { Write-Step INFO $hooksHint }
    elseif ($DryRun) { Write-Step DRY  $hooksHint }
    else             { Write-Step WARN $hooksHint; $summary.Warn++ }
}

# --- Abre o VS Code opcional ----------------------------------------------
if ($Open) {
    Write-Host ''
    if ($Check)      { Write-Step INFO "abriria o VS Code em $DestRoot" }
    elseif ($DryRun) { Write-Step DRY  "code $DestRoot" }
    elseif (-not (Test-CommandExists 'code')) {
        Write-Step WARN "'code' (VS Code) não encontrado no PATH — abra o projeto manualmente"
        $summary.Warn++
    }
    else {
        # code é exe nativo: não lança exceção, só seta $LASTEXITCODE.
        code $DestRoot 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Step OK "VS Code aberto em $DestRoot" }
        else {
            Write-Step WARN "falha ao abrir o VS Code (exit $LASTEXITCODE) — abra manualmente"
            $summary.Warn++
        }
    }
}

$watch.Stop()
Write-Summary -Summary $summary -Elapsed $watch.Elapsed

if (-not $Check -and -not $DryRun) {
    Write-Host ''
    if ($Update) {
        Write-Step INFO "Scaffold atualizado em '$DestRoot'. Revise o git diff; arquivos alterados têm backup (.bak-*)."
    }
    else {
        Write-Step INFO "Pronto. Abra o Claude Code em '$DestRoot' e rode /setup para preencher o contexto (ou /adapt, se o projeto já tem código)."
    }
}

if ($summary.Failed -gt 0) { exit 1 } else { exit 0 }
