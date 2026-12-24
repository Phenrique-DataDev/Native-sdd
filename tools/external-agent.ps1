<#
.SYNOPSIS
    Executor externo do /orchestrate (ORQ_EXECUTOR_OUTRA_CLI): monta e roda, em modo headless, uma
    task delegada a outra CLI de agente (Antigravity/agy, GitHub Copilot, OpenCode, OpenBot) e grava a
    resposta num arquivo. A saída é ALEGAÇÃO: quem decide se a task passou é o gate do líder
    (Test-TaskGate + a verificação que ele mesmo roda), nunca o texto do executor.

.DESCRIPTION
      Get-ExternalAgentCommand -> [pscustomobject] { Kind; Executable; Arguments[]; Permission }   PURA
      Invoke-ExternalAgent     -> [pscustomobject] { ExitCode; TimedOut; OutFile; ErrFile; Seconds; Claim }

    Permissão é escolha explícita de quem chama, com default `read-only`. Não há modo "yolo" por
    default: `all` libera shell e paths sem perguntar, e só deve ser passado quando o usuário pediu.

      | Permission | agy                                        | copilot                             | opencode |
      |------------|--------------------------------------------|-------------------------------------|----------|
      | read-only  | --mode plan + deny de escrita, shell e MCP | (nada: o que pede aprovação é negado)| recusado |
      | edits      | --mode accept-edits + deny de shell        | --allow-tool=write                  | recusado |
      | auto       | --mode auto                                | --assisted-approval --no-ask-user   | recusado |
      | all        | --dangerously-skip-permissions             | --allow-all-tools --allow-all-paths | --auto   |

    `auto` = a própria CLI revisa cada ação: roda o que julga seguro e nega o resto. É o nível para task
    que precisa de shell (rodar testes) sem liberar tudo. A revisão erra: não é fronteira de segurança.

    agy: `--settings` vale só para a chamada e cobre a config do usuário. Sem ele, um `toolPermission:
    always-proceed` no settings.json global vence o `--mode`, e `plan` sozinho só prefixa `/plan` no
    prompt. As regras `deny` valem em qualquer modo.

    opencode: só `all`. O agente `plan` nega edição mas não shell, e `--auto` aprova tudo que o
    `opencode.json` não negar. Não há permissão por chamada, então os outros níveis são RECUSADOS.

    Medido em 2026-12-23 (copilot 1.0.129, um pedido de gravar por shell, por edição e fora da pasta):
    `read-only` negou os três; `edits` negou o shell, mas gravou FORA da pasta; `auto` gravou os dois de
    dentro e negou o de fora. Os três saíram com 0: ação negada NÃO muda o ExitCode. No agy 1.6.1 só a
    aceitação das flags foi conferida; no opencode 2.4.1, só o código-fonte e a doc.

    OpenBot (`-Kind openbot -Agent <nome ou id>`) é diferente dos três, e quem usa assume isto:
      - Não há permissão por chamada: o acesso é o configurado no agente, dentro do app, e a CLI não
        o informa. `-Permission` é RECUSADO (nunca aceito e ignorado) e `Permission` volta
        `definida-no-app`. `-Model` também: o `run` engole `--model` sem usar.
      - O app precisa estar aberto, com "Local scripts" ligado no agente.
      - A task vai por HTTP ao app e roda na pasta do agente, não em -WorkingDirectory: cite caminhos
        absolutos no prompt.
      - Prazo encerra a ESPERA, não a task. -WaitSec (default 570) deve ficar abaixo do -TimeoutSec
        (default 600): assim a CLI sai com 4 e devolve o `deliveryId`, em vez de ser morta sem ele.
      - A saída é JSON: `answer`, `deliveryId`, `status`. ExitCode: 0 ok, 1 falhou, 2 linha de comando,
        3 espera uma pessoa no app, 4 prazo (a task CONTINUA), 5 app fechado ou agente não achado.
        Em 3 e 4 não reenvie: troque `Arguments` do comando por
        @('status', '<agente>', '<deliveryId>', '--json') e chame Invoke-ExternalAgent de novo.
        O `status` sai com 0 também com a task em andamento: decida pelo campo `status` do JSON.
      Lido no código da openbot-cli instalada em 2026-12-19 (ela não tem --version).

    Sem Herdr: é a rota headless, uma task por chamada e sem sessão contínua. A rota por pane
    (sessão visível e contínua) está no suplemento `orchestrating-agents`.

    O prompt vai como argumento separado (ProcessStartInfo.ArgumentList), sem montar linha de
    comando à mão. No Windows, um shim `.cmd` do npm passa pelo cmd.exe, que reinterpreta `%`,
    `^`, `&` e `|`: o shim vira o `.ps1` ao lado, e shim SEM `.ps1` é recusado (ExitCode 126), nunca
    rodado. Nome sem caminho só se resolve pelo PATH, nunca por arquivo do diretório atual.
