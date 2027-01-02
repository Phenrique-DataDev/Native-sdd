<#
.SYNOPSIS
    Hook PreToolUse (matchers "Bash" e "PowerShell") — guard ASK do destrutivo NÃO-git.

.DESCRIPTION
    Hook de segurança (irmão do secret-guard). Em cada comando:
      - destrutivo não-git arriscado (rm -rf / chmod -R 777 de alvo fora do cwd/TEMP, home, glob;
        curl|sh) e git destrutivo fora do TEMP  -> permissionDecision "ask"
      - qualquer outro caso                                                  -> PASSTHROUGH (exit 0)

    Camada DETERMINÍSTICA sob o `auto`: o classificador do auto mode revisa o Bash, mas é um modelo
    (a doc avisa que "does not guarantee safety"), e no `bypassPermissions` não há revisão nenhuma.
    A managed policy só nega o catastrófico por PREFIXO; este hook tokeniza/normaliza e pede
    confirmação nas VARIANTES que escapam ao prefixo.

    NUNCA usa "deny" (postura por design — igual push/secret-guard): só pede confirmação. O bloqueio
    inviolável fica na managed policy. Não há fail-safe assimétrico: o lado
    seguro é sempre **silêncio** (na dúvida, não atrapalha — a managed policy ainda cobre o
    catastrófico).

    Detecção vem da lib ÚNICA lib/destructive-patterns.ps1 (dot-sourced); sem ela degrada p/
    passthrough. Espelhado por destructive-guard.sh (paridade por Pester).

    Funções puras são dot-sourceáveis; o fluxo só roda quando NÃO é dot-sourced (guard no fim).
#>

Set-StrictMode -Version Latest

# Lib única de detecção (mesma pasta, sob lib/). Sem ela, o hook degrada para passthrough.
$script:DestructiveLib = Join-Path $PSScriptRoot 'lib/destructive-patterns.ps1'
if (Test-Path -LiteralPath $script:DestructiveLib) { . $script:DestructiveLib }

