<#
.SYNOPSIS
    Detecção/diagnóstico do G5 (/adapt): infere a stack e a higiene de um projeto existente
    (brownfield) para guiar a adoção da metodologia, sem tocar no repo-alvo.

.DESCRIPTION
    Funções puras (read-only, determinísticas) usadas pela validação automática do G5 e pelo
    comando em runtime. Detectam por PRESENÇA de manifestos/arquivos-sinal (glob), sem parsear
    conteúdo — barato e estável.

      Get-StackSignals    -> [pscustomobject[]] { Tech; Evidence[] }   (vazio se nada)
      Get-WorkspaceLayout -> [pscustomobject]   { Markers[]; Packages[] } | $null (sem monorepo)
      Get-ProjectHygiene  -> [pscustomobject]   { HasTests; HasCI; HasDocs; Evidence }
      Format-AdaptReport  -> [string]           relatório determinístico (sem timestamp)

    Exceção ao "sem parsear": o Get-WorkspaceLayout lê a declaração de workspace nos arquivos da raiz.

    Nada escreve no repo-alvo. Gravar o project-context.md e delegar ao /curate são ações de
    runtime (sob confirmação), fora deste módulo. Determinismo: ordenação estável; sem datas.

    Feature ABSORVER (2026-07-05): quando o repo-alvo JÁ tem .claude/ não-trivial, inventaria os
    ativos contra o baseline do scaffold em vez de só avisar — ver
    .claude/sdd/features/DESIGN_ABSORVER.md.

      Test-AbsorptionApplicable -> [bool]              .claude/ não-trivial no repo-alvo?
      Resolve-AdaptBaselineRoot -> [string] | $null     raiz do baseline (cascata)
      Get-ClaudeAssetInventory  -> [pscustomobject[]]   { RelativePath; Bucket; Note }
      Get-CommandMappingHint    -> [pscustomobject[]]   { Command; Target; Hint } (proposta, read-only)
      Compare-ClaudeSettingsKeys -> [pscustomobject[]]  { KeyPath; Bucket; TargetValue; BaselineValue }
      Format-AbsorptionReport   -> [string]             relatório determinístico (sem timestamp)
      Add-AdditiveAssets        -> [pscustomobject[]]   ÚNICA função mutadora — só copia itens Additive
#>

Set-StrictMode -Version Latest

# Manifestos/arquivos-sinal -> tecnologia (MVP). Cada padrão é um glob relativo à raiz,
# avaliado de forma recursiva curta (o sinal pode estar em subpasta de monorepo).
$script:StackMap = [ordered]@{
    python    = @('pyproject.toml', 'requirements.txt', 'setup.py')
    node      = @('package.json')
    dbt       = @('dbt_project.yml')
    go        = @('go.mod')
    dotnet    = @('*.csproj', '*.fsproj', '*.sln', '*.slnx')
    # Linguagens fora do trio Python/Node/Go (ADAPT_NAO_CONHECE_RUST, 2026-12-23). jvm cobre Java,
    # Kotlin e Scala: o manifesto é do build, não da linguagem.
    rust      = @('Cargo.toml')
    jvm       = @('pom.xml', 'build.gradle', 'build.gradle.kts', 'build.sbt')
    php       = @('composer.json')
    ruby      = @('Gemfile', '*.gemspec')
    cpp       = @('CMakeLists.txt', 'meson.build')
    swift     = @('Package.swift')
    dart      = @('pubspec.yaml')
    elixir    = @('mix.exs')
    deno      = @('deno.json', 'deno.jsonc')
    docker    = @('Dockerfile', 'Containerfile', 'compose.yml', 'compose.yaml', 'docker-compose.yml', 'docker-compose.yaml')
    terraform = @('*.tf', '*.tofu')
    prisma    = @('schema.prisma')
    # Engine de jogo (STACK_SEM_ENGINE_DE_JOGO, 2026-10-21): o marcador que só a engine grava.
    # O do Unity leva a pasta porque ProjectVersion.txt sozinho é nome genérico.
    unity     = @('ProjectSettings/ProjectVersion.txt')
    godot     = @('project.godot')
    unreal    = @('*.uproject')
}

# Nome de arquivo de teste por linguagem: o padrão que o runner de cada uma procura.
$jsExt = 'js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx', 'mts', 'cts'
$script:TestPatterns = [ordered]@{
    powershell = @('*.Tests.ps1')
    go         = @('*_test.go')
    python     = @('test_*.py', '*_test.py')
    # .test e .spec em toda extensão que o Vitest/Jest casam por padrão (rodada de jogos, 2026-12-23).
    node       = @(foreach ($kind in 'test', 'spec') { foreach ($ext in $jsExt) { "*.$kind.$ext" } })
    deno       = @(foreach ($ext in $jsExt) { "*_test.$ext"; "*.test.$ext" })
    dotnet     = @('*Test.cs', '*Tests.cs', '*Test.fs', '*Tests.fs')
    jvm        = @('*Test.java', '*Tests.java', '*TestCase.java', '*Test.kt', '*Tests.kt', '*Test.scala', '*Spec.scala')
    php        = @('*Test.php')
    rspec      = @('*_spec.rb')
    minitest   = @('*_test.rb', 'test_*.rb')
    swift      = @('*Test.swift', '*Tests.swift')
    dart       = @('*_test.dart')
    elixir     = @('*_test.exs')
}
$script:TestPascalCase = @('dotnet', 'jvm', 'php', 'swift')   # aqui a caixa separa FooTest de Latest

# Linguagem cujo teste não aparece no nome do arquivo: o unitário do Rust mora no próprio fonte, e o
# CTest é declarado no CMakeLists.
$script:TestMarkers = [ordered]@{
    rust = @{ Glob = '*.rs';           Regex = '#\[\s*(?:\w+::)*(?:test|rstest)\b' }
    cpp  = @{ Glob = 'CMakeLists.txt'; Regex = '(?im)^\s*(?:enable_testing\s*\(|include\s*\(\s*CTest\b)' }
}

# Monorepo (ADAPT_STACK_PLANA_EM_MONOREPO, 2026-10-17): marcadores na raiz que dizem "isto é um
# conjunto de pacotes". Sem eles, os package.json dos apps viravam só evidência de um único node.
# Framework web (Next etc.) fica fora de propósito: é a lista que cresce sem fim.
$script:WorkspaceMarkers = @('pnpm-workspace.yaml', 'turbo.json')

