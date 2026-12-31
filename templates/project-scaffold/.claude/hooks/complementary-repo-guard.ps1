<#
.SYNOPSIS
    Hook PreToolUse (matcher "Write|Edit|Bash|PowerShell") — backstop do boundary read-only de repositorios
    complementares (REPOS_COMPLEMENTARES, DESIGN D3).

.DESCRIPTION
    Irmao dos guards globais (secret-guard/destructive-guard), mas de PROJETO: em cada
    Write/Edit (e em cada Bash/PowerShell, pelo destino de escrita do comando) decide:
      - file_path cai dentro de um Path registrado em .claude/complementary-repos.psd1 (que
        ainda existe no disco) OU dentro do cache .claude/.cache/complementary-repos/
                                                                        -> permissionDecision "ask"
      - qualquer outro caso                                           -> PASSTHROUGH (exit 0)

    No Claude Code NUNCA usa "deny" (mesma filosofia dos demais guards): so pede confirmacao. A regra
    complementary-repos.md e' quem ensina a nunca escrever ali; este hook e' o backstop
    deterministico caso a regra falhe/seja ignorada.

    Fail-safe ASSIMETRICO (molde secret-guard.ps1): registro AUSENTE -> passthrough (nada a
    proteger). Registro PRESENTE mas erro ao ler/parsear -> "ask" (nao da pra confirmar que e'
    seguro escrever, entao pergunta).

    Self-contido de proposito: NAO dot-source tools/complementary-repos.ps1 (cascata
    rules/tooling.md) para nao depender de $env:SDD_WORKFLOW_HOME em tempo de guard de
    seguranca — Import-PowerShellDataFile e' nativo do PowerShell 5.1+/7+, sem dependencia
    externa. tools/complementary-repos.ps1 continua sendo a fonte para o comando
    /complementary-repos (add/list/remove) e uso programatico/testes.

    Bash/PowerShell (2026-10-17): le o comando e pede confirmacao quando ele escreve num path
    protegido -- redirecao (> >>), tee/cp/mv/rm/touch/mkdir e os cmdlets equivalentes, sed -i,
    perl -i e git que muda o repositorio (inclusive por `cd`, `git -C` ou `bash -c`). Ler passa, e texto
    entre aspas, comentario e corpo de heredoc nao contam como comando (Split-ShellCommand). Limitacao
    honesta: e' heuristica de texto; escrita por script (python -c, node -e) ou caminho em
    variavel nao e' vista, e a disciplina da regra cobre esse caso.

    Codex (2026-12-31): a edicao chega como tool `apply_patch`, sem file_path -- os caminhos estao nos
    cabecalhos do patch, em tool_input.command. O Codex nao aceita "ask" no PreToolUse: marca o hook como
    falho e a edicao SEGUE. Por isso o export (tools/harness-export.ps1) chama este script com
    -OnMatch deny. So o .ps1 trata isso: o export sempre chama o pwsh.

    Schema do hook (PreToolUse) no mesmo molde de secret-guard.ps1/destructive-guard.ps1.
    Funcoes puras sao dot-sourceaveis para teste; o fluxo so roda quando NAO e' dot-sourced.

.PARAMETER OnMatch
    Decisao quando o alvo e' protegido: 'ask' (padrao, Claude Code) ou 'deny' (harness sem "ask", como o Codex).
#>
param([ValidateSet('ask', 'deny')][string]$OnMatch = 'ask')

Set-StrictMode -Version Latest

$script:ComplementaryRepoRegistryRelPath = '.claude/complementary-repos.psd1'
$script:ComplementaryRepoCacheRelPath = '.claude/.cache/complementary-repos'