# --- Acesso seguro a propriedade sob StrictMode (PSCustomObject do ConvertFrom-Json) ----------
function Get-PropOrNull {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

# --- PURA: extrai os 5 campos canonicos do payload ja parseado (docs/HARNESS-CONTRACT.md).
#     Ponto unico de acesso aos campos -- usado pelo fluxo do hook e por qualquer adapter de
#     harness que ja produza o payload no formato canonico (nao precisa reimplementar o acesso).
function Read-NormalizedEvent {
    param([Parameter(Mandatory)][AllowNull()]$Payload)
    $toolInput = Get-PropOrNull $Payload 'tool_input'
    return [pscustomobject]@{
        HookEventName = [string](Get-PropOrNull $Payload 'hook_event_name')
        ToolName      = [string](Get-PropOrNull $Payload 'tool_name')
        Command       = [string](Get-PropOrNull $toolInput 'command')
        FilePath      = [string](Get-PropOrNull $toolInput 'file_path')
        Cwd           = [string](Get-PropOrNull $Payload 'cwd')
    }
}

# --- PURA: monta o JSON da decisao (schema PreToolUse) ----------------------------------------
function New-HookDecisionJson {
    param(
        [Parameter(Mandatory)][ValidateSet('allow', 'ask', 'deny')][string]$Decision,
        [string]$Reason
    )
    $obj = [ordered]@{
        hookSpecificOutput = [ordered]@{
            hookEventName            = 'PreToolUse'
            permissionDecision       = $Decision
            permissionDecisionReason = $Reason
        }
        systemMessage = $Reason
    }
    return ($obj | ConvertTo-Json -Depth 6 -Compress)
}

# --- I/O (só env): o contexto que a lib pura recebe por parâmetro ----------------------------
# O env do hook é o do shell do agente em outra forma: `C:\...\Temp` aqui, `/c/.../Temp` e `/tmp`
# no Git Bash. No Windows, o `/tmp` do Git Bash É o %TEMP% (montagem `usertemp` do Git for
# Windows), então entra como segunda forma do temp.
function Get-DestructiveGuardContext {
    param([string]$Cwd)
    $temp = @([IO.Path]::GetTempPath())
    # 8.3: o .NET expande o TEMP em nome curto (`RUNNER~1`) para a forma LONGA, e o lado .sh conhece
    # a forma crua; sem a crua aqui, o `rm` no temp na forma curta vira `ask` só neste runtime.
    # O GetTempPath segue em 1o: o `mktemp` é resolvido pelo primeiro temp.
    foreach ($n in 'TEMP', 'TMP') {
        $v = [Environment]::GetEnvironmentVariable($n)
        if ($v -and $temp -notcontains $v) { $temp += $v }
    }
    if ($IsWindows -or $env:OS -eq 'Windows_NT') { $temp += '/tmp' }
    # No macOS o TMPDIR é /var/folders/…, mas /tmp segue sendo temp; e /tmp e /var são symlinks para
    # /private/…, a grafia que `pwd -P` e realpath devolvem.
    elseif ($IsMacOS) {
        if ($temp[0].StartsWith('/var/')) { $temp += '/private' + $temp[0] }
        $temp += '/tmp', '/private/tmp'
    }
    $tempVars = @{}
    foreach ($n in 'TEMP', 'TMP', 'TMPDIR') {
        $v = [Environment]::GetEnvironmentVariable($n)
        if ($v) { $tempVars[$n] = $v }
    }
    return @{ Cwd = $Cwd; TempDir = $temp; HomeDir = $HOME; TempVars = $tempVars; IgnoreCase = [bool]$IsMacOS }
}

# --- Fluxo principal --------------------------------------------------------------------------
function Invoke-DestructiveGuard {
    # -Payload: quando o dispatcher consolidado ja leu/parseou o stdin. Ausente = le stdin.
    param([AllowNull()]$Payload)

    # 0) Forca stdout em UTF-8 sem BOM: o texto tem acentos e o pwsh no Windows NAO escreve UTF-8 em
    #    stdout redirecionado (o JSON chegaria corrompido ao modelo). Auto-suficiente de proposito.
    #    Falha aqui NAO aborta o hook: encoding ruim e' melhor que guard desativado (um `return`
    #    viraria passthrough silencioso).
    try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }

    # 1) Payload: ja parseado (bash-guards.ps1 consolidado, le stdin UMA vez) ou stdin
    #    (invocacao direta -- adapters de harness, /guards-check e os testes chamam assim).
    #    Falha de leitura/parse -> passthrough.
    if ($null -eq $Payload) {
        try { $raw = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), [System.Text.UTF8Encoding]::new($false)).ReadToEnd() } catch { return }
        if ([string]::IsNullOrWhiteSpace($raw)) { return }
        try { $Payload = $raw | ConvertFrom-Json } catch { return }
    }

    # 2) Pré-condições (qualquer não-match -> passthrough)
    $evt = Read-NormalizedEvent $payload
    # PowerShell: a tool nativa do Claude Code no Windows, mesmo `tool_input.command`.
    if ($evt.ToolName -notin @('Bash', 'PowerShell')) { return }
    if ([string]::IsNullOrWhiteSpace($evt.Command)) { return }

    # Sem a lib de deteccao nao ha como decidir -> passthrough (degradacao graciosa).
    if (-not (Get-Command Get-DestructiveDecision -ErrorAction SilentlyContinue)) { return }

    # 3) Decidir (erro aqui -> silencio: o lado seguro e' nao atrapalhar)
    try {
        $ctx = Get-DestructiveGuardContext -Cwd $evt.Cwd
        $modo = $Payload.PSObject.Properties['permission_mode']
        $soConfirmado = $modo -and $modo.Value -in 'bypassPermissions', 'auto'
        $decision = Get-DestructiveDecision -Command $evt.Command @ctx -ConfirmedOnly:$soConfirmado
        if ($decision.Decision -eq 'ask') {
            Write-Output (New-HookDecisionJson -Decision 'ask' -Reason $decision.Reason)
        }
    }
    catch { return }
}

# --- Guard: roda o fluxo so quando NAO dot-sourced (Pester faz `. destructive-guard.ps1`) ------
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-DestructiveGuard
}