# Fora do JavaScript (DETECCAO_STACKS_E_CI, 2026-12-24): só vale com um pacote (Manifest) em subpasta,
# porque um go.work com `use .` e a biblioteca do vizinho não faz monorepo. Marcar monorepo
# tira a oferta de CI, então entra só a ferramenta cujo teste na raiz não cobre os pacotes. Maven,
# Gradle e .sln agregam pela raiz; Cargo ficou fora por decisão de 2026-12-23.
$script:WorkspaceDeclarations = @(
    @{ Label = 'go.work';                          File = 'go.work';        Regex = '(?m)^\s*use\b';                       Manifest = 'go.mod' }
    @{ Label = 'pyproject.toml#tool.uv.workspace'; File = 'pyproject.toml'; Regex = '(?m)^\s*\[\s*tool\.uv\.workspace\s*\]'; Manifest = 'pyproject.toml' }
    @{ Label = 'pubspec.yaml#workspace';           File = 'pubspec.yaml';   Regex = '(?m)^workspace\s*:';                  Manifest = 'pubspec.yaml' }
    @{ Label = 'melos.yaml';                       File = 'melos.yaml';     Regex = '(?m)^packages\s*:';                   Manifest = 'pubspec.yaml' }   # Melos < 7
)

# CI fora do GitHub Actions: o arquivo que cada serviço lê por padrão (nomes novos conferidos na
# doc de cada um em 2026-12-24). O Woodpecker também lê a pasta .woodpecker/, tratada no Get-OtherCiFile.
$script:OtherCiFiles = @('.gitlab-ci.yml', 'azure-pipelines.yml', '.circleci/config.yml', 'Jenkinsfile',
    'bitbucket-pipelines.yml', '.travis.yml', '.drone.yml', '.woodpecker.yml', '.woodpecker.yaml',
    '.buildkite/pipeline.yml', '.buildkite/pipeline.yaml', 'appveyor.yml', '.appveyor.yml', '.semaphore/semaphore.yml')

# Manifestos que definem um pacote (a pasta que o contém é o pacote). Docker/terraform/prisma são
# sinal de stack, não de pacote.
$script:PackageManifests = @('package.json', 'pyproject.toml', 'go.mod', 'dbt_project.yml', '*.csproj', 'Cargo.toml',
    'pom.xml', 'build.gradle', 'build.gradle.kts', 'composer.json', 'Gemfile', 'Package.swift', 'pubspec.yaml', 'mix.exs', 'deno.json')

# Feature ABSORVER — escopo de ativos inventariados (DEFINE_ABSORVER.md): pastas soltas dentro
# de .claude/ (arquivo a arquivo) + os 2 arquivos de contexto na raiz. settings.json é tratado
# à parte (Compare-ClaudeSettingsKeys, diff por chave — JSON estruturado, não arquivo solto).
# commands entrou em 2026-10-17 (ADAPT_IGNORA_COMMANDS_DO_PROJETO): fora do inventário, um repo
# com commands próprios ganhava os do scaffold sem aviso e ficava com dois caminhos para o mesmo
# pedido. .claude/sdd/ continua fora (é estado do ciclo, não ativo).
$script:AbsorptionAssetDirs  = @('skills', 'agents', 'kb', 'rules', 'hooks', 'commands')
$script:AbsorptionRootFiles  = @('CLAUDE.md', 'AGENTS.md')
$script:AbsorptionSettingsFile = 'settings.json'

# Proposta de mapeamento de um command próprio para o equivalente do scaffold. Casa por TOKEN do
# nome (separado por - _ . :), na ordem da tabela — heurística barata e estável, que só sugere:
# o relatório diz "proposta", nunca reescreve o command.
$script:CommandMappingHints = [ordered]@{
    brainstorm    = @('brainstorm', 'explore', 'explorar', 'ideia', 'idea')
    define        = @('define', 'requisito', 'requisitos', 'requirement', 'requirements', 'prd')
    spec          = @('spec', 'design', 'arquitetura', 'architecture', 'plan', 'plano')
    build         = @('build', 'implement', 'implementa', 'implementar')
    'sdd-ship'    = @('ship', 'encerrar', 'wrap')
    dev           = @('dev', 'fix', 'hotfix', 'bug', 'quick', 'task')
    'review-diff' = @('review', 'revisar', 'revisa', 'cr')
    status        = @('status', 'progress', 'progresso')
    check         = @('check', 'conformidade')
    document      = @('doc', 'docs', 'document', 'documentar', 'adr')
    setup         = @('setup', 'init', 'onboard', 'onboarding')
}

# Fase SDD de cada command de fase (o resto é "substituído por").
$script:CommandPhase = @{
    brainstorm = 'fase 0 (Brainstorm)'
    define     = 'fase 1 (Define)'
    spec       = 'fase 2 (Design)'
    build      = 'fase 3 (Build)'
    'sdd-ship' = 'fase 4 (Ship)'
}

function Get-GitFileList {
    <#
    .SYNOPSIS
        Arquivos (relativos a -Root, com /) que o git enxerga: rastreados + não rastreados que o
        .gitignore não exclui. $null se -Root não está num repo git ou o git não lista nada; aí o
        chamador volta à varredura do disco.
    .NOTES
        ADAPT_DETECTA_UNITY_COMO_NODE (2026-10-21): a varredura lia Library/PackageCache do Unity e
        relatava node. A lista do git também não desce na pasta ignorada, que no Unity é a maior.
        Submódulo aparece como uma entrada só (o git não lista o conteúdo dele junto com --others).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $null }
    # -z evita o escape de nome com acento; a saída do git é UTF-8 e o console pode não ser.
    $prevEnc = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $raw = & git -C $Root ls-files -z --cached --others --exclude-standard 2>$null
        $rc = $LASTEXITCODE
    } finally {
        [Console]::OutputEncoding = $prevEnc
    }
    if ($rc -ne 0 -or -not $raw) { return $null }
    $files = @(($raw -join "`0") -split "`0" | Where-Object { $_ })
    if ($files.Count -eq 0) { return $null }
    return $files
}

