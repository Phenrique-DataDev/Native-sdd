<#
.SYNOPSIS
    Hook PreToolUse (matcher "Bash") — guard de SEGREDOS em modo "ask" (educar, nao barrar).

.DESCRIPTION
    Irmao do destructive-guard. Em cada tool Bash decide:
      - comando le/exfiltra arquivo de segredo (cat/type/Get-Content .env, *.pem, secrets/…)
          -> permissionDecision "ask"  (o deny de `Read(.env)` cobre cat/head/tail, mas nao
             type/Get-Content, leitura indireta nem maquina sem managed policy)
      - `git commit` que levaria segredo de ALTA confianca            -> "ask"
        (o staged, mais o que `git add`, `commit -a` e `commit <arquivo>` do mesmo comando trazem)
      - `git push`  cujo diff a ENVIAR contem segredo de ALTA confianca -> "ask"
      - commit/push que nao deu para verificar (pasta nao resolvida,
        git com erro, prazo estourado)                               -> "ask" com o motivo
      - qualquer outro caso                                          -> PASSTHROUGH (exit 0)

    O hook roda ANTES do comando, na pasta da sessao. Por isso ele le o comando e segue `cd`,
    `pushd`, `Set-Location`, `git -C`, subshell e variavel atribuida ali mesmo. O que o comando
    ainda vai criar (`echo x > f && git add f`) nao existe nesse momento e escapa daqui: quem ve o
    conteudo final e' o pre-commit.

    Confidence no commit/push = 'High' (mesmo nivel do pre-commit deterministico): so
    formatos especificos de credencial (AKIA…, gh?_…, BEGIN PRIVATE KEY…, JWT). Assignments
    genericos (Medium) NAO viram prompt aqui — evitam falso-positivo em config/docs/testes.
    A leitura de arquivo de segredo (.env/chave) segue em "ask" independente de confidence.

    NUNCA usa "deny": apenas pede confirmacao. A rede DETERMINISTICA (bloqueio real) é o
    git pre-commit do scaffold (.githooks/secret-scan.ps1) + a managed policy. Este hook é a
    camada que ainda pega o segredo mesmo quando o pre-commit é pulado (`--no-verify`).

    Fail-safe ASSIMÉTRICO (igual ao destructive-guard): antes de confirmar que o comando é relevante,
    qualquer erro vira PASSTHROUGH; DEPOIS, qualquer erro vira "ask" — nunca silencia por engano.

    Deteccao vem da lib UNICA lib/secret-patterns.ps1 (dot-sourced). Schema do hook verificado
    via context7 (/websites/code_claude, 2026-06-07): igual ao destructive-guard.

    Funcoes puras sao dot-sourceaveis para teste; o fluxo so roda quando NAO é dot-sourced.
#>

Set-StrictMode -Version Latest

# Lib unica de deteccao (mesma pasta, sob lib/). Sem ela, o hook degrada para passthrough.
$script:SecretLib = Join-Path $PSScriptRoot 'lib/secret-patterns.ps1'
if (Test-Path -LiteralPath $script:SecretLib) { . $script:SecretLib }
# So a leitura do comando (Get-GuardCommandList, ConvertTo-GuardSegment). Sem ela, o guard olha o texto cru.
$script:CommandLib = Join-Path $PSScriptRoot 'lib/destructive-patterns.ps1'
if (Test-Path -LiteralPath $script:CommandLib) { . $script:CommandLib }