#>

Set-StrictMode -Version Latest

$script:ExternalAgentKinds = @('agy', 'copilot', 'opencode', 'openbot')

function Get-ExternalAgentCommand {
    <#
    .SYNOPSIS
        PURA. Monta executável + argumentos para delegar um prompt a outra CLI em modo headless.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('agy', 'copilot', 'opencode', 'openbot')][string]$Kind,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Prompt,
        [ValidateSet('read-only', 'edits', 'auto', 'all')][string]$Permission = 'read-only',
        [string]$Model,
        [string]$Agent,
        [ValidateRange(1, 86400)][int]$WaitSec = 570
    )

    if ($Kind -eq 'openbot') {
        if ([string]::IsNullOrWhiteSpace($Agent)) { throw 'openbot exige -Agent <nome ou id> (liste com: openbot-cli list).' }
        if ($PSBoundParameters.ContainsKey('Permission')) {
            throw 'openbot não aceita -Permission: o acesso é o configurado no agente, dentro do app. Omita o parâmetro.'
        }
        if ($Model) { throw 'openbot não aceita -Model: o modelo é o configurado no agente, dentro do app.' }
    }
    elseif ($Agent -or $PSBoundParameters.ContainsKey('WaitSec')) {
        throw "-Agent e -WaitSec só valem para openbot, não para $Kind."
    }

    if ($Kind -eq 'opencode' -and $Permission -ne 'all') {
        throw "opencode não garante o nível '$Permission': ele não tem permissão por chamada (o agente plan ainda roda shell). Use -Permission all, se o usuário aceitar, ou outra CLI."
    }

    # Só para esta chamada; a regra deny vence qualquer modo e a config global do usuário.
    $agySettings = {
        param([string[]]$Deny)
        $s = [ordered]@{ toolPermission = 'request-review'; allowNonWorkspaceAccess = $false }
        if ($Deny) { $s.permissions = @{ deny = @($Deny) } }
        $s | ConvertTo-Json -Compress -Depth 4
    }

    $argv = [System.Collections.Generic.List[string]]::new()
    switch ($Kind) {
        'agy' {
            $argv.Add('-p'); $argv.Add($Prompt)
            switch ($Permission) {
                'read-only' { foreach ($a in '--mode', 'plan', '--settings', (& $agySettings 'write_file(*)', 'command(*)', 'mcp(*)')) { $argv.Add($a) } }
                'edits'     { foreach ($a in '--mode', 'accept-edits', '--settings', (& $agySettings 'command(*)')) { $argv.Add($a) } }
                'auto'      { foreach ($a in '--mode', 'auto', '--settings', (& $agySettings)) { $argv.Add($a) } }
                'all'       { $argv.Add('--dangerously-skip-permissions') }
            }
            if ($Model) { $argv.Add('--model'); $argv.Add($Model) }
        }
        'copilot' {
            $argv.Add('-p'); $argv.Add($Prompt); $argv.Add('-s')
            switch ($Permission) {
                'read-only' { }
                'edits'     { $argv.Add('--allow-tool=write') }
                'auto'      { $argv.Add('--assisted-approval'); $argv.Add('--no-ask-user') }
                'all'       { $argv.Add('--allow-all-tools'); $argv.Add('--allow-all-paths') }
            }
            if ($Model) { $argv.Add('--model'); $argv.Add($Model) }
        }
        'opencode' {
            $argv.Add('run'); $argv.Add('--auto')
            if ($Model) { $argv.Add('--model'); $argv.Add($Model) }
            # O prompt vai por último: `opencode run [flags] [<message...>]`.
            $argv.Add($Prompt)
        }
        'openbot' {
            # Depois do `--` tudo é posicional: prompt que começa com `--` não vira opção.
            foreach ($a in 'run', '--wait', '--timeout', "${WaitSec}s", '--json', '--', $Agent, $Prompt) { $argv.Add($a) }
        }
    }

    return [pscustomobject]@{
        Kind       = $Kind
        Executable = if ($Kind -eq 'openbot') { 'openbot-cli' } else { $Kind }
        Arguments  = $argv.ToArray()
        Permission = if ($Kind -eq 'openbot') { 'definida-no-app' } else { $Permission }
    }
}