function Get-DiskFileList {
    <#
    .SYNOPSIS
        Arquivos (relativos a -Root, com /) por varredura do disco, sem as pastas de dependência e de
        build. É o plano B do Get-GitFileList: fora do git não há .gitignore que as exclua.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $rootFull = (Resolve-Path -LiteralPath $Root).ProviderPath
    # target/vendor/... só aqui: em repo git eles são ignorados, ou versionados de propósito.
    $ignore = '(^|/)(\.git|node_modules|\.venv|venv|__pycache__|dist|build|target|vendor|\.gradle|\.dart_tool|_build|Pods)/'
    $files = foreach ($f in Get-ChildItem -LiteralPath $Root -File -Recurse -ErrorAction SilentlyContinue) {
        $rel = $f.FullName.Substring($rootFull.Length).TrimStart('\', '/') -replace '\\', '/'
        if ($rel -notmatch $ignore) { $rel }
    }
    return @($files)
}

function Get-ProjectFileList {
    # Lista única do projeto: a do git ou, sem ele, a do disco. O chamador lista uma vez e casa N globs.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $list = Get-GitFileList -Root $Root
    if ($null -ne $list) { return $list }
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return @() }
    return @(Get-DiskFileList -Root $Root)
}

function Get-FilesMatching {
    <#
    .SYNOPSIS
        Arquivos (relativos a -Root) que casam um ou mais globs, recursivo. Read-only e ordenado.
        Ignora ruído comum (.git, node_modules, .venv) para não inflar a evidência.
        Com -FileList (saída do Get-ProjectFileList), casa nas entradas dela em vez de varrer de novo.
        Glob com / (ex.: ProjectSettings/ProjectVersion.txt) casa o fim do caminho, não só o nome.
        Vários globs viram uma regex só: uma passada na lista, não uma por glob.
    .OUTPUTS
        [string[]]
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Pattern,
        [string[]]$FileList,
        # Para nome em PascalCase: sem isto, *Test.java casa Latest.java.
        [switch]$CaseSensitive
    )

    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return @() }
    if (-not $FileList) { $FileList = Get-DiskFileList -Root $Root }

    $globs = foreach ($p in $Pattern) { [regex]::Escape($p) -replace '\\\*', '[^/]*' }
    $opts = if ($CaseSensitive) { 'None' } else { 'IgnoreCase' }
    $rx = [regex]::new("(?:^|/)(?:$($globs -join '|'))`$", [System.Text.RegularExpressions.RegexOptions]$opts)
    # ADAPT_LE_O_PROPRIO_SCAFFOLD (2026-10-25): o .claude/ do projeto é o scaffold, não a stack dele.
    # O visual-check entrega um project.godot de calibração, e todo projeto virava Godot. O filtro
    # olha o caminho relativo: o inventário de absorção chama com -Root dentro do .claude/.
    $noise = '(^|/)(\.claude|\.git|node_modules|\.venv|venv|__pycache__|dist|build)/'
    $hits = foreach ($f in $FileList) {
        # Entrada do índice apagada do disco não é evidência.
        if ($rx.IsMatch($f) -and $f -notmatch $noise -and (Test-Path -LiteralPath (Join-Path $Root $f) -PathType Leaf)) { $f }
    }
    return @($hits | Sort-Object -Unique)
}

function Get-TestEvidence {
    <#
    .SYNOPSIS
        Arquivos de teste do projeto, por linguagem (chaves de TestPatterns e TestMarkers). Sem -Tech,
        todas. Para as linguagens cujo teste não aparece no nome do arquivo, lê o conteúdo e para no
        primeiro que tem o marcador.
    .OUTPUTS
        [string[]]
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root, [string[]]$FileList, [string[]]$Tech)

    if (-not $Tech) { $Tech = @($script:TestPatterns.Keys) + @($script:TestMarkers.Keys) }
    $named = @($Tech | Where-Object { $script:TestPatterns.Contains($_) })
    $exact = @($named | Where-Object { $script:TestPascalCase -contains $_ } | ForEach-Object { $script:TestPatterns[$_] })
    $loose = @($named | Where-Object { $script:TestPascalCase -notcontains $_ } | ForEach-Object { $script:TestPatterns[$_] })
    $hits = @()
    if ($loose) { $hits += Get-FilesMatching -Root $Root -Pattern $loose -FileList $FileList }
    if ($exact) { $hits += Get-FilesMatching -Root $Root -Pattern $exact -FileList $FileList -CaseSensitive }
    foreach ($t in $Tech | Where-Object { $script:TestMarkers.Contains($_) }) {
        $m = $script:TestMarkers[$t]
        foreach ($f in @(Get-FilesMatching -Root $Root -Pattern $m.Glob -FileList $FileList)) {
            if ((Get-Content -LiteralPath (Join-Path $Root $f) -Raw -ErrorAction SilentlyContinue) -match $m.Regex) { $hits += $f; break }
        }
    }
    return @($hits | Sort-Object -Unique)
}

function Get-StackSignals {
    <#
    .SYNOPSIS
        Infere a stack do repo-alvo por presença de manifestos. Um objeto por tecnologia
        detectada (ordenado por Tech). Coleção vazia se nada for reconhecido (não inventa).
    .OUTPUTS
        [pscustomobject[]] { Tech; Evidence[] }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $list = Get-ProjectFileList -Root $Root
    $result = foreach ($tech in $script:StackMap.Keys) {
        $evidence = @(Get-FilesMatching -Root $Root -Pattern $script:StackMap[$tech] -FileList $list)
        if ($evidence.Count -gt 0) {
            [pscustomobject]@{ Tech = $tech; Evidence = $evidence }
        }
    }
    return @($result | Sort-Object Tech)
}