# --- Acesso seguro a propriedade sob StrictMode (PSCustomObject do ConvertFrom-Json) ----------
function Get-PropOrNull {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

# --- PURA: extrai os campos canonicos do payload ja parseado (contrato H5/HARNESS-CONTRACT.md) -
function Read-NormalizedEvent {
    param([Parameter(Mandatory)][AllowNull()]$Payload)
    $toolInput = Get-PropOrNull $Payload 'tool_input'
    return [pscustomobject]@{
        ToolName = [string](Get-PropOrNull $Payload 'tool_name')
        FilePath = [string](Get-PropOrNull $toolInput 'file_path')
        Command  = [string](Get-PropOrNull $toolInput 'command')
        Cwd      = [string](Get-PropOrNull $Payload 'cwd')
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

# --- PURA: caminhos que um patch do Codex toca (criar, editar, apagar e o destino de mover). Linha de
#     conteudo comeca com `+`, `-` ou espaco, entao o texto de um arquivo nao se passa por cabecalho.
function Get-ApplyPatchPath {
    param([string]$Patch)
    return @([regex]::Matches($Patch, '(?m)^\*\*\* (?:(?:Add|Update|Delete) File|Move to): *(.+?)\s*$') |
            ForEach-Object { $_.Groups[1].Value })
}

# --- PURA: barra unica, minusculo, sem barra final. No macOS, /tmp, /var e /etc sao links para
#     /private/...: as duas grafias sao o mesmo lugar. Espelho de normalize_path do .sh.
function ConvertTo-ComparablePath {
    param([string]$Path)
    return $Path.Replace('\', '/').TrimEnd('/').ToLowerInvariant() -replace '^/private/(tmp|var|etc)(?=/|$)', '/$1'
}

# --- PURA: file_path cai dentro de algum path protegido?
function Test-PathUnderProtected {
    param([string]$FilePath, [string[]]$ProtectedPaths)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not $ProtectedPaths -or $ProtectedPaths.Count -eq 0) {
        return $false
    }
    $norm = ConvertTo-ComparablePath $FilePath
    foreach ($p in $ProtectedPaths) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        $pn = ConvertTo-ComparablePath $p
        if ($norm -eq $pn -or $norm.StartsWith("$pn/")) { return $true }
    }
    return $false
}

# --- PURA: token de caminho do comando -> absoluto normalizado (barra, minusculo, sem `.`/`..`).
#     $null quando nao da pra resolver sem executar (variavel, vazio). `/c/x` (MSYS) vira `c:/x`
#     so quando a base e' Windows; em POSIX `/c/x` e' um caminho de verdade.
function Resolve-CommandPathToken {
    param([string]$Token, [string]$BaseDir, [string]$HomeDir)
    $t = $Token.Trim().Trim('"', "'")
    if ([string]::IsNullOrWhiteSpace($t) -or $t.Contains('$')) { return $null }
    $t = $t.Replace('\', '/')
    $base = ([string]$BaseDir).Replace('\', '/')
    if ($t -eq '~' -or $t.StartsWith('~/')) {
        if ([string]::IsNullOrWhiteSpace($HomeDir)) { return $null }
        $t = $HomeDir.Replace('\', '/').TrimEnd('/') + $t.Substring(1)
    }
    if ($base -match '^[a-zA-Z]:' -and $t -match '^/([a-zA-Z])(/|$)') {
        $t = "$($Matches[1]):/" + $(if ($t.Length -gt 3) { $t.Substring(3) } else { '' })
    }
    # No Git Bash o `/tmp` e' o %TEMP% (montagem `usertemp` do Git for Windows; o destructive-guard
    # mede o mesmo). `cygpath -u` de um caminho sob o TEMP devolve `/tmp/...`. GetTempPath e nao o
    # $env:TEMP: no runner o TEMP vem em nome curto (`RUNNER~1`) e o registro, na forma longa.
    if ($base -match '^[a-zA-Z]:' -and $t -match '^/tmp(/|$)') {
        $t = [IO.Path]::GetTempPath().Replace('\', '/').TrimEnd('/') + $t.Substring(4)
    }
    if ($t -notmatch '^(?:[a-zA-Z]:/|/)') {
        if ([string]::IsNullOrWhiteSpace($base)) { return $null }
        $t = $base.TrimEnd('/') + '/' + $t
    }
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($c in $t.Split('/')) {
        if ($c -eq '' -or $c -eq '.') { continue }
        if ($c -eq '..') { if ($parts.Count -gt 1 -or ($parts.Count -eq 1 -and $parts[0] -notmatch ':$')) { $parts.RemoveAt($parts.Count - 1) }; continue }
        $parts.Add($c)
    }
    $out = ($parts -join '/')
    if ($t.StartsWith('/')) { $out = '/' + $out }
    elseif ($out -match '^[a-zA-Z]:$') { $out += '/' }
    return $out.ToLowerInvariant()
}

# Comandos que escrevem em QUALQUER argumento, que escrevem so no DESTINO (o ultimo argumento ou o
# -Destination), que escrevem so no PRIMEIRO (o resto e' conteudo) e subcomandos do git que mexem no
# repositorio. Ler (cat, rg, git log) passa: consultar o repo complementar e' o motivo de ele estar registrado.
$script:BashWriteAnyArg = @('tee', 'touch', 'mkdir', 'md', 'rm', 'rmdir', 'rd', 'del', 'erase', 'chmod', 'chown',
    'truncate', 'mv', 'move', 'ren', 'remove-item', 'ri', 'move-item', 'mi', 'rename-item', 'rni')
$script:BashWriteFirstArg = @('set-content', 'sc', 'add-content', 'ac', 'out-file', 'new-item', 'ni', 'clear-content', 'clc')
$script:BashWriteDestArg = @('cp', 'copy', 'copy-item', 'cpi', 'rsync', 'install', 'scp', 'ln')
$script:GitWriteSub = @('add', 'am', 'apply', 'checkout', 'cherry-pick', 'clean', 'commit', 'merge', 'mv', 'pull',
    'push', 'rebase', 'reset', 'restore', 'revert', 'rm', 'switch', 'worktree')
$script:CdCommands = @('cd', 'pushd', 'set-location', 'sl', 'push-location')
# Opcao cujo valor nao e' alvo de escrita: PowerShell (qualquer comando) e POSIX (por comando).
$script:PsValueParam = '(?i)^-(value|target|encoding|itemtype|type|inputobject|filter|include|exclude|erroraction|ea|delimiter|width|stream)$'
$script:PosixValueOpt = @{ truncate = '^-[sr]$'; touch = '^-[dtr]$'; mkdir = '^-m$'; install = '^-[mog]$'; sed = '^-[a-zA-Z]*[ef]$'; perl = '^-[a-zA-Z0-9]*[eE]$' }
# Espelhado no .sh (BASH_WRITE_PREFILTER, sem o `(?i)`: la o `grep -i` faz esse papel; teste trava a
# igualdade). Cobre todo nome das listas acima.
$script:BashWritePrefilter = '(?i)>|(^|[^a-z0-9_-])(tee|touch|mkdir|md|rm|rmdir|rd|del|erase|ln|chmod|chown|truncate|mv|move|ren|set-content|sc|add-content|ac|out-file|new-item|ni|remove-item|ri|move-item|mi|rename-item|rni|clear-content|clc|cp|copy|copy-item|cpi|rsync|install|scp|sed|perl|git)([^a-z0-9_-]|$)'

# --- PURA: divide o comando em segmentos, lendo da esquerda para a direita como o shell. O que esta entre aspas,
#     em comentario ou no corpo de um heredoc e' TEXTO: `>` e `;` ali nao redirecionam nem separam.
#     Devolve um segmento por item, na ordem em que executam. `(`/`$(` viram o item U+0010 e o fecho, U+0011:
#     um `cd` la dentro nao vale fora. Dentro do segmento as aspas ja sairam, e o espaco, a quebra de linha e o
#     `>` que eram texto viram U+0001, U+0002 e U+0003. Espelho do awk split_shell_command do .sh.
function Split-ShellCommand {
    param([string]$Command, [switch]$PowerShell)
    $segs = [System.Collections.Generic.List[string]]::new()
    $stack = [System.Collections.Generic.Stack[object]]::new()
    $sb = [System.Text.StringBuilder]::new()
    $heredocs = [System.Collections.Generic.List[object]]::new()
    $ord = [StringComparison]::Ordinal
    $q = [char]'"'; $esc = if ($PowerShell) { [char]'`' } else { [char]'\' }
    $stopOut = "`n`r;|&()'`"#<>``\`$".ToCharArray()
    $stopIn = "`"``\`$".ToCharArray()
    $mask = { param([string]$x) ($x -replace '[ \t\r]', "`u{1}").Replace("`n", "`u{2}").Replace('>', "`u{3}") }
    $flush = { $t = $sb.ToString().Trim(); if ($t) { $segs.Add($t) }; [void]$sb.Clear() }
    $n = $Command.Length; $i = 0; $inStr = $false; $lineStart = 0
    while ($i -lt $n) {
        $j = $Command.IndexOfAny($(if ($inStr) { $stopIn } else { $stopOut }), $i)
        if ($j -lt 0) { $j = $n }
        if ($j -gt $i) { $t = $Command.Substring($i, $j - $i); [void]$sb.Append($(if ($inStr) { & $mask $t } else { $t })) }
        if ($j -ge $n) { break }
        $c = $Command[$j]; $next = if ($j + 1 -lt $n) { $Command[$j + 1] } else { [char]0 }
        $i = $j + 1

        if ($c -eq $esc) {
            if ($next -eq [char]0) { break }
            if ($next -eq "`n" -or ($next -eq "`r" -and $j + 2 -lt $n -and $Command[$j + 2] -eq "`n")) {
                if (-not $inStr) { [void]$sb.Append(' ') }
                $i = $j + $(if ($next -eq "`n") { 2 } else { 3 }); continue
            }
            # `\` antes de letra fica: `C:\dir` sem aspas e' caminho, e o guard troca a barra depois.
            if ($PowerShell -or $(if ($inStr) { '"\`$'.Contains($next) } else { "`"'\ `t;&|<>()#`$``".Contains($next) })) {
                [void]$sb.Append((& $mask ([string]$next))); $i = $j + 2
            }
            else { [void]$sb.Append($c) }
            continue
        }
        if ($c -eq '$' -and $next -eq '(') {
            if ($j + 2 -lt $n -and $Command[$j + 2] -eq '(') {           # $(( conta )): `>` ali compara
                $f = $Command.IndexOf('))', $j + 3, $ord)
                if ($f -gt 0) { [void]$sb.Append('$'); $i = $f + 2; continue }
            }
            [void]$sb.Append('$'); $stack.Push(@($sb.ToString(), $inStr, 'S')); [void]$sb.Clear()
            $segs.Add("`u{10}"); $inStr = $false; $i = $j + 2; continue
        }
        if ($c -eq '`') {                                                 # crase do bash = $( )
            if ($stack.Count -gt 0 -and $stack.Peek()[2] -eq 'C') {
                & $flush; $segs.Add("`u{11}"); $p = $stack.Pop(); [void]$sb.Append($p[0]); $inStr = $p[1]
            }
            else {
                [void]$sb.Append('$'); $stack.Push(@($sb.ToString(), $inStr, 'C')); [void]$sb.Clear()
                $segs.Add("`u{10}"); $inStr = $false
            }
            continue
        }
        if ($inStr) {
            if ($c -eq $q) { if ($PowerShell -and $next -eq $q) { $i++ } else { $inStr = $false } }
            else { [void]$sb.Append($c) }
            continue
        }
        if ($c -eq $q -or $c -eq "'") {
            if ($PowerShell -and $sb.Length -gt 0 -and $sb[$sb.Length - 1] -eq '@' -and ($next -eq "`n" -or $next -eq "`r")) {
                $f = $Command.IndexOf("`n$c@", $i, $ord)                        # here-string: texto ate `'@` no inicio da linha
                [void]$sb.Append('_'); $i = if ($f -lt 0) { $n } else { $f + 3 }; continue
            }
            if ($c -eq $q) { $inStr = $true; continue }
            $f = $i
            if (-not $PowerShell -and $sb.Length -gt 0 -and $sb[$sb.Length - 1] -eq '$') {     # $'...' aceita \'
                while ($f -lt $n -and $Command[$f] -ne "'") { $f += $(if ($Command[$f] -eq '\') { 2 } else { 1 }) }
            }
            else { $f = $Command.IndexOf([char]"'", $i) }
            if ($f -lt 0 -or $f -gt $n) { $f = $n }
            [void]$sb.Append((& $mask $Command.Substring($i, $f - $i))); $i = $f + 1; continue
        }
        if ($c -eq '#') {
            $ant = if ($j -gt 0) { $Command[$j - 1] } else { [char]' ' }
            if ($PowerShell -and $ant -eq '<') {
                $f = $Command.IndexOf('#>', $i, $ord); [void]$sb.Remove($sb.Length - 1, 1); $i = if ($f -lt 0) { $n } else { $f + 2 }
            }
            elseif (" `t`n;|&(".Contains($ant)) { $f = $Command.IndexOf([char]"`n", $i); $i = if ($f -lt 0) { $n } else { $f } }
            else { [void]$sb.Append($c) }
            continue
        }
        if ($c -eq '<') {
            if (-not $PowerShell -and $next -eq '<') {
                if ($j + 2 -lt $n -and $Command[$j + 2] -eq '<') { [void]$sb.Append(' '); $i = $j + 3; continue }
                $m = [regex]::new('\G<<-?[ \t]*(?:"([^"\n]+)"|''([^''\n]+)''|\\?([^\s;|&<>()"'']+))').Match($Command, $j)
                if ($m.Success) { $heredocs.Add(($m.Groups[1].Value + $m.Groups[2].Value + $m.Groups[3].Value)); $i = $j + $m.Length; continue }
            }
            [void]$sb.Append(' '); $i = $j + 1; if (-not $PowerShell -and $next -eq '&') { $i++ }; continue
        }
        if ($c -eq '>') {
            if ($next -ne '(') { [void]$sb.Append('>') }                  # `>(cmd)` e' processo, nao arquivo
            if ($next -eq '|') { $i++ }
            continue
        }
        if ($c -eq '&' -and (($sb.Length -gt 0 -and $sb[$sb.Length - 1] -eq '>') -or $next -eq '>')) {
            if ($next -ne '>') { [void]$sb.Append('&') }                  # `2>&1` fica; `&>arq` vira `>arq`
            continue
        }
        if ($PowerShell -and ($c -eq '(' -or $c -eq ')')) { [void]$sb.Append(' '); continue }
        if ($c -eq '(') {
            if ($next -eq '(' -and $sb.ToString().Trim() -cmatch '^(if|elif|while|until|for|do|then|else|!)?$') {
                $f = $Command.IndexOf('))', $i + 1, $ord); if ($f -gt 0) { $i = $f + 2; continue }
            }
            $stack.Push(@($sb.ToString(), $false, 'P')); [void]$sb.Clear(); $segs.Add("`u{10}"); continue
        }
        if ($c -eq ')') {
            & $flush
            if ($stack.Count -gt 0 -and $stack.Peek()[2] -ne 'C') {
                $segs.Add("`u{11}"); $p = $stack.Pop(); [void]$sb.Append($p[0]); $inStr = $p[1]
            }
            continue
        }
        if ($c -ne "`n" -and $c -ne "`r" -and $c -ne ';' -and $c -ne '|' -and $c -ne '&') { [void]$sb.Append($c); continue }
        & $flush
        if ($c -ne "`n") { continue }
        if ($heredocs.Count -gt 0) {
            # `bash <<EOF` e `cat <<EOF | sh` executam o corpo: ali ele segue sendo comando (em outra maquina, nao).
            $roda = $Command.Substring($lineStart, $j - $lineStart) -match '(?i)(^|[\s;&|(/])(ba|da|z|k)?sh(\.exe)?([\s;&|<)]|$)' -and
            $Command.Substring($lineStart, $j - $lineStart) -notmatch '(?i)(^|[\s;&|(/])(ssh|wsl|docker|podman|kubectl)(\.exe)?\s'
            if (-not $roda) {
                foreach ($tag in $heredocs) {
                    $m = [regex]::new('(?m)\G(?:.*\n)*?[ \t]*' + [regex]::Escape($tag) + '[ \t]*\r?$').Match($Command, [Math]::Min($i, $n))
                    if (-not $m.Success) { $i = $n; break }
                    $i = [Math]::Min($n, $m.Index + $m.Length + 1)
                }
            }
            $heredocs.Clear()
        }
        $lineStart = $i
    }
    & $flush
    while ($stack.Count -gt 0) { [void]$sb.Append($stack.Pop()[0]); & $flush }      # comando cortado no meio
    return , $segs.ToArray()
}

# --- PURA: o comando Bash/PowerShell escreve dentro de um path protegido? Devolve o caminho atingido
#     ou $null. Heuristica de texto: separa em segmentos (Split-ShellCommand), acompanha `cd`,
#     olha redirecao (> e >>), os comandos de escrita acima, `sed -i`/`perl -i`, o git (com -C) e o comando
#     dentro de `bash -c`/`pwsh -Command`. Escrita por script (python -c, node -e) nao e' vista -- a
#     disciplina da regra cobre esse caso.
function Get-BashProtectedWrite {
    param([string]$Command, [string]$Cwd, [string[]]$ProtectedPaths, [string]$HomeDir, [switch]$PowerShell, [int]$Nivel = 0)
    if ([string]::IsNullOrWhiteSpace($Command) -or -not $ProtectedPaths -or $ProtectedPaths.Count -eq 0) { return $null }
    # Pre-filtro (so desempenho): sem redirecao nem nome de comando que escreve, nada abaixo acharia.
    if ($Command -notmatch $script:BashWritePrefilter) { return $null }
    $curDir = $Cwd
    $dirs = [System.Collections.Generic.Stack[string]]::new()
    $hit = {
        param($tok)
        $r = Resolve-CommandPathToken -Token $tok -BaseDir $curDir -HomeDir $HomeDir
        if ($r -and (Test-PathUnderProtected -FilePath $r -ProtectedPaths $ProtectedPaths)) { return $r }
        return $null
    }
    $limpa = { param([string]$x) $x.Replace("`u{1}", ' ').Replace("`u{2}", "`n").Replace("`u{3}", '>') }
    foreach ($seg in (Split-ShellCommand -Command $Command -PowerShell:$PowerShell)) {
        # [char], e nao texto: o -eq de texto segue a cultura, que ignora caractere de controle e acha os dois iguais.
        if ($seg[0] -eq [char]0x10) { $dirs.Push([string]$curDir); continue }
        if ($seg[0] -eq [char]0x11) { if ($dirs.Count -gt 0) { $curDir = $dirs.Pop() }; continue }
        if ($seg.Contains('>') -and $seg -notmatch '(^|\s)\[\[\s') {
            $redirRe = '\d?>{1,2}\s*([^\s>]+)'
            foreach ($m in [regex]::Matches($seg, $redirRe)) {
                $alvo = & $limpa $m.Groups[1].Value
                if ($alvo.StartsWith('&') -or $alvo -eq 'nul') { continue }          # `2>&1`, `> NUL`
                $r = & $hit $alvo
                if ($r) { return $r }
            }
            $seg = [regex]::Replace($seg, $redirRe, ' ')
        }
        $toks = @($seg.Split([char[]]" `t", [StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { & $limpa $_ })
        $i = 0
        while ($i -lt $toks.Count -and ($toks[$i] -match '^[A-Za-z_][A-Za-z0-9_]*=' -or $toks[$i] -in @('sudo', 'command', 'builtin', 'exec', 'nohup', 'time'))) { $i++ }
        if ($i -ge $toks.Count) { continue }
        $cmd = $toks[$i].ToLowerInvariant()
        $cmd = ($cmd -split '[\\/]')[-1] -replace '\.exe$', ''
        $argv = @(if ($i + 1 -lt $toks.Count) { $toks[($i + 1)..($toks.Count - 1)] } else { @() })

        if ($cmd -in $script:CdCommands) {
            # Sem saber para onde foi (`cd "$X"`, `cd -`), o caminho relativo que vem depois fica sem resposta.
            $alvo = @($argv | Where-Object { $_ -notmatch '^-.' } | Select-Object -First 1)
            # `cd pasta/$x` continua dentro de `pasta`.
            $curDir = if ($alvo.Count -eq 0) { $HomeDir } elseif ($alvo[0] -eq '-') { '' }
            else { [string](Resolve-CommandPathToken -Token ($alvo[0] -replace '/[^/$]*\$.*$', '/') -BaseDir $curDir -HomeDir $HomeDir) }
            continue
        }
        if ($cmd -in @('popd', 'pop-location')) { $curDir = ''; continue }
        if ($cmd -in @('bash', 'sh', 'zsh', 'dash', 'ksh', 'pwsh', 'powershell')) {
            $ps = $cmd -in @('pwsh', 'powershell')
            $re = if ($ps) { '(?i)^-c(ommand)?$' } else { '^-[a-z]*c$' }
            for ($k = 0; $k + 1 -lt $argv.Count -and $Nivel -lt 3; $k++) {
                if ($argv[$k] -cnotmatch $re) { continue }
                $corpo = if ($ps) { $argv[($k + 1)..($argv.Count - 1)] -join ' ' } else { $argv[$k + 1] }
                $r = Get-BashProtectedWrite -Command $corpo -Cwd $curDir -ProtectedPaths $ProtectedPaths -HomeDir $HomeDir -PowerShell:$ps -Nivel ($Nivel + 1)
                if ($r) { return $r }
                break
            }
            continue
        }
        if ($cmd -eq 'git') {
            $gitDir = $curDir; $sub = $null
            for ($k = 0; $k -lt $argv.Count; $k++) {
                $a = $argv[$k]
                if ($a -cin @('-C', '--work-tree', '--git-dir') -and $k + 1 -lt $argv.Count) {
                    $gitDir = [string](Resolve-CommandPathToken -Token $argv[$k + 1] -BaseDir $gitDir -HomeDir $HomeDir)
                    $k++; continue
                }
                if ($a -cin @('-c', '--namespace', '--config-env')) { $k++; continue }
                if ($a -match '^-') { continue }
                $sub = $a.ToLowerInvariant(); break
            }
            if (-not $sub) { continue }
            $resto = @($argv | Select-Object -Skip ($k + 1))
            $next = [string]($resto | Where-Object { $_ -notmatch '^-' } | Select-Object -First 1)
            # So leem: `stash list|show`, `worktree list`, `apply --stat|--check` e a simulacao (`--dry-run`; o `-n`
            # do `commit` e do `merge` e' outra coisa). O resto do `stash` (push, pop, drop, puro) mexe na arvore.
            if ($sub -eq 'stash') { if ($next -in @('list', 'show')) { continue } }
            elseif ($sub -notin $script:GitWriteSub) { continue }
            elseif ($sub -eq 'worktree' -and $next -eq 'list') { continue }
            elseif ($sub -eq 'apply' -and @($resto -match '^--(stat|numstat|summary|check)$').Count -gt 0 -and $resto -notcontains '--apply') { continue }
            elseif ($resto -contains '--dry-run') { continue }
            elseif ($sub -in @('add', 'clean', 'rm', 'mv', 'push') -and @($resto -cmatch '^-[a-zA-Z]*n').Count -gt 0) { continue }
            $r = Resolve-CommandPathToken -Token '.' -BaseDir $gitDir -HomeDir $HomeDir
            if ($r -and (Test-PathUnderProtected -FilePath $r -ProtectedPaths $ProtectedPaths)) { return $r }
            continue
        }

        $edita = $cmd -in @('sed', 'perl')
        if ($edita -and @($argv | Where-Object { $_ -cmatch $(if ($cmd -eq 'perl') { '^-[a-zA-HJ-LN-Z0-9]*i' } else { '^-[a-zA-Z]*i|^--in-place' }) }).Count -eq 0) { continue }
        $um = $cmd -in $script:BashWriteFirstArg
        $copia = $cmd -in $script:BashWriteDestArg
        if (-not $edita -and -not $um -and -not $copia -and $cmd -notin $script:BashWriteAnyArg) { continue }

        # Alvos: os posicionais, menos o valor de opcao que nao e' caminho; `-Path`/`-Destination` valem por si.
        $pos = [System.Collections.Generic.List[string]]::new(); $dest = $null; $temScript = $false
        for ($k = 0; $k -lt $argv.Count; $k++) {
            $a = $argv[$k]
            if ($a -notmatch '^-') { $pos.Add($a); continue }
            $valor = if ($k + 1 -lt $argv.Count) { $argv[$k + 1] } else { $null }
            if ($copia -and ($a -match '^-(?:destination|dest)$' -or $a -ceq '-t')) { $dest = $valor; $k++ }
            elseif ($copia -and $a -match '^--target-directory=(.+)$') { $dest = $Matches[1] }
            elseif ($um -and $a -match '^-(?:path|literalpath|filepath)$') { if ($valor) { $pos.Insert(0, $valor) }; $k++ }
            elseif ($a -match $script:PsValueParam -or ($script:PosixValueOpt.ContainsKey($cmd) -and $a -cmatch $script:PosixValueOpt[$cmd])) { $temScript = $true; $k++ }
        }
        # O 1o posicional do sed sem `-e` e' o script; o do chmod/chown, o modo ou o dono.
        if (($cmd -in @('chmod', 'chown') -or ($cmd -eq 'sed' -and -not $temScript)) -and $pos.Count -gt 0) { $pos.RemoveAt(0) }
        $alvos = if ($copia) { @(if ($dest) { $dest } elseif ($pos.Count -gt 1) { $pos[$pos.Count - 1] } elseif ($pos.Count -eq 1) { '.' }) }
        elseif ($um) { @($pos | Select-Object -First 1) } else { $pos }
        foreach ($a in $alvos) { $r = & $hit $a; if ($r) { return $r } }
    }
    return $null
}

# --- I/O (read-only): le o registro + deriva os paths protegidos (self-contido, sem tools/) ----
function Get-ComplementaryRepoProtectedPathsInline {
    param([Parameter(Mandatory)][string]$Cwd)

    $registryPath = Join-Path $Cwd $script:ComplementaryRepoRegistryRelPath
    $cacheRoot = Join-Path $Cwd $script:ComplementaryRepoCacheRelPath

    $protectedPaths = @()
    if (Test-Path -LiteralPath $cacheRoot -PathType Container) {
        $protectedPaths += (Resolve-Path -LiteralPath $cacheRoot).Path
    }
    else {
        $protectedPaths += $cacheRoot
    }

    $data = Import-PowerShellDataFile -LiteralPath $registryPath
    foreach ($entry in @($data.Repos)) {
        $p = [string]$entry['Path']
        if (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path -LiteralPath $p -PathType Container)) {
            $protectedPaths += (Resolve-Path -LiteralPath $p).Path
        }
    }
    return @($protectedPaths | Select-Object -Unique)
}

# --- Fluxo principal ----------------------------------------------------------------------------
function Invoke-ComplementaryRepoGuard {
    param([ValidateSet('ask', 'deny')][string]$OnMatch = 'ask')
    # 0) Forca stdout em UTF-8 sem BOM: o texto emitido tem acentuacao (pt-BR) e o console do
    #    pwsh no Windows NAO escreve UTF-8 em stdout redirecionado -- sem isto o JSON sai na
    #    codepage OEM e chega corrompido ao modelo (medido byte a byte). Molde repetido em
    #    todos os hooks que emitem texto -- auto-suficiente de proposito, sem apontar para um
    #    arquivo vizinho: ate 2026-09-01 este comentario citava o agent-graph-context.ps1, que
    #    foi REMOVIDO do scaffold, e o ponteiro teria sobrevivido ao alvo. Falha aqui NAO aborta
    #    o hook: encoding ruim e' melhor que
    #    hook desativado (num guard, o `return` viraria passthrough silencioso).
    try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }

    # 1) Ler payload (falha -> passthrough)
    try { $raw = [Console]::In.ReadToEnd() } catch { return }
    if ([string]::IsNullOrWhiteSpace($raw)) { return }
    try { $payload = $raw | ConvertFrom-Json } catch { return }

    # 2) Pre-condicoes (qualquer nao-match -> passthrough)
    $evt = Read-NormalizedEvent $payload
    # Bash/PowerShell (2026-10-17): a regra `permissions.ask Edit(...)` nao alcanca escrita via shell
    # (medido em 4 bracos com claude -p 2.1.302), entao o proprio guard le o comando.
    $isShell = $evt.ToolName -in @('Bash', 'PowerShell')
    if (-not $isShell -and $evt.ToolName -notin @('Write', 'Edit', 'apply_patch')) { return }
    # O pre-filtro antes do registro: comando que so le nao paga a leitura dele.
    if ($isShell -and ([string]::IsNullOrWhiteSpace($evt.Command) -or $evt.Command -notmatch $script:BashWritePrefilter)) { return }
    $editados = @(if ($evt.ToolName -eq 'apply_patch') { Get-ApplyPatchPath $evt.Command } else { $evt.FilePath }) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    if (-not $isShell -and -not $editados) { return }
    $saida = if ($OnMatch -eq 'deny') { 'Bloqueado: neste harness nao ha confirmacao. Se a escrita for mesmo necessaria, quem usa o projeto faz fora daqui.' }
    else { 'Confirme que quer mesmo escrever fora do projeto atual.' }

    $cwd = $evt.Cwd
    if ([string]::IsNullOrWhiteSpace($cwd)) { $cwd = (Get-Location).Path }

    # O registro mora na raiz do projeto. O cwd do shell persiste entre chamadas: depois de um
    # `cd` para dentro do repo complementar, a raiz so se acha pelo CLAUDE_PROJECT_DIR.
    $root = $cwd
    if (-not (Test-Path -LiteralPath (Join-Path $root $script:ComplementaryRepoRegistryRelPath) -PathType Leaf) -and $env:CLAUDE_PROJECT_DIR) {
        $root = $env:CLAUDE_PROJECT_DIR
    }
    elseif ($OnMatch -eq 'deny' -and -not (Test-Path -LiteralPath (Join-Path $root $script:ComplementaryRepoRegistryRelPath) -PathType Leaf)) {
        # O Codex nao tem CLAUDE_PROJECT_DIR; aberto numa subpasta, a raiz sai de onde este script mora.
        $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    }
    $registryPath = Join-Path $root $script:ComplementaryRepoRegistryRelPath
    if (-not (Test-Path -LiteralPath $registryPath -PathType Leaf)) { return }   # nada registrado -> passthrough

    # 3) Registro presente: erro ao ler/resolver = "ask" no Write/Edit (fail-safe assimetrico,
    #    Decisao 4). No shell, silencio: pedir em todo `ls` por um registro quebrado e' ruido.
    try {
        $protectedPaths = Get-ComplementaryRepoProtectedPathsInline -Cwd $root
    }
    catch {
        if ($isShell) { return }
        Write-Output (New-HookDecisionJson -Decision $OnMatch `
                -Reason 'Nao foi possivel verificar o registro de repositorios complementares (.claude/complementary-repos.psd1). Confirmacao exigida.')
        return
    }

    if ($isShell) {
        # Sem o nome de nenhuma pasta protegida no comando, no cwd, no home ou no TEMP, nada abaixo acharia (mesma
        # ideia do gate do .sh, que o Codex nao tem).
        $onde = "$($evt.Command) $cwd $HOME $([IO.Path]::GetTempPath())"
        $citada = $false
        foreach ($p in $protectedPaths) {
            if ($onde.IndexOf(($p.TrimEnd('\', '/') -split '[\\/]')[-1], [StringComparison]::OrdinalIgnoreCase) -ge 0) { $citada = $true; break }
        }
        if (-not $citada) { return }
        # O Codex chama de `Bash` tambem o PowerShell, que e' o shell dele no Windows (visto nas sessoes do 0.180.0).
        $psShell = $evt.ToolName -eq 'PowerShell' -or ($OnMatch -eq 'deny' -and $env:OS -eq 'Windows_NT')
        $alvo = $null
        try { $alvo = Get-BashProtectedWrite -Command $evt.Command -Cwd $cwd -ProtectedPaths $protectedPaths -HomeDir $HOME -PowerShell:$psShell } catch { return }
        if ($alvo) {
            Write-Output (New-HookDecisionJson -Decision $OnMatch `
                    -Reason "O comando escreve em '$alvo', que pertence a um repositorio complementar registrado (leitura-only). $saida")
        }
        return
    }

    # Resolve `..` como o ramo do shell faz; o que nao resolve (tem `$`) segue como veio.
    foreach ($caminho in $editados) {
        $destino = Resolve-CommandPathToken -Token $caminho -BaseDir $cwd -HomeDir $HOME
        if (-not $destino) { $destino = $caminho }
        if (Test-PathUnderProtected -FilePath $destino -ProtectedPaths $protectedPaths) {
            Write-Output (New-HookDecisionJson -Decision $OnMatch `
                    -Reason "O caminho '$caminho' pertence a um repositorio complementar registrado (leitura-only). $saida")
            return
        }
    }
}

# --- Guard: roda o fluxo so quando NAO dot-sourced (Pester faz `. complementary-repo-guard.ps1`)
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ComplementaryRepoGuard -OnMatch $OnMatch
}