function Get-OpenBotCliCandidate {
    <#
    .SYNOPSIS
        Onde o instalador do OpenBot deixa a CLI, que não entra no PATH. O caminho do Windows foi
        conferido; o do macOS é o padrão do Electron, não conferido. No Linux, ponha `openbot-cli` no
        PATH ou passe o caminho do .mjs em Executable.
    #>
    if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs' 'OpenBot' 'resources' 'cli' 'openbot-cli.mjs' }
    if ($IsMacOS) { '/Applications/OpenBot.app/Contents/Resources/cli/openbot-cli.mjs' }
}

function Resolve-ExternalAgentExecutable {
    <#
    .SYNOPSIS
        Devolve { FileName; Prefix[]; Error }. Error preenchido = não rode.
    .DESCRIPTION
        - Nome SEM separador de caminho (o caso real: 'agy', 'copilot', 'opencode') só se resolve pelo
          PATH. Um arquivo com esse nome no diretório atual NÃO vence a CLI instalada: o líder roda
          dentro do repositório de trabalho, e o repositório pode não ser confiável.
        - Caminho explícito (com `/` ou `\`) é usado como está: é quem chama que o escolheu.
        - Shim .cmd/.bat vira o .ps1 ao lado (rodado por pwsh). SEM .ps1 ao lado, recusa: o
          CreateProcess passaria o .cmd pelo cmd.exe, que não entende o escape do ArgumentList, e um
          `" & cmd & "` dentro do prompt rodaria como comando (classe BatBadBut).
        - `openbot-cli` fora do PATH é procurada na pasta do app. `.mjs`/`.js` roda por `node`.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $fail = { param($m) [pscustomobject]@{ FileName = $null; Prefix = @(); Error = $m } }

    if ($Name -match '[\\/]') {
        if (-not (Test-Path -LiteralPath $Name -PathType Leaf)) { return (& $fail "executável não encontrado: $Name") }
        $path = (Resolve-Path -LiteralPath $Name).Path
    }
    else {
        $cmd = Get-Command $Name -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        $path = if ($cmd) { $cmd.Source }
                elseif ($Name -eq 'openbot-cli') {
                    Get-OpenBotCliCandidate | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
                }
        if (-not $path) { return (& $fail "executável não encontrado: $Name (instale a CLI ou confira o PATH)") }
    }

    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -in @('.cmd', '.bat')) {
        $ps1 = [System.IO.Path]::ChangeExtension($path, '.ps1')
        if (-not (Test-Path -LiteralPath $ps1 -PathType Leaf)) {
            return (& $fail "recusado: $path é um shim $ext sem .ps1 ao lado; o cmd.exe reinterpretaria o prompt como comando. Passe o executável real (.exe ou .ps1) em Executable.")
        }
        $ext = '.ps1'; $path = $ps1
    }
    if ($ext -eq '.ps1') {
        $pwsh = (Get-Process -Id $PID).Path
        return [pscustomobject]@{ FileName = $pwsh; Prefix = @('-NoProfile', '-File', $path); Error = $null }
    }
    if ($ext -in @('.mjs', '.js')) {
        $node = Get-Command node -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $node) { return (& $fail "executável não encontrado: node (necessário para rodar $path)") }
        return [pscustomobject]@{ FileName = $node.Source; Prefix = @($path); Error = $null }
    }
    return [pscustomobject]@{ FileName = $path; Prefix = @(); Error = $null }
}

function Invoke-ExternalAgent {
    <#
    .SYNOPSIS
        Roda o comando de Get-ExternalAgentCommand, grava stdout em -OutFile e stderr ao lado.
        Nunca lança por falha do executor: devolve ExitCode/TimedOut para o líder decidir.
    .PARAMETER Command
        O objeto de Get-ExternalAgentCommand (ou um equivalente com Executable e Arguments[]).
    .PARAMETER TimeoutSec
        Prazo da chamada inteira: o processo sair E o stdout/stderr fecharem. Estourou: a árvore é
        morta, TimedOut = $true, ExitCode = -1. Cobre a CLI que sai deixando um filho com o pipe
        herdado aberto (servidor, daemon): sem isso, a leitura esperaria o filho sem prazo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][psobject]$Command,
        [Parameter(Mandatory)][string]$OutFile,
        [ValidateRange(1, 86400)][int]$TimeoutSec = 600,
        [string]$WorkingDirectory = (Get-Location).Path
    )

    # Caminho relativo resolve pelo diretório do PowerShell ($PWD). As APIs .NET (File.WriteAllText,
    # ProcessStartInfo) resolvem por [Environment]::CurrentDirectory, que o Set-Location não muda: sem
    # isto, a pasta nasce num lugar e a gravação procura em outro, e a função lança.
    $OutFile          = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    $WorkingDirectory = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WorkingDirectory)

    $errFile = "$OutFile.stderr"
    $dir = Split-Path -Parent $OutFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $resolved = Resolve-ExternalAgentExecutable -Name ([string]$Command.Executable)
    if ($resolved.Error) {
        $rc = if ($resolved.Error -like 'recusado:*') { 126 } else { 127 }
        [System.IO.File]::WriteAllText($OutFile, '', [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($errFile, "$($resolved.Error)`n", [System.Text.UTF8Encoding]::new($false))
        return [pscustomobject]@{ ExitCode = $rc; TimedOut = $false; OutFile = $OutFile; ErrFile = $errFile; Seconds = 0; Claim = $true }
    }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName               = $resolved.FileName
    foreach ($a in @($resolved.Prefix)) { $psi.ArgumentList.Add([string]$a) }
    foreach ($a in @($Command.Arguments)) { $psi.ArgumentList.Add([string]$a) }
    $psi.WorkingDirectory       = $WorkingDirectory
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.RedirectStandardInput  = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding  = [System.Text.UTF8Encoding]::new($false)

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try { $p = [System.Diagnostics.Process]::Start($psi) }
    catch {
        # Resolveu para um arquivo que o SO não executa (ex.: .txt): falha do executor, não do líder.
        [System.IO.File]::WriteAllText($OutFile, '', [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($errFile, "não deu para iniciar $($resolved.FileName): $($_.Exception.InnerException.Message ?? $_.Exception.Message)`n", [System.Text.UTF8Encoding]::new($false))
        return [pscustomobject]@{ ExitCode = 126; TimedOut = $false; OutFile = $OutFile; ErrFile = $errFile; Seconds = 0; Claim = $true }
    }
    # Sem stdin: a CLI não pode ficar esperando entrada de quem não existe.
    $p.StandardInput.Close()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()

    $prazoMs  = [int64]$TimeoutSec * 1000
    $timedOut = -not $p.WaitForExit([int]$prazoMs)
    if ($timedOut) {
        try { $p.Kill($true) } catch { Write-Verbose "kill após timeout falhou (o processo pode já ter saído): $_" }
        [void]$p.WaitForExit(5000)
    }
    # O processo saiu, mas o pipe só fecha quando todo herdeiro dele fechar. Espera o que sobra do
    # prazo (mínimo de 2 s, para a saída normal terminar de chegar) e desiste.
    $restaMs = [Math]::Max(2000, $prazoMs - $sw.ElapsedMilliseconds)
    $leu = [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outTask, $errTask), [int][Math]::Min($restaMs, [int]::MaxValue))
    $sw.Stop()

    if ($leu) {
        $out = $outTask.Result
        $err = $errTask.Result
    } else {
        $timedOut = $true
        $out = ''
        $err = "prazo de $TimeoutSec s estourado na leitura: a CLI saiu, mas um processo filho segura o stdout/stderr aberto (servidor, daemon). Esse filho ficou vivo; a saída foi descartada.`n"
    }
    [System.IO.File]::WriteAllText($OutFile, $out, [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($errFile, $err, [System.Text.UTF8Encoding]::new($false))

    return [pscustomobject]@{
        ExitCode = if ($timedOut) { -1 } else { $p.ExitCode }
        TimedOut = $timedOut
        OutFile  = $OutFile
        ErrFile  = $errFile
        Seconds  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        Claim    = $true
    }
}