function Get-WorkspaceLayout {
    <#
    .SYNOPSIS
        Detecta monorepo (pnpm-workspace.yaml, turbo.json, "workspaces" no package.json da raiz ou
        uma das WorkspaceDeclarations: Go, uv, Dart) e lista os pacotes um a um, com a stack de cada
        (Get-StackSignals na pasta do pacote). $null se a raiz não tem marcador de workspace.
        Read-only; lê só os arquivos da raiz que declaram workspace (JSON malformado = sem marcador).
    .OUTPUTS
        [pscustomobject] { Markers[]; Packages[] { Path; Stack[] } } ou $null
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $markers = @(foreach ($m in $script:WorkspaceMarkers) {
        if (Test-Path -LiteralPath (Join-Path $Root $m) -PathType Leaf) { $m }
    })

    $rootPkg = Join-Path $Root 'package.json'
    if (Test-Path -LiteralPath $rootPkg -PathType Leaf) {
        $pkg = ConvertFrom-JsonOrNull -Text (Get-Content -LiteralPath $rootPkg -Raw -ErrorAction SilentlyContinue)
        if ($null -ne $pkg -and $null -ne $pkg.PSObject.Properties['workspaces']) { $markers += 'package.json#workspaces' }
    }
    $list = $null
    foreach ($d in $script:WorkspaceDeclarations) {
        $file = Join-Path $Root $d.File
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        if ((Get-Content -LiteralPath $file -Raw -ErrorAction SilentlyContinue) -notmatch $d.Regex) { continue }
        if ($null -eq $list) { $list = Get-ProjectFileList -Root $Root }
        if (@(Get-FilesMatching -Root $Root -Pattern $d.Manifest -FileList $list) -match '/') { $markers += $d.Label }
    }
    if ($markers.Count -eq 0) { return $null }

    if ($null -eq $list) { $list = Get-ProjectFileList -Root $Root }
    $dirs = foreach ($f in @(Get-FilesMatching -Root $Root -Pattern $script:PackageManifests -FileList $list)) {
        $dir = ($f -replace '/?[^/]+$', '')
        if ($dir) { $dir }   # a raiz é o workspace, não um pacote
    }

    $packages = foreach ($dir in @($dirs | Sort-Object -Unique)) {
        [pscustomobject]@{
            Path  = $dir
            Stack = @(Get-StackSignals -Root (Join-Path $Root $dir) | ForEach-Object { $_.Tech })
        }
    }

    return [pscustomobject]@{
        Markers  = @($markers | Sort-Object)
        Packages = @($packages)
    }
}

function Get-OtherCiFile {
    # Arquivos de CI fora do GitHub Actions na raiz (relativos, com /). Barato: só Test-Path, sem varrer
    # o projeto, porque o Test-CiNudgeApplicable chama isto em todo SessionStart.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    foreach ($f in $script:OtherCiFiles) {
        if (Test-Path -LiteralPath (Join-Path $Root $f) -PathType Leaf) { $f }
    }
    Get-ChildItem -LiteralPath (Join-Path $Root '.woodpecker') -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.yml', '.yaml' } | ForEach-Object { ".woodpecker/$($_.Name)" }
}

function Get-ProjectHygiene {
    <#
    .SYNOPSIS
        Gap-analysis de higiene retroativa nas 3 dimensões: Testes, CI, Docs/convenções.
        Cada flag = existe >=1 sinal da dimensão. Read-only.
    .OUTPUTS
        [pscustomobject] { HasTests; HasCI; HasDocs; Evidence }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    # Testes: pasta tests/ OU arquivos de teste comuns.
    $list = Get-ProjectFileList -Root $Root
    $testHits = @()
    if (Test-Path -LiteralPath (Join-Path $Root 'tests') -PathType Container) { $testHits += 'tests/' }
    $testHits += Get-TestEvidence -Root $Root -FileList $list
    $testHits = @($testHits | Sort-Object -Unique)

    # CI: pipelines comuns.
    $ciHits = @()
    $ciHits += Get-FilesMatching -Root $Root -Pattern '*.yml', '*.yaml' -FileList $list | Where-Object { $_ -match '^\.github/workflows/' }
    $ciHits += @(Get-OtherCiFile -Root $Root)
    $ciHits = @($ciHits | Sort-Object -Unique)

    # Docs/convenções: README não-trivial (>10 linhas) e/ou contexto de IA (CLAUDE/AGENTS) e/ou convenções.
    $docHits = @()
    foreach ($r in 'README.md', 'README') {
        $p = Join-Path $Root $r
        if (Test-Path -LiteralPath $p -PathType Leaf) {
            $lines = @(Get-Content -LiteralPath $p -ErrorAction SilentlyContinue)
            if ($lines.Count -gt 10) { $docHits += $r }
        }
    }
    foreach ($f in 'CLAUDE.md', 'AGENTS.md', 'CONTRIBUTING.md') {
        if (Test-Path -LiteralPath (Join-Path $Root $f) -PathType Leaf) { $docHits += $f }
    }
    $docHits = @($docHits | Sort-Object -Unique)

    return [pscustomobject]@{
        HasTests = [bool]($testHits.Count -gt 0)
        HasCI    = [bool]($ciHits.Count   -gt 0)
        HasDocs  = [bool]($docHits.Count  -gt 0)
        Evidence = [pscustomobject]@{
            Tests = $testHits
            CI    = $ciHits
            Docs  = $docHits
        }
    }
}