# --- Acesso seguro a propriedade sob StrictMode (PSCustomObject do ConvertFrom-Json) ----------
function Get-PropOrNull {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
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

# --- PURA: segmentos do comando e do que `bash -c "…"`/`eval "…"` executam -----------------------
# Com o nome do comando normalizado (`(cat`, `/usr/bin/git`, `\cat`).
function Get-SecretGuardSegment {
    param([string]$Command)
    $temLib = [bool](Get-Command Get-GuardCommandList -ErrorAction SilentlyContinue)
    $lista = if ($temLib) { Get-GuardCommandList $Command } else { @($Command) }
    $segs = foreach ($c in $lista) {
        # Citado entre aspas ou em heredoc nao e' comando: confirma no texto sem eles.
        $alt = $temLib -and (Test-HasAltCommandForm $c) -and (Test-HasAltCommandForm (Remove-GuardQuotedText $c))
        foreach ($seg in [regex]::Split($c, '&&|\|\||;|\r?\n|\|')) { if ($temLib) { ConvertTo-GuardSegment $seg -Alt:$alt } else { $seg } }
    }
    return , @($segs)
}

# --- PURA: o comando é um `git <…> <sub>`? ----------------------------------------------------
function Test-IsGitSubcommand {
    param([string]$Command, [Parameter(Mandatory)][string]$Sub)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    foreach ($seg in (Get-SecretGuardSegment $Command)) {
        if ($seg -match ('(?:^|\s)git\s+(?:\S+\s+)*' + [regex]::Escape($Sub) + '(?:\s|$)')) { return $true }
    }
    return $false
}

# --- PURA: o comando le/exfiltra um arquivo de segredo? ---------------------------------------
function Test-IsSecretRead {
    # Casa leitores comuns (cat/type/Get-Content/gc/bat/less/more/head/tail/strings) cujo
    # argumento aponta para um arquivo de segredo (Test-IsSecretFilePath, da lib).
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    if (-not (Get-Command Test-IsSecretFilePath -ErrorAction SilentlyContinue)) { return $false }
    $readers = '(?:cat|type|gc|Get-Content|bat|less|more|head|tail|strings|nl)'
    foreach ($seg in (Get-SecretGuardSegment $Command)) {
        if ($seg -notmatch ('(?i)(?:^|\s)' + $readers + '\s')) { continue }
        # Tokeniza o segmento e testa cada token que pareca um caminho.
        foreach ($tok in ($seg -split '\s+')) {
            $t = $tok.Trim('"', "'")
            if ($t -and -not $t.StartsWith('-') -and (Test-IsSecretFilePath $t)) { return $true }
        }
    }
    return $false
}

# --- PURA: extrai as linhas ADICIONADAS de um diff unificado ----------------------------------
function Get-AddedLine {
    # Duas passadas de regex, e nao um laco por linha: num diff de 110 mil linhas o laco custava
    # 1,4 s. So o cabecalho `+++ b/...` cai fora; conteudo que comeca com `++` continua valendo.
    param([string]$DiffText)
    if ([string]::IsNullOrEmpty($DiffText)) { return '' }
    $t = [regex]::Replace($DiffText, '(?m)^(?:[^+\n].*|\+\+\+ (?:"?b/|/dev/null).*)?(?:\n|\z)', '')
    return [regex]::Replace($t, '(?m)^\+', '').Replace("`r", '').TrimEnd("`n")
}

# --- PURA: leitor de comando de shell (Bash e PowerShell) -------------------------------------
# Transforma o texto em eventos na ordem de execucao: @{Kind='cmd';Words} e open/close de subshell.
# Expansao vira marcador, resolvido so na interpretacao (a variavel pode ter sido atribuida antes
# no mesmo comando): 1 NOME 2 = variavel, 3 = desconhecido, 4 = pasta atual.
$script:MkVar = [string][char]1
$script:MkEnd = [string][char]2
$script:MkUnknown = [string][char]3
$script:MkCwd = [string][char]4
$script:PlainBash = [regex]'\G[^\s''"\\`$#<>|&;()~]+'
$script:PlainPs = [regex]'\G[^\s''"`$#<>|&;(){}@~]+'
$script:PlainDqBash = [regex]'\G[^"\\`$]+'
$script:PlainDqPs = [regex]'\G[^"`$]+'
$script:VarBash = [regex]'\G[A-Za-z_][A-Za-z0-9_]*'
$script:VarPs = [regex]'\G(?:env:)?[A-Za-z_][A-Za-z0-9_]*'

function Get-SubstitutionMark {
    # $(pwd) e $(git rev-parse --show-toplevel) apontam para o mesmo repositorio da pasta atual.
    param([string]$Inner)
    if ($Inner.Trim() -match '^(?:pwd(?: -[LPW])?|git rev-parse --show-toplevel)$') { return $script:MkCwd }
    return $script:MkUnknown
}

function Read-ShellDollar {
    # $St.I aponta para o `$`. Devolve o texto (ou marcador) da expansao e avanca o indice.
    param($St)
    $t = $St.T; $i = $St.I
    $n = if ($i + 1 -lt $t.Length) { [string]$t[$i + 1] } else { '' }
    if ($n -eq '(') {
        $St.I = $i + 2
        $St.Out.Add(@{ Kind = 'open' })
        Read-ShellBlock $St ')'
        $St.Out.Add(@{ Kind = 'close' })
        return (Get-SubstitutionMark $t.Substring($i + 2, [Math]::Max(0, $St.I - $i - 3)))
    }
    if ($n -eq '{') {
        $e = $t.IndexOf('}', $i)
        if ($e -lt 0) { $St.I = $t.Length; return $script:MkUnknown }
        $St.I = $e + 1
        $name = $t.Substring($i + 2, $e - $i - 2)
        if ($name -match '^(?:env:)?[A-Za-z_][A-Za-z0-9_]*$') { return $script:MkVar + $name + $script:MkEnd }
        return $script:MkUnknown
    }
    $rx = if ($St.Ps) { $script:VarPs } else { $script:VarBash }
    $m = $rx.Match($t, $i + 1)
    if ($m.Success) { $St.I = $i + 1 + $m.Length; return $script:MkVar + $m.Value + $script:MkEnd }
    if ($n -eq '' -or $n -match '[\s"''/\\.,:)]') { $St.I = $i + 1; return '$' }
    $St.I = $i + 2
    return $script:MkUnknown
}

function Read-ShellBacktick {
    # Bash: `comando`. $St.I aponta para a primeira crase.
    param($St)
    $e = $St.I + 1
    while ($e -lt $St.T.Length -and $St.T[$e] -ne '`') { if ($St.T[$e] -eq '\') { $e++ }; $e++ }
    $inner = $St.T.Substring($St.I + 1, [Math]::Max(0, [Math]::Min($e, $St.T.Length) - $St.I - 1))
    $St.I = [Math]::Min($e + 1, $St.T.Length)
    $St.Out.Add(@{ Kind = 'open' })
    $sub = @{ T = $inner; I = 0; Ps = $false; Out = $St.Out }
    Read-ShellBlock $sub ''
    $St.Out.Add(@{ Kind = 'close' })
    return (Get-SubstitutionMark $inner)
}

function Read-ShellDoubleQuote {
    # $St.I aponta para o caractere depois da aspa de abertura.
    param($St, [System.Text.StringBuilder]$Sb)
    $t = $St.T
    $plain = if ($St.Ps) { $script:PlainDqPs } else { $script:PlainDqBash }
    while ($St.I -lt $t.Length) {
        $m = $plain.Match($t, $St.I)
        if ($m.Success) { [void]$Sb.Append($m.Value); $St.I += $m.Length; continue }
        $c = [string]$t[$St.I]
        $n = if ($St.I + 1 -lt $t.Length) { [string]$t[$St.I + 1] } else { '' }
        if ($c -eq '"') {
            if ($St.Ps -and $n -eq '"') { [void]$Sb.Append('"'); $St.I += 2; continue }
            $St.I++; return
        }
        if ($c -eq '$') { [void]$Sb.Append((Read-ShellDollar $St)); continue }
        if ($c -eq '`' -and -not $St.Ps) { [void]$Sb.Append((Read-ShellBacktick $St)); continue }
        if ($c -eq '\' -and $n -notmatch '^["$`\\\n]$') { [void]$Sb.Append('\'); $St.I++; continue }
        # escape: crase no PowerShell, barra no Bash
        if ($n -ne "`n") { [void]$Sb.Append($n) }
        $St.I += 2
    }
}

function Read-ShellBlock {
    # Le ate $Close (ou o fim do texto), acumulando eventos em $St.Out.
    param($St, [string]$Close)
    $t = $St.T
    $plain = if ($St.Ps) { $script:PlainPs } else { $script:PlainBash }
    $words = [System.Collections.Generic.List[string]]::new()
    $sb = [System.Text.StringBuilder]::new()
    $has = $false; $flag = @{ Redir = $false }
    $heredocs = [System.Collections.Generic.List[object]]::new()
    $endWord = {
        if ($has) { if ($flag.Redir) { $flag.Redir = $false } else { $words.Add($sb.ToString()) }; [void]$sb.Clear(); $has = $false }
    }
    $endCmd = {
        . $endWord
        $flag.Redir = $false
        if ($words.Count -gt 0) { $St.Out.Add(@{ Kind = 'cmd'; Words = $words.ToArray() }); $words.Clear() }
    }
    while ($St.I -lt $t.Length) {
        $m = $plain.Match($t, $St.I)
        if ($m.Success) { [void]$sb.Append($m.Value); $has = $true; $St.I += $m.Length; continue }
        $c = [string]$t[$St.I]
        $n = if ($St.I + 1 -lt $t.Length) { [string]$t[$St.I + 1] } else { '' }
        if ($c -eq "`n") {
            . $endCmd; $St.I++
            foreach ($h in $heredocs) {
                # corpo do heredoc e' dado, nao comando
                while ($St.I -lt $t.Length) {
                    $e = $t.IndexOf("`n", $St.I); if ($e -lt 0) { $e = $t.Length }
                    $line = $t.Substring($St.I, $e - $St.I)
                    $St.I = [Math]::Min($e + 1, $t.Length)
                    if ($h.Dash) { $line = $line.TrimStart("`t") }
                    if ($line -ceq $h.Tag) { break }
                }
            }
            $heredocs.Clear()
            continue
        }
        if ([char]::IsWhiteSpace($t[$St.I])) { . $endWord; $St.I++; continue }
        switch -CaseSensitive ($c) {
            "'" {
                $has = $true
                $e = $St.I + 1
                while ($e -lt $t.Length) {
                    $e = $t.IndexOf("'", $e); if ($e -lt 0) { $e = $t.Length; break }
                    if ($St.Ps -and $e + 1 -lt $t.Length -and $t[$e + 1] -eq "'") { $e += 2; continue }
                    break
                }
                $e = [Math]::Min($e, $t.Length)
                $lit = $t.Substring($St.I + 1, $e - $St.I - 1)
                [void]$sb.Append($(if ($St.Ps) { $lit.Replace("''", "'") } else { $lit }))
                $St.I = [Math]::Min($e + 1, $t.Length)
            }
            '"' { $has = $true; $St.I++; Read-ShellDoubleQuote $St $sb }
            '$' {
                if (-not $St.Ps -and $n -eq "'") {
                    $e = $St.I + 2
                    while ($e -lt $t.Length -and $t[$e] -ne "'") { if ($t[$e] -eq '\') { $e++ }; $e++ }
                    $e = [Math]::Min($e, $t.Length)
                    [void]$sb.Append($t.Substring($St.I + 2, $e - $St.I - 2)); $St.I = [Math]::Min($e + 1, $t.Length)
                }
                else { $x = Read-ShellDollar $St; [void]$sb.Append($x) }
                $has = $true
            }
            '`' {
                if ($St.Ps) { if ($n -ne "`n") { [void]$sb.Append($n); $has = $true }; $St.I += 2 }
                else { $x = Read-ShellBacktick $St; [void]$sb.Append($x); $has = $true }
            }
            '\' { if ($n -ne "`n") { [void]$sb.Append($n); $has = $true }; $St.I += 2 }
            '~' {
                if (-not $has -and $n -match '^(?:[/\\\s;&|)]|)$') { [void]$sb.Append($script:MkVar + 'HOME' + $script:MkEnd) }
                else { [void]$sb.Append('~') }
                $has = $true; $St.I++
            }
            '#' {
                if ($has) { [void]$sb.Append('#'); $St.I++ }
                else { $e = $t.IndexOf("`n", $St.I); $St.I = if ($e -lt 0) { $t.Length } else { $e } }
            }
            '@' {
                $m = [regex]::Match($t.Substring($St.I), '^@(["''])[ \t]*\n[\s\S]*?\n\1@')
                if (-not $has -and $m.Success) { [void]$sb.Append($m.Value.Substring(2, $m.Length - 4).Trim("`n")); $St.I += $m.Length }
                elseif ($has -and $n -eq '{') {
                    $e = $t.IndexOf('}', $St.I); if ($e -lt 0) { $e = $t.Length - 1 }
                    [void]$sb.Append($t.Substring($St.I, $e - $St.I + 1)); $St.I = $e + 1
                }
                else { [void]$sb.Append('@'); $St.I++ }
                $has = $true
            }
            '<' {
                $m = [regex]::Match($t.Substring($St.I, [Math]::Min(200, $t.Length - $St.I)), '^<<(-?)[ \t]*(?:''([^''\n]+)''|"([^"\n]+)"|\\?([^\s;&|<>()''"]+))')
                if (-not $St.Ps -and $m.Success -and $n -eq '<' -and $m.Value -notlike '<<<*') {
                    . $endWord
                    $heredocs.Add(@{ Dash = [bool]$m.Groups[1].Value; Tag = $m.Groups[2].Value + $m.Groups[3].Value + $m.Groups[4].Value })
                    $St.I += $m.Length
                }
                else {
                    . $endWord
                    while ($St.I -lt $t.Length -and $t[$St.I] -eq '<') { $St.I++ }
                    if ($St.I -lt $t.Length -and $t[$St.I] -eq '&') { $St.I++ }
                    # <(comando): substituicao de processo segue como subshell
                    if ($St.I -ge $t.Length -or $t[$St.I] -ne '(') { $flag.Redir = $true }
                }
            }
            '>' {
                if ($has -and $sb.ToString() -match '^\d$') { [void]$sb.Clear(); $has = $false }
                . $endWord
                while ($St.I -lt $t.Length -and $t[$St.I] -eq '>') { $St.I++ }
                if ($St.I -lt $t.Length -and '&|'.Contains($t[$St.I])) { $St.I++ }
                $flag.Redir = $true
            }
            '(' {
                . $endCmd; $St.I++
                $St.Out.Add(@{ Kind = 'open' }); Read-ShellBlock $St ')'; $St.Out.Add(@{ Kind = 'close' })
            }
            ')' { . $endCmd; $St.I++; if ($Close -eq ')') { return } }
            '&' { if ($n -eq '>') { . $endWord; $St.I++ } else { . $endCmd; $St.I++ } }
            default { . $endCmd; $St.I++ }   # ; | e, no PowerShell, { }
        }
    }
    . $endCmd
}

function Get-ShellEvent {
    param([string]$Text, [string]$Dialect = 'Bash')
    $st = @{ T = $Text.Replace("`r", ''); I = 0; Ps = ($Dialect -eq 'PowerShell'); Out = [System.Collections.Generic.List[object]]::new() }
    Read-ShellBlock $st ''
    return , $st.Out.ToArray()
}

# --- Pastas ----------------------------------------------------------------------------------
function Resolve-GitOpDir {
    # $Base e o retorno: @{ Path; Why }. Path nulo = nao deu para saber, e Why diz o motivo.
    param($Base, [AllowNull()][string]$Arg, [switch]$Unknown)
    if ($Unknown) { return @{ Path = $null; Why = 'a pasta vem de variavel ou subcomando que o guard nao resolve' } }
    if ([string]::IsNullOrEmpty($Arg)) { return $Base }
    $p = $Arg
    if ($IsWindows) {
        if ($p -match '^/(?:cygdrive/)?([A-Za-z])(/.*)?$') { $p = $Matches[1] + ':' + $(if ($Matches.Count -gt 2) { $Matches[2] } else { '/' }) }
        elseif ($p.StartsWith('/') -and -not $p.StartsWith('//')) {
            # /tmp e outros montados: so o Git Bash sabe para onde apontam
            $w = if (Get-Command cygpath -ErrorAction SilentlyContinue) { & cygpath -w -- $p 2>$null } else { $null }
            if (-not $w) { return @{ Path = $null; Why = "a pasta '$Arg' nao foi traduzida para o Windows" } }
            $p = [string]$w
        }
    }
    try {
        if (-not [System.IO.Path]::IsPathFullyQualified($p)) {
            if (-not $Base.Path) { return $Base }
            $p = [System.IO.Path]::Combine($Base.Path, $p)
        }
        $p = [System.IO.Path]::GetFullPath($p)
    }
    catch { return @{ Path = $null; Why = "a pasta '$Arg' e invalida" } }
    if (-not [System.IO.Directory]::Exists($p)) { return @{ Path = $null; Why = "a pasta '$Arg' ainda nao existe" } }
    return @{ Path = $p; Why = '' }
}

function Expand-ShellWord {
    # Resolve os marcadores. $null = depende de algo que so existe na execucao.
    param([string]$Word, $State)
    if ($Word.IndexOfAny([char[]](1, 3, 4)) -lt 0) { return $Word }
    if ($Word.Contains($script:MkUnknown)) { return $null }
    $out = [System.Text.StringBuilder]::new(); $i = 0
    foreach ($m in [regex]::Matches($Word, '\x01([^\x02]*)\x02|\x04')) {
        [void]$out.Append($Word, $i, $m.Index - $i); $i = $m.Index + $m.Length
        $name = $m.Groups[1].Value
        if ($m.Value -eq $script:MkCwd -or $name -ceq 'PWD') { $v = $State.Cwd.Path }
        elseif ($State.Vars.ContainsKey($name)) { $v = $State.Vars[$name] }
        else {
            $v = [Environment]::GetEnvironmentVariable(($name -replace '^env:', ''))
            if (-not $v -and $name -eq 'HOME') { $v = [Environment]::GetFolderPath('UserProfile') }
        }
        if ([string]::IsNullOrEmpty($v)) { return $null }
        [void]$out.Append($v)
    }
    [void]$out.Append($Word, $i, $Word.Length - $i)
    return $out.ToString()
}

# --- PURA: argumentos de git add / commit / push ----------------------------------------------
function Get-AddSpec {
    # All = arvore inteira; Untracked = inclui novos; Ignored = -f, inclui ignorados.
    param([AllowEmptyCollection()][object[]]$Words)
    $s = @{ All = $false; Untracked = $true; Ignored = $false; Paths = @(); Skip = $false }
    $end = $false
    foreach ($w in $Words) {
        if ($null -eq $w) { $s.All = $true; continue }
        if (-not $end -and $w -eq '--') { $end = $true; continue }
        if (-not $end -and $w.StartsWith('--')) {
            switch -Regex ($w) {
                '^--(update|patch|interactive|edit|renormalize|refresh)$' { $s.Untracked = $false }
                '^--force$' { $s.Ignored = $true }
                '^--dry-run$' { $s.Skip = $true }
                '^--pathspec-from-file' { $s.All = $true }
            }
            continue
        }
        if (-not $end -and $w -match '^-[A-Za-z]') {
            if ($w -cmatch '[upei]') { $s.Untracked = $false }
            if ($w -cmatch 'f') { $s.Ignored = $true }
            if ($w -cmatch 'n') { $s.Skip = $true }
            continue
        }
        $s.Paths += $w
    }
    if ($s.Paths.Count -eq 0) { $s.All = $true }
    return $s
}

function Get-CommitSpec {
    # All = commit -a; Paths = commit <arquivos>, que grava a versao do disco e nao a do index.
    param([AllowEmptyCollection()][object[]]$Words)
    $s = @{ All = $false; Paths = @() }
    $skip = $false; $end = $false
    foreach ($w in $Words) {
        if ($skip) { $skip = $false; continue }
        if ($null -eq $w) { $s.All = $true; continue }
        if ($end) { $s.Paths += $w; continue }
        if ($w -eq '--') { $end = $true; continue }
        if ($w.StartsWith('--')) {
            if ($w -match '^--(all|interactive|patch)$' -or $w -like '--pathspec-from-file*') { $s.All = $true }
            if ($w -cmatch '^--(message|file|author|date|template|reuse-message|reedit-message|fixup|squash|cleanup|trailer|pathspec-from-file)$') { $skip = $true }
            continue
        }
        if ($w -cmatch '^-([A-Za-z].*)$') {
            foreach ($ch in $Matches[1].ToCharArray()) {
                if ($ch -ceq 'a' -or $ch -ceq 'p') { $s.All = $true }
                if ('mFCct'.Contains($ch)) { $skip = $w.EndsWith([string]$ch) -and $w.IndexOf($ch) -eq $w.Length - 1; break }
                if ('uS'.Contains($ch)) { break }
            }
            continue
        }
        $s.Paths += $w
    }
    return $s
}

function Get-PushSpec {
    # Refs = o lado local de cada refspec. Vazio = HEAD. Nothing = so apaga ref remota.
    param([AllowEmptyCollection()][object[]]$Words)
    $s = @{ Remote = 'origin'; Refs = @(); Nothing = $false; Why = '' }
    $pos = @(); $skip = $false; $delete = $false
    foreach ($w in $Words) {
        if ($skip) { $skip = $false; continue }
        if ($null -eq $w) { $pos += ''; continue }
        if ($w -cmatch '^(-d|--delete)$') { $delete = $true; continue }
        if ($w -match '^--(all|mirror|branches)$') { $s.Why = "o push com $w envia mais de um ramo"; continue }
        if ($w -cmatch '^(-o|--push-option|--receive-pack|--exec|--repo)$') { $skip = $true; continue }
        if ($w.StartsWith('-')) { continue }
        $pos += $w
    }
    if ($pos.Count -gt 0 -and $pos[0]) { $s.Remote = $pos[0] }
    $specs = @($pos | Select-Object -Skip 1)
    foreach ($r in $specs) {
        $src = ($r -replace '^\+', '') -replace ':.*$', ''
        if ($r -and -not $src) { continue }          # ':ramo' apaga
        $s.Refs += $(if ($src -and $src -ne 'tag') { $src } else { 'HEAD' })
    }
    if ($delete -or ($specs.Count -gt 0 -and $s.Refs.Count -eq 0)) { $s.Nothing = $true }
    if ($s.Refs.Count -eq 0) { $s.Refs = @('HEAD') }
    $s.Refs = @($s.Refs | Select-Object -Unique)
    return $s
}

# --- Interpretacao: em que pasta cada git commit/push roda, e o que o commit vai levar ---------
$script:ShellKeywords = @('then', 'do', 'else', 'elif', 'if', 'while', 'until', '!', '{', '}', 'time', 'command', 'builtin', 'exec', 'nohup')
$script:ShellWrappers = @('env', 'sudo', 'timeout', 'nice', 'xargs', 'stdbuf', 'winpty', 'rtk')
$script:ShellCd = @('cd', 'chdir', 'pushd', 'set-location', 'sl', 'push-location')

function Get-GitOperation {
    param([string]$Command, [string]$Dialect = 'Bash', [string]$BaseDir)
    $state = @{
        Cwd = Resolve-GitOpDir @{ Path = $null; Why = 'a pasta da sessao e desconhecida' } $BaseDir
        Old = $null; Stack = @(); Adds = [System.Collections.Generic.List[object]]::new()
        Vars = [System.Collections.Generic.Dictionary[string, string]]::new($(if ($Dialect -eq 'PowerShell') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }))
        Ops = [System.Collections.Generic.List[object]]::new()
    }
    Invoke-ShellEvent (Get-ShellEvent $Command $Dialect) $state 0
    return , $state.Ops.ToArray()
}

function Invoke-ShellEvent {
    param([object[]]$Events, $State, [int]$Depth)
    $scopes = [System.Collections.Generic.Stack[object]]::new()
    foreach ($ev in $Events) {
        if ($ev.Kind -eq 'open') { $scopes.Push(@($State.Cwd, $State.Old, $State.Stack)); continue }
        if ($ev.Kind -eq 'close') { $State.Cwd, $State.Old, $State.Stack = $scopes.Pop(); continue }

        $raw = @($ev.Words); $k = 0; $custom = $false
        # Atribuicoes: NOME=valor (Bash) e $nome = valor (PowerShell)
        while ($k -lt $raw.Count) {
            if ($raw[$k] -match '^(?:export|declare|local|readonly)$') { $k++; continue }
            if ($raw[$k] -match '^(?:([A-Za-z_][A-Za-z0-9_]*)|\x01([^\x02]+)\x02)=([\s\S]*)$') {
                $name = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
                $State.Vars[$name] = Expand-ShellWord $Matches[3] $State
                if ($name -match '^GIT_(DIR|WORK_TREE|INDEX_FILE)$') { $custom = $true }
                $k++; continue
            }
            if ($raw[$k] -match '^\x01([^\x02]+)\x02$' -and $k + 1 -lt $raw.Count -and $raw[$k + 1] -eq '=') {
                $State.Vars[$Matches[1]] = if ($raw.Count -eq $k + 3) { Expand-ShellWord $raw[$k + 2] $State } else { $null }
                $k += 2; continue
            }
            if ($script:ShellKeywords -ccontains $raw[$k]) { $k++; continue }
            break
        }
        if ($k -ge $raw.Count) { continue }
        $w = @(for ($j = $k; $j -lt $raw.Count; $j++) { , (Expand-ShellWord $raw[$j] $State) })
        if ($null -eq $w[0]) { continue }
        $name = ($w[0] -replace '^.*[/\\]', '' -replace '\.exe$', '').ToLowerInvariant()

        if ($script:ShellWrappers -contains $name) {
            $at = -1
            for ($j = 1; $j -lt $w.Count; $j++) { if ($w[$j] -match '^(?:.*[/\\])?git(?:\.exe)?$') { $at = $j; break } }
            if ($at -lt 0) { continue }
            $w = @($w[$at..($w.Count - 1)]); $raw = @($raw[($k + $at)..($raw.Count - 1)]); $k = 0; $name = 'git'
        }

        # Shell dentro de shell: bash -c '...', eval '...', pwsh -Command '...'
        if ($Depth -lt 3 -and $name -match '^(bash|sh|zsh|dash|eval|pwsh|powershell)$') {
            $inner = $null
            if ($name -eq 'eval') { $inner = @($raw | Select-Object -Skip ($k + 1)) -join ' ' }
            else {
                for ($j = 1; $j -lt $w.Count - 1; $j++) {
                    if ($w[$j] -match '^-(?:[a-z]*c|command)$') { $inner = if ($name -match '^p') { @($raw | Select-Object -Skip ($k + $j + 1)) -join ' ' } else { $raw[$k + $j + 1] }; break }
                }
            }
            if ($inner) {
                $src = [regex]::Replace($inner, '\x01([^\x02]*)\x02', '${$1}').Replace($script:MkCwd, '$PWD').Replace($script:MkUnknown, '$?')
                $keep = @($State.Cwd, $State.Old, $State.Stack)
                Invoke-ShellEvent (Get-ShellEvent $src $(if ($name -match '^p') { 'PowerShell' } else { 'Bash' })) $State ($Depth + 1)
                if ($name -ne 'eval') { $State.Cwd, $State.Old, $State.Stack = $keep }
            }
            continue
        }

        if ($script:ShellCd -contains $name) {
            $target = ''; $found = $false
            for ($j = 1; $j -lt $w.Count; $j++) {
                if ($null -ne $w[$j] -and $w[$j] -match '^-.' ) { continue }
                $target = $w[$j]; $found = $true; break
            }
            $prev = $State.Cwd
            if ($name -match '^push') { $State.Stack = @(, $prev) + $State.Stack }
            if (-not $found) { if ($name -notmatch 'location|^pushd$|^sl$') { $State.Cwd = Resolve-GitOpDir $prev (Expand-ShellWord ($script:MkVar + 'HOME' + $script:MkEnd) $State) } }
            elseif ($null -eq $target) { $State.Cwd = Resolve-GitOpDir $prev -Unknown }
            elseif ($target -eq '-') { $State.Cwd = if ($State.Old) { $State.Old } else { Resolve-GitOpDir $prev -Unknown } }
            else { $State.Cwd = Resolve-GitOpDir $prev $target }
            $State.Old = $prev
            continue
        }
        if ($name -eq 'popd' -or $name -eq 'pop-location') {
            if ($State.Stack.Count -gt 0) { $State.Cwd = $State.Stack[0]; $State.Stack = @($State.Stack | Select-Object -Skip 1) }
            else { $State.Cwd = Resolve-GitOpDir $State.Cwd -Unknown }
            continue
        }
        if ($name -ne 'git') { continue }

        $dir = $State.Cwd; $j = 1
        while ($j -lt $w.Count) {
            if ($null -eq $w[$j]) { break }
            if ($w[$j] -ceq '-C') {
                if ($j + 1 -lt $w.Count) { $dir = if ($null -eq $w[$j + 1]) { Resolve-GitOpDir $dir -Unknown } else { Resolve-GitOpDir $dir $w[$j + 1] } }
                $j += 2; continue
            }
            if ($w[$j] -ceq '-c') { $j += 2; continue }
            if ($w[$j] -match '^--(git-dir|work-tree)(=|$)') { $custom = $true; $j += $(if ($Matches[2]) { 1 } else { 2 }); continue }
            if ($w[$j].StartsWith('-')) { $j++; continue }
            break
        }
        if ($j -ge $w.Count -or $null -eq $w[$j]) { continue }
        if ($custom) { $dir = @{ Path = $null; Why = 'o comando troca o repositorio por --git-dir, --work-tree ou GIT_*' } }
        $rest = @(for ($q = $j + 1; $q -lt $w.Count; $q++) { , $w[$q] })
        switch -CaseSensitive ($w[$j]) {
            { $_ -cin 'add', 'stage' } {
                $spec = Get-AddSpec $rest
                if (-not $spec.Skip) { $spec.Dir = $dir; $State.Adds.Add($spec) }
            }
            'commit' {
                $spec = Get-CommitSpec $rest
                $State.Ops.Add(@{ Op = 'commit'; Dir = $dir; Spec = $spec; Adds = $State.Adds.ToArray() })
                $State.Adds.Clear()
            }
            'push' { $State.Ops.Add(@{ Op = 'push'; Dir = $dir; Spec = (Get-PushSpec $rest) }) }
        }
    }
}

# --- I/O (read-only): git com prazo ------------------------------------------------------------
# Orcamento do guard inteiro. O hook tem timeout de 120 s, e hook que estoura libera o comando em
# silencio: aqui o prazo vence antes e vira "ask". A variavel so consegue encurtar (testes).
$script:GuardBudgetMs = 6000
$script:EmptyTree = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
$script:DiffArgs = @('diff', '--unified=0', '--no-color', '--no-ext-diff', '--no-textconv', '--src-prefix=a/', '--dst-prefix=b/', '--submodule=short', '--ignore-submodules=dirty')

function New-GuardClock {
    $ms = $script:GuardBudgetMs; $v = 0
    if ([int]::TryParse($env:SDD_SECRET_GUARD_BUDGET_MS, [ref]$v) -and $v -ge 0 -and $v -lt $ms) { $ms = $v }
    return @{ Watch = [System.Diagnostics.Stopwatch]::StartNew(); Limit = $ms }
}

function Get-GuardRemaining {
    param($Clock)
    $left = $Clock.Limit - $Clock.Watch.ElapsedMilliseconds
    if ($left -le 0) { throw 'sdd: a varredura nao terminou no prazo do guard' }
    return [int]$left
}

function Invoke-GuardGit {
    param([string]$Dir, [string[]]$GitArgs, $Clock)
    $left = Get-GuardRemaining $Clock
    $psi = [System.Diagnostics.ProcessStartInfo]::new('git')
    # autoRefreshIndex=false + GIT_OPTIONAL_LOCKS=0: o diff nao pode regravar o index do usuario.
    foreach ($a in @('-c', 'diff.autoRefreshIndex=false', '-c', 'core.quotepath=off') + $GitArgs) { $psi.ArgumentList.Add($a) }
    $psi.WorkingDirectory = $Dir; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.Environment['GIT_OPTIONAL_LOCKS'] = '0'
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $p.StandardInput.Close()
        $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
        if (-not $out.Wait($left) -or -not $p.WaitForExit([Math]::Max(1, $Clock.Limit - $Clock.Watch.ElapsedMilliseconds))) {
            try { $p.Kill($true) } catch { Write-Verbose "git ja tinha saido: $_" }
            $null = Get-GuardRemaining @{ Watch = $Clock.Watch; Limit = 0 }
        }
        $null = $err
        return @{ Code = $p.ExitCode; Out = $out.Result }
    }
    finally { $p.Dispose() }
}

function Get-GuardDiff {
    # git diff que falha nunca vira "sem segredo".
    param([string]$Dir, [string[]]$Rest, $Clock)
    $r = Invoke-GuardGit $Dir ($script:DiffArgs + $Rest) $Clock
    if ($r.Code -ne 0) { throw "sdd: o git diff falhou em '$Dir'" }
    return $r.Out
}

function Get-WorktreeDiff {
    # Disco contra o ultimo commit. Repositorio sem commit compara com a arvore vazia.
    param([string]$Dir, [string[]]$Paths, $Clock)
    $r = Invoke-GuardGit $Dir ($script:DiffArgs + @('HEAD', '--') + $Paths) $Clock
    if ($r.Code -eq 0) { return $r.Out }
    if ((Invoke-GuardGit $Dir @('rev-parse', '--quiet', '--verify', 'HEAD') $Clock).Code -eq 0) { throw "sdd: o git diff falhou em '$Dir'" }
    return (Get-GuardDiff $Dir (@($script:EmptyTree, '--') + $Paths) $Clock)
}

function Get-PushDiff {
    param([string]$Dir, [string]$Ref, [string]$Remote, $Clock)
    $src = $Ref
    # Ref criada pelo proprio comando ainda nao existe: ela nasce do HEAD.
    if ($src -ne 'HEAD' -and (Invoke-GuardGit $Dir @('rev-parse', '--quiet', '--verify', "$src^{commit}") $Clock).Code -ne 0) { $src = 'HEAD' }
    $up = if ($src -eq 'HEAD') { '@{upstream}' } else { "$src@{upstream}" }
    $r = Invoke-GuardGit $Dir ($script:DiffArgs + @("$up...$src", '--')) $Clock
    if ($r.Code -eq 0) { return $r.Out }
    if ((Invoke-GuardGit $Dir @('rev-parse', '--quiet', '--verify', $src) $Clock).Code -ne 0) {
        if ((Invoke-GuardGit $Dir @('rev-parse', '--git-dir') $Clock).Code -ne 0) { throw "sdd: '$Dir' nao e um repositorio git" }
        return ''   # sem commit nenhum: nada a enviar alem do que o commit deste comando ja verificou
    }
    # Sem upstream: compara com o ramo padrao do remoto; sem ele, o push leva o historico inteiro.
    $base = "refs/remotes/$Remote"
    $refs = @((Invoke-GuardGit $Dir @('for-each-ref', '--format=%(refname)', "$base/HEAD", "$base/main", "$base/master") $Clock).Out -split "`n")
    foreach ($b in "$base/HEAD", "$base/main", "$base/master") {
        if ($refs -ccontains $b) {
            $r = Invoke-GuardGit $Dir ($script:DiffArgs + @("$b...$src", '--')) $Clock
            if ($r.Code -eq 0) { return $r.Out }
        }
    }
    return (Get-GuardDiff $Dir @($script:EmptyTree, $src, '--') $Clock)
}

# --- Varredura -------------------------------------------------------------------------------
function Find-SecretInText {
    # Em blocos de ~1 MB, cortados em fim de linha, para o prazo valer tambem durante a regex.
    # Num diff, o texto cru e' superconjunto das linhas adicionadas: cru limpo encerra o bloco.
    param([string]$Text, $Clock, [switch]$Diff)
    $i = 0
    while ($i -lt $Text.Length) {
        $null = Get-GuardRemaining $Clock
        $e = $Text.Length
        if ($Text.Length - $i -gt 1MB) { $e = $Text.IndexOf("`n", $i + 1MB); if ($e -lt 0) { $e = $Text.Length } else { $e++ } }
        $part = $Text.Substring($i, $e - $i); $i = $e
        $f = Find-SecretMatch -Text $part -MinConfidence 'High'
        if ($f.Count -gt 0 -and $Diff) { $f = Find-SecretMatch -Text (Get-AddedLine $part) -MinConfidence 'High' }
        if ($f.Count -gt 0) { return , $f }
    }
    return , @()
}

function Find-SecretInUntracked {
    param([string]$Dir, $Spec, $Clock)
    $a = @('ls-files', '--others', '-z') + $(if ($Spec.Ignored) { @() } else { @('--exclude-standard') }) + @('--') +
        $(if ($Spec.All) { @(':/') } else { $Spec.Paths })
    $r = Invoke-GuardGit $Dir $a $Clock
    if ($r.Code -ne 0) { throw "sdd: o git ls-files falhou em '$Dir'" }
    foreach ($rel in $r.Out.Split([char]0)) {
        if (-not $rel -or $rel.EndsWith('/')) { continue }   # 'pasta/' = repositorio aninhado
        $null = Get-GuardRemaining $Clock
        $file = [System.IO.FileInfo]::new([System.IO.Path]::Combine($Dir, $rel))
        if ($file.LinkTarget) { continue }                   # o git grava so o caminho do link
        $fs = $file.Open('Open', 'Read', 'ReadWrite,Delete')
        try {
            $head = [byte[]]::new([Math]::Min(8000, $fs.Length))
            $got = $fs.Read($head, 0, $head.Length)
            if ([Array]::IndexOf($head, [byte]0, 0, $got) -ge 0) { continue }   # binario, como no git diff
            if ($fs.Length -gt 50MB) { throw "sdd: o arquivo novo '$rel' e grande demais para o guard" }
            $fs.Position = 0
            $text = [System.IO.StreamReader]::new($fs).ReadToEnd()
        }
        finally { $fs.Dispose() }
        $f = Find-SecretInText $text $Clock
        if ($f.Count -gt 0) { return , $f }
    }
    return , @()
}

function Find-SecretInOperation {
    # Devolve os achados; lanca 'sdd: motivo' quando nao da para verificar.
    param($Op, $Clock)
    if ($Op.Op -eq 'push') {
        if ($Op.Spec.Nothing) { return , @() }
        if (-not $Op.Dir.Path) { throw "sdd: $($Op.Dir.Why)" }
        if ($Op.Spec.Why) { throw "sdd: $($Op.Spec.Why)" }
        foreach ($ref in $Op.Spec.Refs) {
            $f = Find-SecretInText (Get-PushDiff $Op.Dir.Path $ref $Op.Spec.Remote $Clock) $Clock -Diff
            if ($f.Count -gt 0) { return , $f }
        }
        return , @()
    }
    if (-not $Op.Dir.Path) { throw "sdd: $($Op.Dir.Why)" }
    $dir = $Op.Dir.Path
    # O diff da arvore inteira contra o HEAD ja cobre o que esta no index.
    $whole = $Op.Spec.All -or @($Op.Adds | Where-Object { $_.All -and $_.Dir.Path -eq $dir }).Count -gt 0
    $text = if ($whole) { Get-WorktreeDiff $dir @() $Clock } else { Get-GuardDiff $dir @('--cached', '--') $Clock }
    $f = Find-SecretInText $text $Clock -Diff
    if ($f.Count -gt 0) { return , $f }
    if ($Op.Spec.Paths.Count -gt 0 -and -not $whole) {
        $f = Find-SecretInText (Get-WorktreeDiff $dir $Op.Spec.Paths $Clock) $Clock -Diff
        if ($f.Count -gt 0) { return , $f }
    }
    foreach ($add in $Op.Adds) {
        if (-not $add.Dir.Path) { throw "sdd: $($add.Dir.Why)" }
        if (-not ($whole -and $add.Dir.Path -eq $dir)) {
            $f = Find-SecretInText (Get-WorktreeDiff $add.Dir.Path $(if ($add.All) { @() } else { $add.Paths }) $Clock) $Clock -Diff
            if ($f.Count -gt 0) { return , $f }
        }
        if ($add.Untracked) {
            $f = Find-SecretInUntracked $add.Dir.Path $add $Clock
            if ($f.Count -gt 0) { return , $f }
        }
    }
    return , @()
}

# --- PURA: achados -> texto curto para o motivo do "ask" --------------------------------------
function Format-SecretReason {
    param([string]$Context, $Findings)
    $names = @($Findings | ForEach-Object { $_.Pattern } | Select-Object -Unique)
    $list = if ($names.Count -gt 0) { ($names -join ', ') } else { '(indeterminado)' }
    return "$Context contem possivel segredo ($list). Confirmacao exigida — revise antes de prosseguir."
}

# --- Fluxo principal --------------------------------------------------------------------------
function Invoke-SecretGuard {
    # -Payload: quando o dispatcher consolidado ja leu/parseou o stdin. Ausente = le stdin
    #           (comportamento historico, preservado para quem invoca o arquivo direto).
    param([AllowNull()]$Payload)

    # 0) Forca stdout em UTF-8 sem BOM: o texto emitido tem acentuacao (pt-BR) e o console do
    #    pwsh no Windows NAO escreve UTF-8 em stdout redirecionado -- sem isto o JSON sai na
    #    codepage OEM e chega corrompido ao modelo (medido byte a byte). Molde repetido em
    #    todos os hooks que emitem texto -- auto-suficiente de proposito, sem apontar para um
    #    arquivo vizinho: ate 2026-09-01 este comentario citava o agent-graph-context.ps1, que
    #    foi REMOVIDO do scaffold, e o ponteiro teria sobrevivido ao alvo. Falha aqui NAO aborta
    #    o hook: encoding ruim e' melhor que
    #    hook desativado (num guard, o `return` viraria passthrough silencioso).
    try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }

    # 1) Payload: ja parseado (bash-guards.ps1 consolidado, le stdin UMA vez) ou stdin
    #    (invocacao direta -- adapters de harness, /guards-check e os testes chamam assim).
    #    Falha de leitura/parse -> passthrough.
    if ($null -eq $Payload) {
        try { $raw = [Console]::In.ReadToEnd() } catch { return }
        if ([string]::IsNullOrWhiteSpace($raw)) { return }
        try { $Payload = $raw | ConvertFrom-Json } catch { return }
    }

    # 2) Pre-condicoes (qualquer nao-match -> passthrough)
    # PowerShell: a tool nativa do Claude Code no Windows, mesmo `tool_input.command` (GUARDS_CEGOS_A_TOOL_POWERSHELL).
    if ((Get-PropOrNull $payload 'tool_name') -notin @('Bash', 'PowerShell')) { return }
    $command = [string](Get-PropOrNull (Get-PropOrNull $payload 'tool_input') 'command')
    if ([string]::IsNullOrWhiteSpace($command)) { return }

    # Sem a lib de deteccao nao ha como decidir -> passthrough (degradacao graciosa).
    if (-not (Get-Command Find-SecretMatch -ErrorAction SilentlyContinue)) { return }

    # 3) Leitura/exfiltracao de arquivo de segredo (independe de git) -> ask
    if (Test-IsSecretRead $command) {
        Write-Output (New-HookDecisionJson -Decision 'ask' `
                -Reason 'Comando le um arquivo de segredo (.env/chave). Confirmacao exigida.')
        return
    }

    $isCommit = Test-IsGitSubcommand $command 'commit'
    $isPush   = Test-IsGitSubcommand $command 'push'
    if (-not $isCommit -and -not $isPush) { return }   # nao é relevante -> passthrough

    # 4) Daqui é relevante: erro = ask (fail-safe assimetrico)
    $motivos = [System.Collections.Generic.List[string]]::new()
    try {
        $clock = New-GuardClock
        $dialeto = if ((Get-PropOrNull $payload 'tool_name') -eq 'PowerShell') { 'PowerShell' } else { 'Bash' }
        $base = [string](Get-PropOrNull $payload 'cwd')
        if (-not $base -or -not [System.IO.Directory]::Exists($base)) { $base = [System.IO.Directory]::GetCurrentDirectory() }
        $ops = Get-GitOperation $command $dialeto $base   # sem @(): a funcao ja devolve o array inteiro
        foreach ($op in $ops) {
            $nome = "O $($op.Op)"
            try {
                $findings = Find-SecretInOperation $op $clock
                if ($findings.Count -gt 0) { $motivos.Insert(0, (Format-SecretReason $nome $findings)); break }
            }
            catch {
                $e = $_.Exception.Message
                $porque = if ($e.StartsWith('sdd: ')) { $e.Substring(5) } else { 'erro inesperado no guard' }
                $motivos.Add("Nao foi possivel verificar segredos no $($op.Op): $porque. Confirmacao exigida.")
            }
        }
        # O texto cita git commit/push, mas nenhum comando reconhecido o executa (ex.: dentro de aspas,
        # ssh, script inline). Sem saber se roda, vale a varredura da pasta da sessao; erro aqui cala.
        foreach ($sub in 'commit', 'push') {
            $citado = if ($sub -eq 'commit') { $isCommit } else { $isPush }
            if (-not $citado -or @($ops | Where-Object { $_.Op -eq $sub }).Count -gt 0) { continue }
            try {
                $texto = if ($sub -eq 'commit') { Get-GuardDiff $base @('--cached', '--') $clock } else { Get-PushDiff $base 'HEAD' 'origin' $clock }
                $findings = Find-SecretInText $texto $clock -Diff
                if ($findings.Count -gt 0) { $motivos.Add((Format-SecretReason "O $sub" $findings)) }
            }
            catch { Write-Verbose "mencao a git $sub fora de um repositorio: $_" }
        }
    }
    catch { $motivos.Add('Nao foi possivel verificar segredos no diff. Confirmacao exigida.') }
    # bypassPermissions/auto: so segredo ACHADO interrompe; duvida (pasta nao resolvida, prazo) passa.
    # O pre-commit segue barrando (GUARD_IGNORA_O_MODO).
    if ((Get-PropOrNull $payload 'permission_mode') -in 'bypassPermissions', 'auto') {
        $motivos = @($motivos | Where-Object { -not $_.StartsWith('Nao foi possivel verificar') })
    }
    if ($motivos.Count -gt 0) {
        Write-Output (New-HookDecisionJson -Decision 'ask' -Reason (@($motivos | Select-Object -Unique) -join ' '))
    }
    # relevante mas sem segredo detectado -> passthrough (nao atrapalha)
}

# --- Guard: roda o fluxo so quando NAO dot-sourced (Pester faz `. secret-guard.ps1`) -----------
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-SecretGuard
}