function Format-AdaptReport {
    <#
    .SYNOPSIS
        Relatório determinístico do diagnóstico brownfield: stack inferida + checklist de higiene
        + retro-ondas (uma recomendação por dimensão em falta). Sem timestamp.
    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object[]]$Stack = @(),
        [Parameter(Mandatory)][psobject]$Hygiene,
        [AllowNull()][psobject]$Workspace = $null
    )

    $Stack = @($Stack | Where-Object { $null -ne $_ })

    # texto fixo da retro-onda por dimensão (só entra quando a dimensão está em falta)
    $retro = [ordered]@{
        Tests = 'Testes: criar suíte cobrindo o código existente'
        CI    = 'CI: adicionar pipeline (lint + testes) em .github/workflows/'
        Docs  = 'Docs: criar README útil + contexto de IA (CLAUDE.md/AGENTS.md)'
    }

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    [void]$sb.Append("ADAPT — diagnóstico do projeto`n")

    if (@($Stack).Count -gt 0) {
        $parts = foreach ($s in (@($Stack) | Sort-Object Tech)) {
            "$($s.Tech) ($((@($s.Evidence) | Sort-Object) -join ', '))"
        }
        [void]$sb.Append("Stack inferida: $($parts -join '; ')`n")
    } else {
        [void]$sb.Append("Stack inferida: (nenhum manifesto reconhecido)`n")
    }

    if ($null -ne $Workspace) {
        $pkgs = @($Workspace.Packages | Sort-Object Path)
        [void]$sb.Append("Monorepo ($(@($Workspace.Markers) -join ', ')): $($pkgs.Count) pacote(s)`n")
        foreach ($p in $pkgs) {
            $techs = if (@($p.Stack).Count -gt 0) { (@($p.Stack) | Sort-Object) -join ', ' } else { '(sem stack reconhecida)' }
            [void]$sb.Append("  - $($p.Path): $techs`n")
        }
    }

    [void]$sb.Append("Higiene:`n")
    [void]$sb.Append("  [$(if($Hygiene.HasTests){'✓'}else{'✗'})] Testes`n")
    [void]$sb.Append("  [$(if($Hygiene.HasCI){'✓'}else{'✗'})] CI`n")
    [void]$sb.Append("  [$(if($Hygiene.HasDocs){'✓'}else{'✗'})] Docs/convenções`n")

    $missing = @()
    if (-not $Hygiene.HasTests) { $missing += $retro['Tests'] }
    if (-not $Hygiene.HasCI)    { $missing += $retro['CI'] }
    if (-not $Hygiene.HasDocs)  { $missing += $retro['Docs'] }

    if ($missing.Count -gt 0) {
        [void]$sb.Append("Retro-ondas sugeridas:`n")
        foreach ($m in $missing) { [void]$sb.Append("  - $m`n") }
    } else {
        [void]$sb.Append("Retro-ondas sugeridas: nenhuma (higiene completa)`n")
    }

    [void]$sb.Append("Próximo: confirmar contexto e rodar /curate`n")
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    return $sb.ToString()
}

# ─────────────────────────────────────────────────────────────────────────
# Feature ABSORVER (2026-07-05) — absorção de ativos .claude/ pré-existentes
# ─────────────────────────────────────────────────────────────────────────

function Test-AbsorptionApplicable {
    <#
    .SYNOPSIS
        true se o projeto-alvo já tem .claude/ NÃO-TRIVIAL (>=1 ativo relevante) — decide se o
        /adapt entra em modo absorção. false preserva o comportamento atual do G5 (AT-005: repo
        sem .claude/ não muda de comportamento). Read-only.
    .OUTPUTS
        [bool]
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $claudeDir = Join-Path $Root '.claude'
    if (-not (Test-Path -LiteralPath $claudeDir -PathType Container)) { return $false }

    foreach ($dir in $script:AbsorptionAssetDirs) {
        $sub = Join-Path $claudeDir $dir
        if ((Test-Path -LiteralPath $sub -PathType Container) -and
            (Get-ChildItem -LiteralPath $sub -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
            return $true
        }
    }
    if (Test-Path -LiteralPath (Join-Path $claudeDir $script:AbsorptionSettingsFile) -PathType Leaf) { return $true }
    foreach ($rf in $script:AbsorptionRootFiles) {
        if (Test-Path -LiteralPath (Join-Path $Root $rf) -PathType Leaf) { return $true }
    }
    return $false
}

function Resolve-AdaptBaselineRoot {
    <#
    .SYNOPSIS
        Resolve a raiz do baseline (templates/project-scaffold, a pasta que CONTÉM .claude/ e os
        CLAUDE.md/AGENTS.md) pela cascata: relativo ao cwd (rodando neste próprio repo) ->
        $env:SDD_WORKFLOW_HOME/... -> $null (degradação consciente, ver rules/tooling.md — mesma
        cascata, aplicada ao CONTEÚDO do scaffold, não só à camada tools/).
        $env:SDD_WORKFLOW_HOME é a raiz do repo clonado (onboarding/windows/lib.ps1).
        Até 2026-10-17 devolvia a própria .claude/, e o Get-ClaudeAssetInventory, que junta
        '.claude/<dir>' à raiz, procurava em .claude/.claude/ — o baseline real nunca tinha
        nenhum item Additive.
    .OUTPUTS
        [string] ou $null
    #>
    [CmdletBinding()]
    param([string]$Cwd = (Get-Location).Path)

    $relative = Join-Path $Cwd 'templates/project-scaffold'
    if (Test-Path -LiteralPath (Join-Path $relative '.claude') -PathType Container) { return $relative }

    if ($env:SDD_WORKFLOW_HOME) {
        $viaEnv = Join-Path $env:SDD_WORKFLOW_HOME 'templates/project-scaffold'
        if (Test-Path -LiteralPath (Join-Path $viaEnv '.claude') -PathType Container) { return $viaEnv }
    }

    return $null
}

function Get-ScaffoldManifestMap {
    <#
    .SYNOPSIS
        Lê <Root>/.claude/.scaffold-manifest (SHA-256 de cada arquivo COMO o new-project entregou) e
        devolve hashtable caminho relativo com / -> hash. $null se o projeto não tem manifest.
    .NOTES
        ADAPT_IGNORA_O_PERFIL (2026-10-25): num projeto mvp, o inventário comparava com o template
        bruto e oferecia de volta o que o perfil corta, e dava como divergente o que o perfil
        reescreve. O manifest já diz o que foi entregue, e com que bytes.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $file = Join-Path (Join-Path $Root '.claude') '.scaffold-manifest'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    $map = @{}
    foreach ($line in Get-Content -LiteralPath $file) {
        if ($line -notmatch '^([0-9A-Fa-f]{64})\s+(\S.*)$') { continue }
        $map[($Matches[2].Trim() -replace '\\', '/')] = $Matches[1].ToUpperInvariant()
    }
    return $map
}

function Get-ManifestFileHash {
    <#
    .SYNOPSIS
        SHA-256 de um arquivo do jeito que o .scaffold-manifest grava: texto (sem NUL nos primeiros
        8k) tem CRLF -> LF antes do hash. Espelha Get-BytesSha256/Test-BinaryContent do
        onboarding/windows/lib.ps1; o hash bruto dava falso Conflict no graph.json, que o merge de
        .json regrava com CRLF.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $isBinary = $false
    for ($i = 0; $i -lt [Math]::Min($bytes.Length, 8000); $i++) { if ($bytes[$i] -eq 0) { $isBinary = $true; break } }
    if (-not $isBinary) {
        $lat1  = [System.Text.Encoding]::GetEncoding(28591)
        $bytes = $lat1.GetBytes(($lat1.GetString($bytes) -replace "`r`n", "`n"))
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-AdaptBaselineSettingsJson {
    <#
    .SYNOPSIS
        O settings.json do baseline como o scaffold o entregaria a este projeto: com manifest, sem as
        entradas dos hooks que não estão nele. Sem manifest, o do template. $null se não há arquivo.
    .NOTES
        Rodada Unity/Unreal de JOGO_SEM_CICLO_MEDIDO (2026-10-26): o mvp reescreve o settings.json
        (new-project.ps1, "Perfil mvp") e o Compare-ClaudeSettingsKeys dava SessionStart e
        UserPromptSubmit como Conflict num projeto recém-criado. A poda é a Get-ScaffoldProfileContent
        do onboarding/windows/lib.ps1, a mesma da escrita: as duas não podem divergir.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaselineRoot
    )

    $path = Join-Path (Join-Path $BaselineRoot '.claude') 'settings.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $manifest = Get-ScaffoldManifestMap -Root $Root
    $lib = Join-Path $PSScriptRoot '..\onboarding\windows\lib.ps1'
    if ($manifest -and (Test-Path -LiteralPath $lib -PathType Leaf)) {
        $hooksDir = Join-Path (Join-Path $BaselineRoot '.claude') 'hooks'
        $removed = @(Get-FilesMatching -Root $hooksDir -Pattern '*' | ForEach-Object { ".claude/hooks/$_" } |
                Where-Object { -not $manifest.ContainsKey($_) })
        if ($removed.Count -gt 0) {
            . $lib
            $bytes = Get-ScaffoldProfileContent -Bytes $bytes -Rel '.claude/settings.json' -RemovedRel $removed
        }
    }
    return [System.Text.UTF8Encoding]::new($false).GetString($bytes).TrimStart([char]0xFEFF)
}

function ConvertTo-AdaptComparableSettings {
    <#
    .SYNOPSIS
        settings.json com todo command de hook na forma nativa `pwsh -File` (ConvertTo-NativeHooks
        do onboarding/windows/lib.ps1). No Windows o merge de JSON grava essa forma, e o template
        tem a dispatch-line `sh -c … pwsh || bash`: são equivalentes, e sem normalizar os dois lados
        da comparação o SessionStart dava Conflict num projeto recém-criado. Sem a lib, ou com JSON
        malformado, devolve o texto como veio.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Json)

    $lib = Join-Path $PSScriptRoot '..\onboarding\windows\lib.ps1'
    $obj = ConvertFrom-JsonOrNull -Text $Json
    if ($null -eq $obj -or -not (Test-Path -LiteralPath $lib -PathType Leaf)) { return $Json }
    . $lib
    return (ConvertTo-NativeHooks $obj | ConvertTo-Json -Depth 20)
}

function Get-ClaudeAssetInventory {
    <#
    .SYNOPSIS
        Inventaria ativos .claude/{skills,agents,kb,rules,hooks,commands} + CLAUDE.md/AGENTS.md do
        projeto-alvo contra o baseline do scaffold, classificando cada caminho relativo em
        Additive (só no baseline) | Own (só no projeto) | Conflict (nos dois, diverge) |
        Unchanged (nos dois, idêntico) | NotDelivered (projeto scaffolded: só no baseline, mas o
        scaffold não entregou ou o usuário removeu — quem sincroniza é o -Update, não a absorção).
        Com .scaffold-manifest, arquivo com o hash entregue é Unchanged mesmo diferindo do template
        bruto (o perfil mvp reescreve contratos). Read-only, determinístico (settings.json fica de
        fora — ver Compare-ClaudeSettingsKeys, que trata JSON estruturado por chave).
    .OUTPUTS
        [pscustomobject[]] { RelativePath; Bucket; Note }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaselineRoot
    )

    $relPaths = [ordered]@{}

    foreach ($dir in $script:AbsorptionAssetDirs) {
        $rootSub     = Join-Path (Join-Path $Root '.claude') $dir
        $baselineSub = Join-Path (Join-Path $BaselineRoot '.claude') $dir
        foreach ($f in @(Get-FilesMatching -Root $rootSub -Pattern '*'))     { $relPaths[".claude/$dir/$f"] = $true }
        foreach ($f in @(Get-FilesMatching -Root $baselineSub -Pattern '*')) { $relPaths[".claude/$dir/$f"] = $true }
    }
    foreach ($rf in $script:AbsorptionRootFiles) {
        $inRoot     = Test-Path -LiteralPath (Join-Path $Root $rf) -PathType Leaf
        $inBaseline = Test-Path -LiteralPath (Join-Path $BaselineRoot $rf) -PathType Leaf
        if ($inRoot -or $inBaseline) { $relPaths[$rf] = $true }
    }

    $manifest = Get-ScaffoldManifestMap -Root $Root

    $result = foreach ($rel in ($relPaths.Keys | Sort-Object)) {
        $rootPath     = Join-Path $Root $rel
        $baselinePath = Join-Path $BaselineRoot $rel
        $inRoot       = Test-Path -LiteralPath $rootPath -PathType Leaf
        $inBaseline   = Test-Path -LiteralPath $baselinePath -PathType Leaf

        $bucket = $null
        $note   = $null

        if ($inRoot -and -not $inBaseline) {
            $bucket = 'Own'; $note = 'só no projeto'
        }
        elseif (-not $inRoot -and $inBaseline -and $manifest) {
            $bucket = 'NotDelivered'
            $note = if ($manifest.ContainsKey($rel)) { 'entregue e removido pelo usuário' }
                    else { 'fora do que o scaffold entregou (perfil ou versão) — o -Update sincroniza' }
        }
        elseif (-not $inRoot -and $inBaseline) {
            $bucket = 'Additive'; $note = 'só no baseline'
        }
        elseif ($manifest -and $manifest.ContainsKey($rel) -and
                (Get-ManifestFileHash -Path $rootPath) -eq $manifest[$rel]) {
            $bucket = 'Unchanged'; $note = 'como o scaffold entregou'
        }
        else {
            try {
                $rootText     = Get-Content -LiteralPath $rootPath -Raw -ErrorAction Stop
                $baselineText = Get-Content -LiteralPath $baselinePath -Raw -ErrorAction Stop
                if ($rootText -eq $baselineText) { $bucket = 'Unchanged'; $note = 'idêntico ao baseline' }
                else                             { $bucket = 'Conflict';  $note = 'diverge do baseline — preservado' }
            } catch {
                $bucket = 'Conflict'; $note = 'conteúdo não comparável (erro de leitura)'
            }
        }

        [pscustomobject]@{ RelativePath = $rel; Bucket = $bucket; Note = $note }
    }
    return @($result)
}

function Get-CommandMappingHint {
    <#
    .SYNOPSIS
        Para cada command do projeto no inventário (.claude/commands/*.md em Own ou Conflict),
        propõe o equivalente do scaffold: "aponta para a fase X" (commands de fase), "substituído
        por /y" (os demais) ou "sem equivalente". Conflict = homônimo de um command do scaffold:
        o do projeto fica. Read-only; é proposta para o relatório, nunca reescrita.
    .OUTPUTS
        [pscustomobject[]] { Command; Target; Hint }
    #>
    [CmdletBinding()]
    param([AllowNull()][object[]]$Inventory = @())

    $Inventory = @($Inventory | Where-Object { $null -ne $_ })
    $commands  = @($Inventory |
        Where-Object { $_.RelativePath -like '.claude/commands/*.md' -and $_.Bucket -in 'Own', 'Conflict' } |
        Sort-Object RelativePath)

    $result = foreach ($item in $commands) {
        # subpasta vira namespace no Claude Code: commands/git/pr.md -> /git:pr
        $name = ($item.RelativePath.Substring('.claude/commands/'.Length) -replace '\.md$', '') -replace '/', ':'

        if ($item.Bucket -eq 'Conflict') {
            $target = $name
            $hint   = "homônimo de /$name do scaffold — o do projeto fica, o do scaffold não entra"
        } else {
            $tokens = @($name.ToLowerInvariant() -split '[-_.:]' | Where-Object { $_ })
            $target = $null
            foreach ($cmd in $script:CommandMappingHints.Keys) {
                if (@($script:CommandMappingHints[$cmd] | Where-Object { $tokens -contains $_ }).Count -gt 0) {
                    $target = $cmd
                    break
                }
            }
            $hint =
                if (-not $target) { 'sem equivalente no scaffold — segue como está' }
                elseif ($script:CommandPhase.ContainsKey($target)) { "aponta para a $($script:CommandPhase[$target]): /$target" }
                else { "substituído por /$target" }
        }

        [pscustomobject]@{
            Command = "/$name"
            Target  = if ($target) { "/$target" } else { $null }
            Hint    = $hint
        }
    }
    return @($result)
}

function ConvertFrom-JsonOrNull {
    <# .SYNOPSIS texto JSON -> objeto; vazio/whitespace -> objeto vazio; malformado -> $null. #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return [pscustomobject]@{} }
    try { return (ConvertFrom-Json -InputObject $Text -ErrorAction Stop) }
    catch { return $null }
}

function Get-JsonSubKeyNames {
    <#
    .SYNOPSIS
        Nomes de propriedade de um bloco JSON; $null -> nenhum. Itera a COLEÇÃO
        .PSObject.Properties (nunca .Properties.Name direto): num objeto SEM propriedades
        (ex.: "hooks": {}) acessar .Name lança sob StrictMode Latest — mesmo bug documentado e
        corrigido em tools/config-lint.ps1 (Get-JsonProperty).
    #>
    [CmdletBinding()]
    param($Block)

    if ($null -eq $Block) { return @() }
    $names = foreach ($prop in $Block.PSObject.Properties) { $prop.Name }
    return @($names)
}

function Get-JsonSubKeyValue {
    <#
    .SYNOPSIS
        Valor de uma propriedade do bloco JSON, ou $null se ausente/bloco $null — via indexador
        .Properties[$Name] (StrictMode-safe mesmo em objeto sem propriedades), espelhando
        Get-JsonProperty de tools/config-lint.ps1.
    #>
    [CmdletBinding()]
    param($Block, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Block) { return $null }
    $prop = $Block.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    , $prop.Value
}

function Compare-ClaudeSettingsKeys {
    <#
    .SYNOPSIS
        Compara hooks.<Event> e permissions.<allow|deny|ask> entre o settings.json do projeto e
        o do baseline, por chave (dot-path) — não aplica merge, só relata. Read-only; aceita
        texto JSON diretamente (testável sem tocar disco). Ausente/vazio em qualquer lado é
        tratado como '{}' (nunca lança — cobre projeto sem settings.json, AT-006). JSON
        malformado em qualquer lado -> coleção vazia (comparação pulada, /adapt avisa e segue).
    .OUTPUTS
        [pscustomobject[]] { KeyPath; Bucket; TargetValue; BaselineValue }
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][string]$TargetJson,
        [AllowNull()][string]$BaselineJson
    )

    $targetObj   = ConvertFrom-JsonOrNull -Text $TargetJson
    $baselineObj = ConvertFrom-JsonOrNull -Text $BaselineJson
    if ($null -eq $targetObj -or $null -eq $baselineObj) { return @() }

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($topKey in 'hooks', 'permissions') {
        $targetBlock   = Get-JsonSubKeyValue -Block $targetObj   -Name $topKey
        $baselineBlock = Get-JsonSubKeyValue -Block $baselineObj -Name $topKey

        $subKeys = @(@(Get-JsonSubKeyNames $targetBlock) + @(Get-JsonSubKeyNames $baselineBlock) | Sort-Object -Unique)

        foreach ($sub in $subKeys) {
            $targetProp   = if ($null -ne $targetBlock)   { $targetBlock.PSObject.Properties[$sub] }   else { $null }
            $baselineProp = if ($null -ne $baselineBlock) { $baselineBlock.PSObject.Properties[$sub] } else { $null }
            $inTarget     = $null -ne $targetProp
            $inBaseline   = $null -ne $baselineProp

            $targetValue   = if ($inTarget)   { $targetProp.Value }   else { $null }
            $baselineValue = if ($inBaseline) { $baselineProp.Value } else { $null }

            $bucket =
                if ($inTarget -and -not $inBaseline) { 'Own' }
                elseif (-not $inTarget -and $inBaseline) { 'Additive' }
                else {
                    $targetNorm   = $targetValue   | ConvertTo-Json -Depth 20 -Compress
                    $baselineNorm = $baselineValue | ConvertTo-Json -Depth 20 -Compress
                    if ($targetNorm -eq $baselineNorm) { 'Unchanged' } else { 'Conflict' }
                }

            $results.Add([pscustomobject]@{
                KeyPath       = "$topKey.$sub"
                Bucket        = $bucket
                TargetValue   = $targetValue
                BaselineValue = $baselineValue
            })
        }
    }

    return @($results | Sort-Object KeyPath)
}

function Format-AbsorptionReport {
    <#
    .SYNOPSIS
        Relatório determinístico da absorção: ativos .claude/* em 3 buckets visíveis (aditivo/
        próprio/conflito — Unchanged fica fora, sem ruído) + settings.json por chave. Sem
        timestamp; ordenação estável.
    .OUTPUTS
        [string]
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object[]]$Inventory = @(),
        [AllowNull()][object[]]$SettingsDiff = @()
    )

    $Inventory    = @($Inventory | Where-Object { $null -ne $_ })
    $SettingsDiff = @($SettingsDiff | Where-Object { $null -ne $_ })

    $additive = @($Inventory | Where-Object { $_.Bucket -eq 'Additive' } | Sort-Object RelativePath)
    $own      = @($Inventory | Where-Object { $_.Bucket -eq 'Own' }      | Sort-Object RelativePath)
    $conflict = @($Inventory | Where-Object { $_.Bucket -eq 'Conflict' } | Sort-Object RelativePath)

    $sAdditive = @($SettingsDiff | Where-Object { $_.Bucket -eq 'Additive' } | Sort-Object KeyPath)
    $sOwn      = @($SettingsDiff | Where-Object { $_.Bucket -eq 'Own' }      | Sort-Object KeyPath)
    $sConflict = @($SettingsDiff | Where-Object { $_.Bucket -eq 'Conflict' } | Sort-Object KeyPath)

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    [void]$sb.Append("ADAPT — absorção de ativos .claude/ existentes`n")

    [void]$sb.Append("Aditivos (no baseline, ausentes no projeto — candidatos a adicionar):`n")
    if ($additive.Count -gt 0) { foreach ($i in $additive) { [void]$sb.Append("  + $($i.RelativePath)`n") } }
    else { [void]$sb.Append("  (nenhum)`n") }

    # só em projeto scaffolded: o que o perfil cortou não é candidato, e dizer isso evita a oferta
    $notDelivered = @($Inventory | Where-Object { $_.Bucket -eq 'NotDelivered' } | Sort-Object RelativePath)
    if ($notDelivered.Count -gt 0) {
        [void]$sb.Append("Não entregues pelo scaffold (perfil, versão ou removidos — não são candidatos; o -Update decide):`n")
        foreach ($i in $notDelivered) { [void]$sb.Append("  - $($i.RelativePath)`n") }
    }

    [void]$sb.Append("Próprios (só no projeto — preservados, nada a fazer):`n")
    if ($own.Count -gt 0) { foreach ($i in $own) { [void]$sb.Append("  = $($i.RelativePath)`n") } }
    else { [void]$sb.Append("  (nenhum)`n") }

    [void]$sb.Append("Conflitos (nos dois, conteúdo diverge — preservado, decisão manual):`n")
    if ($conflict.Count -gt 0) { foreach ($i in $conflict) { [void]$sb.Append("  ! $($i.RelativePath)`n") } }
    else { [void]$sb.Append("  (nenhum)`n") }

    # só aparece quando o projeto tem command próprio: repo sem commands não ganha seção vazia
    $hints = @(Get-CommandMappingHint -Inventory $Inventory)
    if ($hints.Count -gt 0) {
        [void]$sb.Append("Commands do projeto — proposta de mapeamento (nada é reescrito):`n")
        foreach ($h in $hints) { [void]$sb.Append("  > $($h.Command): $($h.Hint)`n") }
    }

    $sAdditiveTxt = if ($sAdditive.Count -gt 0) { ($sAdditive.KeyPath -join ', ') } else { '(nenhuma)' }
    $sOwnTxt      = if ($sOwn.Count -gt 0)      { ($sOwn.KeyPath -join ', ') }      else { '(nenhuma)' }
    $sConflictTxt = if ($sConflict.Count -gt 0) { ($sConflict.KeyPath -join ', ') } else { '(nenhuma)' }
    [void]$sb.Append("settings.json — chaves aditivas: $sAdditiveTxt`n")
    [void]$sb.Append("settings.json — chaves próprias: $sOwnTxt`n")
    [void]$sb.Append("settings.json — chaves em conflito: $sConflictTxt`n")

    [void]$sb.Append("Nada foi escrito — aditivos só entram após confirmação em lote`n")
    [void]$sb.Append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`n")
    return $sb.ToString()
}

function Add-AdditiveAssets {
    <#
    .SYNOPSIS
        Copia para o projeto-alvo SÓ os itens classificados 'Additive' pelo
        Get-ClaudeAssetInventory. ÚNICA função mutadora deste módulo — chamada apenas após
        confirmação explícita do usuário (AskUserQuestion, runtime do /adapt). Por construção, o
        destino nunca existe ainda para um item Additive (sem -Force: se existir, falha em vez
        de sobrescrever — nunca overwrite silencioso).
    .OUTPUTS
        [pscustomobject[]] { RelativePath; Copied }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaselineRoot,
        [Parameter(Mandatory)][object[]]$Inventory
    )

    $additive = @($Inventory | Where-Object { $_.Bucket -eq 'Additive' } | Sort-Object RelativePath)

    $results = foreach ($item in $additive) {
        $src    = Join-Path $BaselineRoot $item.RelativePath
        $dst    = Join-Path $Root $item.RelativePath
        $dstDir = Split-Path -Parent $dst
        if ($dstDir -and -not (Test-Path -LiteralPath $dstDir -PathType Container)) {
            New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
        }
        Copy-Item -LiteralPath $src -Destination $dst
        [pscustomobject]@{ RelativePath = $item.RelativePath; Copied = $true }
    }
    return @($results)
}
