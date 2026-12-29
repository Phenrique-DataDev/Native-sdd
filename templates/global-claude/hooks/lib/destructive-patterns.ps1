<#
.SYNOPSIS
    Fonte ÚNICA dos detectores de comando destrutivo (lib compartilhada).

.DESCRIPTION
    Funções PURAS, dot-sourceáveis e testáveis. É a fonte de verdade consumida pelo
    hook `destructive-guard.ps1` (PreToolUse, modo "ask"). Espelhada em
    `lib/destructive-patterns.sh` (paridade travada por tools/tests/destructive-guard.Tests.ps1).

    NÃO tem efeitos colaterais ao carregar (só define funções). Sem prompts, sem I/O, sem git/rede,
    sem ler env: o contexto (cwd, temp, home, TEMP/TMP/TMPDIR) chega por PARÂMETRO do hook.
    Sem contexto, nenhuma raiz é segura e todo absoluto pede confirmação.

    Filosofia: a postura é **ask** (educar, não barrar) — o `deny` inviolável vive na managed
    policy (C3). A decisão é por **tokenização** (não roda o shell): o lado seguro, na dúvida, é
    **pass** (silêncio) — FN exótico é aceitável (≤ ao estado atual sob `auto`). Duas exceções
    deliberadas: o absoluto no formato Windows (`C:/…`) é absoluto como o POSIX (era FN medido), e
    a variável só se resolve pelo que o PRÓPRIO comando atribui — na dúvida sobre ela, `ask`.

    Compatível com PowerShell 7+.
#>

Set-StrictMode -Version Latest

# --- PURA: divide o comando em segmentos por separadores de shell ------------------------------
function Split-CommandSegment {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return @() }
    return [regex]::Split($Command, '&&|\|\||;|\r?\n|\|')
}

# O que pode vir depois do `)` que fecha um subshell: nada, `&` ou redirecionamento.
$script:GuardReFecho = '\)(?=(?:\s*(?:&|[0-9&]?[<>]+[&|]?\s*[^\s()<>&|]+))*\s*$)'

# --- PURA: há `(rm`, `$(rm`, `` `rm ``, `\rm` ou `/bin/rm` no texto? -------------------------------
# Recebe o texto SEM aspas: a linha `(rm -rf /x)` dentro de uma mensagem de commit não é comando.
$script:GuardNomes = '(?:rm|chmod|git|cat|bat|less|more|head|tail|strings|nl|gc|type|get-content)'
function Test-HasAltCommandForm {
    param([string]$View)
    $cam = '/(?:[^\s"'';&|()`]*/)?'
    return ($View -match ('(?:^|[\s;&|(`])(?:\$?\(|`|\\|' + $cam + ')(?:\\|' + $cam + ')?' + $script:GuardNomes + '(?:\s|$)'))
}

# --- PURA: o segmento com o nome do comando na forma que os detectores conhecem -------------------
# -Alt (Test-HasAltCommandForm): na posição de comando, tira `(`/`$(`/crase, a `\` de escape de alias e o
# caminho absoluto. Sempre: `RM`/`GIT` viram minúscula (no APFS executam; parte dos detectores daqui
# diferencia caixa) e sai o `)` que sobra no fim (`(cd x && git clean -fd)` perdia o `-fd)`),
# mesmo com redirecionamento depois dele: `(cd x && git restore .) 2>&1`.
function ConvertTo-GuardSegment {
    param([string]$Segment, [switch]$Alt)
    $s = $Segment
    $crase = $false
    if ($Alt) {
        $ini = $true; $wrap = $false; $flag = $false; $abriu = $false
        $i = 0; $pre = [System.Text.StringBuilder]::new()
        while ($i -lt $s.Length) {
            while ($i -lt $s.Length -and [char]::IsWhiteSpace($s[$i])) { [void]$pre.Append($s[$i]); $i++ }
            if ($i -ge $s.Length) { break }
            if ($ini) {
                if ($s[$i] -eq '$' -and $i + 1 -lt $s.Length -and $s[$i + 1] -eq '(') { $i += 2; [void]$pre.Append(' '); $abriu = $true; continue }
                if ($s[$i] -eq '(') { $i++; [void]$pre.Append(' '); $abriu = $true; continue }
                if ($s[$i] -eq '`') { $i++; [void]$pre.Append(' '); $abriu = $true; $crase = $true; continue }
            }
            $f = $i
            while ($f -lt $s.Length -and -not [char]::IsWhiteSpace($s[$f])) { $f++ }
            $tok = $s.Substring($i, $f - $i)
            $nome = if ($tok.StartsWith('\')) { $tok.Substring(1) } else { $tok }
            if ($nome.StartsWith('/') -and $nome -notmatch '["'']') { $nome = $nome.Substring($nome.LastIndexOf('/') + 1) }
            # Nome puro depois de flag é valor (`sudo -u git /bin/rm …`); senão, é o comando.
            if ($nome -match ('^' + $script:GuardNomes + '$') -and ($nome -cne $tok -or -not $flag)) {
                if ($nome -cne $tok -or $abriu) { $s = $pre.ToString() + $nome + $s.Substring($f) }
                break
            }
            $proximaFlag = $false
            if (-not ($ini -and $tok -match '^[A-Za-z_][A-Za-z0-9_]*=') -and
                $tok -cnotin 'then', 'do', 'else', 'elif', 'if', 'while', 'until', '!', '{') {
                if ($tok -cin 'sudo', 'doas', 'env', 'command', 'builtin', 'exec', 'nohup', 'time', 'nice', 'ionice', 'timeout', 'stdbuf', 'xargs' -or $tok -cmatch '^/.*/(?:sudo|env|xargs)$') { $wrap = $true }
                elseif ($tok.StartsWith('-')) { if (-not $wrap) { break }; $proximaFlag = $true }
                elseif ($tok -match '^[0-9]') { if (-not $wrap) { break } }
                elseif (-not $flag) { break }        # outro comando encerra
                else { $ini = $false }               # valor da flag anterior
            }
            $flag = $proximaFlag
            [void]$pre.Append($tok); $i = $f
        }
    }
    foreach ($n in 'rm', 'git', 'chmod') { $s = [regex]::Replace($s, "(?i)(?<!\S)$n(?!\S)", $n) }
    if ($s.Contains(')') -or $s.Contains('`')) {
        $s = $s.TrimEnd()
        if ($crase -and $s.EndsWith('`')) { $s = $s.Substring(0, $s.Length - 1) }
        $sobra = $s.Split(')').Count - $s.Split('(').Count
        while ($sobra-- -gt 0 -and $s -match $script:GuardReFecho) {
            $p = $s.LastIndexOf(')'); $s = ($s.Substring(0, $p).TrimEnd() + ' ' + $s.Substring($p + 1)).TrimEnd()
        }
    }
    return $s
}

# --- PURA: os comandos que um shell filho executa (`bash -c "…"`, `eval "…"`) ---------------------
# Devolve a lista ou $null. Lê da esquerda para a direita e consome string citada, `\x` e
# comentário, para não achar `bash -c` dentro de mensagem de commit; corpo de heredoc que é dado sai
# antes. Só o secret-guard usa: a decisão destrutiva precisa do `cd` e das variáveis de antes (Get-GuardShellCBody).
function Get-GuardInnerCommand {
    param([string]$Command)
    # `\` + quebra de linha separa palavra como um espaço (`bash -c \`), e não consome o `bash` que vem depois.
    $esp = '(?:\s|\\\n)+'
    $shell = '[\s;&|(`](?:(?:[^\s"'']*/)?(?:ba|z|k|da)?sh(?:' + $esp + '(?:-[A-Za-z]*o\s+[a-z]+|-[^\s"'']+))*' + $esp + '-[A-Za-z]*c[A-Za-z]*|eval)' + $esp + '\$?'
    $t = "`n$Command"
    if ($t -cnotmatch ($shell + '["'']')) { return $null }
    $t = Remove-GuardHeredocBody $t
    $inner = [System.Collections.Generic.List[string]]::new()
    $rx = '(?<sh>' + $shell + ')?(?<q>"(?:[^"\\]|\\.)*"|''[^'']*'')|\\[^\n]|[\s;&|(]#[^\n]*'
    foreach ($m in [regex]::Matches($t, $rx, 'Singleline')) {
        if (-not $m.Groups['sh'].Success) { continue }
        $q = $m.Groups['q'].Value
        $c = $q.Substring(1, $q.Length - 2)
        if ($q[0] -eq '"') { $c = [regex]::Replace($c, '\\(["$`\\])', '$1') }
        $inner.Add($c)
    }
    if ($inner.Count -eq 0) { return $null }
    return , $inner
}

# --- PURA: o comando e os internos dele, até 3 níveis (o secret-guard olha cada um) ---------------
function Get-GuardCommandList {
    param([string]$Command)
    $lista = [System.Collections.Generic.List[string]]::new()
    $lista.Add($Command)
    $ini = 0
    foreach ($nivel in 1..3) {
        $fim = $lista.Count
        for (; $ini -lt $fim; $ini++) {
            $g = Get-GuardInnerCommand $lista[$ini]
            if ($g) { $lista.AddRange($g) }
        }
        if ($lista.Count -eq $fim) { break }
    }
    return , $lista.ToArray()
}

# --- PURA: o segmento é um `rm` recursivo E force? (flags normalizadas, ordem livre) -----------
function Test-IsDestructiveRm {
    param([string]$Segment)
    if ([string]::IsNullOrWhiteSpace($Segment)) { return $false }
    if ($Segment -notmatch '(?:^|\s)(?:sudo\s+)?rm(?:\s|$)') { return $false }
    $hasRec = $false; $hasForce = $false
    foreach ($tok in ($Segment -split '\s+')) {
        if ($tok -eq '--recursive') { $hasRec = $true; continue }
        if ($tok -eq '--force') { $hasForce = $true; continue }
        if ($tok -match '^-[A-Za-z]+["''`)]*$') {   # cluster curto: -rf, -fr, -r… (`-rf"` = fim do texto de um shell)
            $cluster = $tok.Substring(1)
            if ($cluster -match '[rR]') { $hasRec = $true }
            if ($cluster -match 'f') { $hasForce = $true }
        }
    }
    return ($hasRec -and $hasForce)
}

# --- PURA: alvos (tokens não-flag) de um segmento `rm` -----------------------------------------
function Get-RmTarget {
    param([string]$Segment)
    $targets = @()
    $seen = $false; $skip = $false
    foreach ($tok in ($Segment -split '\s+')) {
        if ($tok -eq '') { continue }
        if (-not $seen) {
            if ($tok -eq 'rm') { $seen = $true }
            continue
        }
        if ($skip) { $skip = $false; continue }
        if ($tok.StartsWith('-')) { continue }   # flag
        if (Test-IsGuardRedirect $tok) { $skip = ($tok -match '^(?:[0-9]*[<>]{1,2}|&>{1,2})$'); continue }
        $targets += $tok
    }
    return , $targets
}

# --- PURA: o token é redireção (`>`, `2>`, `>/dev/null`, `&>x`)? Não é alvo ---------------------
# O operador solto (`>`, `2>`) leva junto o token seguinte, que é o arquivo da redireção.
function Test-IsGuardRedirect {
    param([string]$Token)
    return ($Token -match '^(?:[0-9]*[<>]|&>)')
}

# --- PURA: normaliza um caminho para comparação ------------------------------------------------
# A MESMA pasta chega em três formas: `C:\Users\x\Temp` (pwsh, payload), `/c/Users/x/Temp` (Git Bash)
# e `C:/Users/x/Temp`. Aspas saem todas: é a concatenação do shell (`"$S"/x` == `$S/x`). NÃO resolve `..`
# (quem chama já tratou `..` como arriscado antes).
function ConvertTo-GuardPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    $p = $Path.Trim().Replace('"', '').Replace("'", '').Replace('\', '/')
    # Sem MatchEvaluator (scriptblock): a 1ª chamada dele custa caro num hook que sobe a cada Bash.
    if ($p -match '^/([A-Za-z])(/|$)') { $p = $Matches[1].ToUpperInvariant() + ':' + $p.Substring(2) }
    if ($p -cmatch '^[a-z]:') { $p = $p.Substring(0, 1).ToUpperInvariant() + $p.Substring(1) }
    while ($p.Contains('//')) { $p = $p.Replace('//', '/') }
    if ($p -match '^[A-Z]:$') { $p += '/' }
    if ($p.Length -gt 1 -and $p.EndsWith('/') -and $p -notmatch '^[A-Z]:/$') { $p = $p.TrimEnd('/') }
    return $p
}

# --- PURA: chave de comparação (Windows compara sem caixa; POSIX, com) --------------------------
# O APFS do macOS também não diferencia: `/USERS/x` é a home. A plataforma chega por -IgnoreCase de
# Get-DestructiveDecision, que preenche a variável (o GUARD_SEM_CAIXA do .sh).
$script:GuardIgnoreCase = $false
function Get-GuardPathKey {
    param([string]$Path)
    if ($script:GuardIgnoreCase -or $Path -match '^[A-Za-z]:') { return $Path.ToLowerInvariant() }
    return $Path
}

# --- PURA: raízes seguras = cwd e temp, menos as que apagariam demais (D8) ----------------------
# Descarta `/`, raiz de drive, a home e qualquer ANCESTRAL da home (`cwd=C:/Users` não pode
# liberar `C:/Users/<outro>`), e raiz com `..`. Sem HomeDir, só os dois primeiros descartes.
function Get-SafeRoot {
    param([string]$Cwd, [string[]]$TempDir, [string]$HomeDir)
    $homeKey = if ($HomeDir) { Get-GuardPathKey (ConvertTo-GuardPath $HomeDir) } else { '' }
    $roots = @()
    foreach ($c in @(@($Cwd) + @($TempDir))) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        $r = ConvertTo-GuardPath $c
        if (-not ($r.StartsWith('/') -or $r -match '^[A-Z]:/')) { continue }   # só absoluto
        if ($r -eq '/' -or $r -match '^[A-Z]:/$') { continue }
        if ($r -match '(^|/)\.\.(/|$)') { continue }
        $k = Get-GuardPathKey $r
        if ($homeKey -and ($k -eq $homeKey -or $homeKey.StartsWith("$k/"))) { continue }
        $roots += $r
    }
    return , $roots
}

# --- PURA: o caminho (normalizado) é descendente ESTRITO de alguma raiz? (nunca a raiz) ---------
function Test-IsUnderSafeRoot {
    param([string]$Path, [string[]]$SafeRoots)
    if ([string]::IsNullOrEmpty($Path) -or -not $SafeRoots) { return $false }
    $k = Get-GuardPathKey $Path
    foreach ($r in $SafeRoots) {
        if ([string]::IsNullOrEmpty($r)) { continue }
        if ($k.StartsWith((Get-GuardPathKey $r) + '/')) { return $true }
    }
    return $false
}

# --- PURA: a var não resolvida vem DEPOIS de um prefixo seguro? — DESTRUCTIVE_GUARD_AFROUXA ------
# `$SP/ab08/$arm` (var de loop): o que vem antes do 1º `$`, até a última `/`, já é um diretório
# ESTRITAMENTE dentro de cwd/TEMP, então o pior caso (var vazia) apaga esse diretório, não a raiz.
# Pede de novo se: a var abre o caminho (`$X/…`), o prefixo É a raiz (`$TEMP/$x`, `./$x`), há `..`
# ou `~` em qualquer ponto, ou glob no prefixo. Relativo exige ao menos um componente (`build/$x`).
function Test-IsSafeVarSuffix {
    param([string]$Token, [string[]]$SafeRoots = @())
    $u = $Token.Trim().Replace('"', '').Replace("'", '').Replace('\', '/')
    $i = $u.IndexOf('$')
    if ($i -le 0) { return $false }
    if ($u.Contains('..') -or $u.Contains('~')) { return $false }
    $pre = $u.Substring(0, $i)
    $slash = $pre.LastIndexOf('/')
    if ($slash -le 0) { return $false }
    $dir = $pre.Substring(0, $slash)
    if ($dir -match '[*?\[]') { return $false }
    if ($dir.StartsWith('/') -or $dir -match '^[A-Za-z]:') {
        return (Test-IsUnderSafeRoot (ConvertTo-GuardPath $dir) $SafeRoots)
    }
    return ($dir -notin @('.', './') -and -not $dir.StartsWith('*'))
}

# --- PURA: nome da variável quando o token é UMA variável pura (`$X`, `"$X"`, `${X}`) -----------------
# Devolve $null para o que não é pura ou aponta para um diretório
# conhecido (`$HOME`, `$PWD`, `$USERPROFILE`, `$TEMP`, `$XDG_*`, `*_HOME`): essas continuam `ask`.
function Get-PureVarName {
    param([string]$Token)
    $t = $Token.Trim().Replace('"', '').Replace("'", '')
    $n = $null
    if ($t -match '^\$\{([A-Za-z_][A-Za-z0-9_]*)\}$') { $n = $Matches[1] }
    elseif ($t -match '^\$([A-Za-z_][A-Za-z0-9_]*)$') { $n = $Matches[1] }
    if (-not $n) { return $null }
    # Nomes que o AMBIENTE costuma preencher com um diretório real: o "vazio" não vale para eles.
    if ($n -match '^(?:HOME|PWD|OLDPWD|PATH|ROOT|SYSTEMROOT|SYSTEMDRIVE|WINDIR|PROGRAMFILES|PROGRAMDATA|PROGRAMW6432|APPDATA|LOCALAPPDATA|USERPROFILE|HOMEDRIVE|HOMEPATH|ONEDRIVE\w*|PUBLIC|ALLUSERSPROFILE|COMMONPROGRAM\w*|TEMP|TMP|TMPDIR|XDG_\w*|CLAUDE_PROJECT_DIR|GITHUB_WORKSPACE|GOPATH|VIRTUAL_ENV|SHELL|\w*_(?:HOME|ROOT))$') { return $null }
    return $n
}

# --- PURA: o comando (re)define o nome por QUALQUER caminho? (atribuição, laço, read, declare…) -----
# Variável pura que o comando NUNCA define vem de fora (env/argumento/função) e, vazia, vira
# `rm -rf ""` (erro, nada some). Definida aqui e ainda não resolvida (`S=$(x)`, laço) pode ser `/`:
# segue `ask`. `$Poisoned` com `*` (eval/source/aspa que atravessa linha) = não dá para afirmar nada.
function Test-GuardNameDefined {
    param([string]$Text, [string]$Name, $Poisoned)
    if ($Poisoned -and $Poisoned.Contains('*')) { return $true }
    if ($Poisoned -and $Poisoned.Contains($Name)) { return $true }
    $n = [regex]::Escape($Name)
    if ($Text -match "(?<![\w$-])$n\+?=") { return $true }
    if ($Text -match "(?<![\w$-])$n\[") { return $true }                       # X[0]=/
    if ($Text -match "\bprintf\s+-v\s*['""]?$n\b") { return $true }                 # printf -v X /
    if ($Text -match "\b(?:for|select)\s+$n\b") { return $true }
    if ($Text -match "\b(?:read|mapfile|readarray|getopts|declare|local|typeset|readonly|export|unset)\b[^;&|\n]*\b$n\b") { return $true }
    return $false
}

# --- PURA: o alvo é "arriscado"? (absoluto fora das raízes / home / var / glob amplo / sobe) ----
# O token chega JÁ expandido (Expand-GuardVariable). O que sobrou de `$` não se resolveu -> ask.
# Sem SafeRoots, todo absoluto é arriscado — POSIX e drive Windows (GUARD_RM_CEGO_A_CAMINHO_WINDOWS).
function Test-IsRiskyTarget {
    param([string]$Token, [string[]]$SafeRoots = @())
    if ([string]::IsNullOrWhiteSpace($Token)) { return $false }
    $t = $Token.Trim().Replace('"', '').Replace("'", '')
    if ($t -eq '') { return $false }
    if ($t -match '\$') { return (-not (Test-IsSafeVarSuffix $t $SafeRoots)) }   # var não resolvida
    if ($t.StartsWith('~')) { return $true }      # home (~ , ~/x)
    $u = $t.Replace('\', '/')
    if ($u -eq '..' -or $u.StartsWith('../')) { return $true }   # sobe da cwd — J6
    if ($u -match '/\.\.(/|$)') { return $true }  # /../ ou /.. no fim — ANTES da raiz (D10)
    if ($t.StartsWith('*')) { return $true }      # glob amplo (* , */ , *.bak)
    if ($t -eq '.*') { return $true }             # glob .*
    if ($u.StartsWith('/') -or $u -match '^[A-Za-z]:') {        # absoluto: POSIX ou drive
        $n = ConvertTo-GuardPath $t
        if ($n -match '[*?\[]') { return $true }  # glob no absoluto nunca passa (AT-011)
        return (-not (Test-IsUnderSafeRoot $n $SafeRoots))
    }
    return $false                                 # relativo-sob-cwd: ./build, build, node_modules, dist
}

# --- PURA: o segmento é UMA atribuição limpa (`NOME=valor` / `export NOME=valor`)? (D4) ---------
# Devolve @{ Name; Raw } ou $null. Valor sem aspas com espaço NÃO é atribuição limpa: é prefixo de
# comando (`S=x rm -rf "$S"`), em que o bash expande `$S` ANTES de atribuir — não pode resolver.
# Exceção: `$(mktemp -d …)`, que tem espaço e é inteiro.
function Get-LiteralAssignment {
    param([string]$Segment)
    if ($Segment -cnotmatch '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*?)\s*$') { return $null }
    $name = $Matches[1]; $raw = $Matches[2]
    $quoted = ($raw -match '^"[^"]*"$') -or ($raw -match "^'[^']*'$")
    if (-not $quoted -and $raw -match '\s' -and -not (Test-IsMktempTemp $raw)) { return $null }
    if (-not $quoted -and $raw -match '["'']') { return $null }   # aspa desbalanceada: não confia
    return @{ Name = $name; Raw = $raw }
}

# --- PURA: `$(mktemp -d)` / `$(mktemp -d -t NOME)` exatos (sem -p/--tmpdir) — D6 ---------------
function Test-IsMktempTemp {
    param([string]$Raw)
    $v = $Raw.Trim()
    if ($v -match '^"(.*)"$') { $v = $Matches[1] }
    return ($v -cmatch '^\$\(mktemp -d(?: -t [A-Za-z0-9._-]+)?\)$')
}

# --- PURA: marca o corpo de heredoc (`<<TAG` … `TAG`) com o prefixo `#HD ` ----------------------
# Corpo de heredoc é DADO: um `S=/` ali não atribui nada no shell que roda o `rm`. Com o prefixo, a
# linha deixa de ser atribuição limpa (Get-LiteralAssignment exige `^NOME=`) e passa a ENVENENAR o
# nome — mas um `rm -rf` dentro dela continua sendo visto (`bash <<EOF` executa o corpo).
function ConvertTo-GuardAnalysisText {
    param([string]$Command)
    if ([string]::IsNullOrEmpty($Command) -or -not $Command.Contains('<<')) { return $Command }
    $out = [System.Collections.Generic.List[string]]::new()
    $tag = $null
    foreach ($line in ($Command -split '\r?\n')) {
        if ($null -ne $tag) {
            $out.Add("#HD $line")
            if ($line.Trim() -ceq $tag) { $tag = $null }
            continue
        }
        $out.Add($line)
        $m = [regex]::Match($line, '(?<!<)<<-?\s*([''"]?)([A-Za-z_][A-Za-z0-9_]*)\1')
        if ($m.Success) { $tag = $m.Groups[2].Value }
    }
    return ($out -join "`n")
}

# --- PURA: nomes que o comando (re)define por um caminho que o guard NÃO acompanha --------------
# Laço, `read`, `unset`, `declare`, `${X:=}`, atribuição dentro de `if`/`do`/função/heredoc… Um
# nome desses não é resolvido (fica `$` -> ask). Devolve '*' quando nada pode ser resolvido:
# `eval`, `source`/`.`, ou aspas que atravessam linha fora de heredoc (o split por linha mentiria).
# Conservador de propósito: errar aqui só custa um `ask` a mais. Recebe o texto JÁ marcado por
# ConvertTo-GuardAnalysisText.
function Get-GuardPoisonedName {
    param([string]$Command)
    $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ([string]::IsNullOrEmpty($Command)) { return , $set }
    if ($Command -match '(?:^|[\s;&|(])(?:eval|source)\s' -or $Command -match '(?:^|[;&|(\n])\s*\.\s+\S') {
        [void]$set.Add('*'); return , $set
    }
    $inS = $false; $inD = $false
    foreach ($line in ($Command -split '\n')) {
        if ($line.StartsWith('#HD ')) { continue }        # corpo de heredoc: aspas ali são texto
        # `\"` / `\'` / `\\` fora de aspas simples: o próximo caractere é LITERAL, não abre/fecha aspa
        # (GUARD_MENOS_PEDIDOS: `echo "{\"a\":1}"` desbalanceava e envenenava TODAS as variáveis do comando).
        $esc = $false
        foreach ($ch in ($line + "`n").ToCharArray()) {
            if ($esc) { $esc = $false; continue }
            if ($ch -eq '\' -and -not $inS) { $esc = $true; continue }
            if ($ch -eq "'" -and -not $inD) { $inS = -not $inS; continue }
            if ($ch -eq '"' -and -not $inS) { $inD = -not $inD; continue }
            if ($ch -eq "`n" -and ($inS -or $inD)) { [void]$set.Add('*'); return , $set }
        }
    }
    foreach ($m in [regex]::Matches($Command, '\$\{([A-Za-z_][A-Za-z0-9_]*):?[=]')) { [void]$set.Add($m.Groups[1].Value) }
    foreach ($seg in (Split-CommandSegment $Command)) {
        if (Get-LiteralAssignment $seg) { continue }
        foreach ($m in [regex]::Matches($seg, '(?<![\w$])([A-Za-z_][A-Za-z0-9_]*)\+?=')) { [void]$set.Add($m.Groups[1].Value) }
        foreach ($m in [regex]::Matches($seg, '\b(?:for|select)\s+([A-Za-z_][A-Za-z0-9_]*)')) { [void]$set.Add($m.Groups[1].Value) }
        foreach ($m in [regex]::Matches($seg, '\b(?:read|mapfile|readarray|getopts|declare|local|typeset|readonly|export|unset)\b([^;&|]*)')) {
            foreach ($w in [regex]::Matches($m.Groups[1].Value, '\b[A-Za-z_][A-Za-z0-9_]*\b')) { [void]$set.Add($w.Value) }
        }
    }
    return , $set
}

# --- PURA: troca `$X`/`${X}` pelo valor conhecido (D3/D5) ---------------------------------------
# $Vars: nome -> valor literal, ou $null (conhecido como NÃO resolvível). $EnvVars: TEMP/TMP/TMPDIR
# do env do HOOK, só quando o nome não foi atribuído no comando e não está envenenado.
function Expand-GuardVariable {
    param([string]$Text, $Vars, $EnvVars, $Poisoned)
    if ([string]::IsNullOrEmpty($Text) -or $Text -notmatch '\$') { return $Text }
    if ($Poisoned -and $Poisoned.Contains('*')) { return $Text }
    # PID/aleatório (`np-$$`, `x-$RANDOM`) só acrescentam dígitos ao nome: não mudam ONDE o caminho
    # cai (DESTRUCTIVE_GUARD_AFROUXA). Sem isto o `$` restante tornava todo o alvo "não resolvido".
    $Text = $Text.Replace('$$', '0').Replace('${RANDOM}', '0').Replace('${BASHPID}', '0').Replace('${PPID}', '0')
    $Text = [regex]::Replace($Text, '\$(?:RANDOM|BASHPID|PPID)(?![A-Za-z0-9_])', '0')
    if ($Text -notmatch '\$') { return $Text }
    # `${X:?}` e' `${X}` que nunca chega vazio.
    $Text = [regex]::Replace($Text, '\$\{([A-Za-z_][A-Za-z0-9_]*):\?[^}]*\}', '$${$1}')
    return [regex]::Replace($Text, '\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)', {
            param($m)
            $n = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
            if ($Poisoned -and $Poisoned.Contains($n)) { return $m.Value }
            if ($Vars -and $Vars.ContainsKey($n)) {
                if ($null -eq $Vars[$n]) { return $m.Value }
                return [string]$Vars[$n]
            }
            if ($EnvVars -and $EnvVars.ContainsKey($n) -and $EnvVars[$n]) { return [string]$EnvVars[$n] }
            return $m.Value
        })
}

# --- PURA: o pathspec é AMPLO (`.`, `..`, glob, diretório, `:/`)? — GUARD_MENOS_PEDIDOS -----------
# `git checkout -- graph-data.js` descarta UM arquivo que o comando nomeia (o mesmo efeito de um Edit,
# que não pede); `git checkout -- .` / `restore src/` / `restore *.py` descartam o que o comando
# não enumera, e esses seguem pedindo. Diretório sem barra final (`src`) passa: tokenização não vê o disco.
function Test-IsBroadPathspec {
    param([string]$Token)
    $t = $Token.Trim().Replace('"', '').Replace("'", '')
    if ($t -like '--pathspec-from-file*') { return $true }   # a lista vem de um arquivo: não dá para enumerar
    if ($t -eq '' -or $t.StartsWith('-')) { return $false }
    if ($t -in @('.', '..')) { return $true }
    if ($t -match '[$`{]') { return $true }                  # `$(pwd)`, `$DIR`, `{a,b}`: o que sai não é enumerável
    if ($t.StartsWith('~') -or $t.StartsWith('/') -or $t -match '^[A-Za-z]:') { return $true }   # absoluto: pode ser a raiz do repositório
    if ($t -match '[*?\[]') { return $true }
    if ($t.EndsWith('/') -or $t.EndsWith('\')) { return $true }
    if ($t.StartsWith(':')) { return $true }        # pathspec mágico (`:/`, `:(glob)…`)
    return $false
}

# --- PURA: o segmento é um `git` que apaga trabalho não-commitado (working-tree/stash)? — J6 -----
# Tabela por-subcomando (DESIGN D-001): só `ask` p/ o que destrói o não-commitado; rotina/branch passa.
function Test-IsDestructiveGit {
    # -TemInterno: o `-fd"` que fecha a string de um `bash -c` já foi decidido na pasta certa, e aqui não conta.
    param([string]$Segment, [switch]$TemInterno)
    if ([string]::IsNullOrWhiteSpace($Segment)) { return $false }
    if ($Segment -notmatch '(?:^|\s)(?:sudo\s+)?git(?:\s|$)') { return $false }
    $tokens = @($Segment -split '\s+' | Where-Object { $_ -ne '' })

    $stage = 0          # 0 = antes de `git`; 1 = achou git (procura subcomando); 2 = coletando pós-sub
    $skipVal = $false   # opção global com valor separado (`-C dir`): o valor não é o subcomando
    $sub = $null
    $hasForce = $false; $hasDry = $false; $hasStaged = $false; $hasWorktree = $false
    $hasDDash = $false; $hasDot = $false; $hasBroad = $false; $stashFirst = $null
    foreach ($tok in $tokens) {
        switch ($stage) {
            0 { if ($tok -eq 'git') { $stage = 1 } }
            1 {
                # `git -C X clean -fdx` não era visto: o X virava o "subcomando".
                if ($skipVal) { $skipVal = $false; continue }
                if ($tok -cin @('-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env')) { $skipVal = $true; continue }
                if (-not $tok.StartsWith('-')) { $sub = $tok; $stage = 2 }   # flags globais ignoradas
            }
            2 {
                switch -regex -CaseSensitive ($tok) {   # `-s` (--source) descarta; `-S` (--staged) não
                    '^--force$'    { $hasForce = $true }
                    '^--dry-run$'  { $hasDry = $true }
                    '^(?:--staged|-S)$'   { $hasStaged = $true }
                    '^(?:--worktree|-W)$' { $hasWorktree = $true }
                    '^--$'         { $hasDDash = $true }
                    '^\.$'         { $hasDot = $true }
                    '^-[A-Za-z]+["''`)]*$' {               # cluster curto: -fdx, -n… (`-fd"` em `ssh h "cd x && git clean -fd"`)
                        if ($TemInterno -and $tok -match '["'']$') { break }
                        $c = $tok.Substring(1)
                        if ($c -match 'f') { $hasForce = $true }
                        if ($c -match 'n') { $hasDry = $true }
                    }
                }
                if (Test-IsBroadPathspec $tok) { $hasBroad = $true }
                if ($null -eq $stashFirst -and -not $tok.StartsWith('-')) { $stashFirst = $tok }
            }
        }
    }
    if (-not $sub) { return $false }
    if ($Segment -match '(?:^|\s)xargs\s') { $hasBroad = $true }   # `git ls-files -m | xargs git checkout --`
    switch ($sub) {
        'clean'    { return ($hasForce -and -not $hasDry) }          # apaga untracked; -n/--dry-run não
        # sem --staged = descarta working tree; só pede quando o pathspec é AMPLO (arquivo nomeado passa)
        'restore'  { return (((-not $hasStaged) -or $hasWorktree) -and $hasBroad) }
        'checkout' { return (($hasDDash -or $hasDot) -and $hasBroad) }   # checkout de paths (--/.) descarta
        'stash'    { return ($stashFirst -eq 'drop' -or $stashFirst -eq 'clear') }
        default    { return $false }                                 # status/diff/log/pull/add/commit…
    }
}

# --- PURA: alvo de `git worktree remove` com --force ($null = não é isso; '' = alvo ilegível) -----
# Sem --force o próprio git recusa worktree com mudança; com ele, o não-commitado some.
function Get-ForcedWorktreeTarget {
    param([string]$Segment)
    if ($Segment -notmatch '(?:^|\s)git(?:\s+(?:-[Cc]|--git-dir|--work-tree|--namespace|--config-env)\s+\S+|\s+-\S+)*\s+worktree\s+remove\s+(.+)$') { return $null }
    $force = $false; $alvo = ''
    foreach ($tok in ($Matches[1].Trim() -split '\s+')) {
        if ($tok -cmatch '^(?:--force|-f+)$') { $force = $true }
        elseif ($alvo -eq '' -and -not $tok.StartsWith('-')) { $alvo = $tok.TrimEnd(')') }
    }
    if (-not $force) { return $null }
    if ($alvo -match '^(["''])(.*)\1$') { $alvo = $Matches[2] }
    if ($alvo -match '["''$`~*?{]') { return '' }      # aspas partidas (espaço no caminho), variável, glob
    return $alvo
}

# --- I/O (só leitura): o worktree está limpo? Dúvida (não existe, git falhou) = $false ------------
function Test-WorktreeIsClean {
    param([string]$Base, [string]$Target)
    if (-not $Target) { return $false }
    $t = $Target.Replace('\', '/')
    if ($t.StartsWith('/') -or $t -match '^[A-Za-z]:') { $t = ConvertTo-GuardPath $t }
    elseif ($Base) { $t = $Base.TrimEnd('/') + '/' + $t }
    else { return $false }
    try {
        # Prefixo não vazio = pasta dentro de OUTRO repositório: o status não falaria deste worktree.
        $prefixo = & git -C $t rev-parse --show-prefix 2>$null
        if ($LASTEXITCODE -ne 0 -or $prefixo) { return $false }
        $mudou = & git -C $t status --porcelain --untracked-files=normal 2>$null
        return ($LASTEXITCODE -eq 0 -and -not $mudou)
    }
    catch { return $false }
}

# --- PURA: o segmento é um `chmod` recursivo com modo perigoso? --------------------------------
function Test-IsRiskyChmod {
    param([string]$Segment)
    if ([string]::IsNullOrWhiteSpace($Segment)) { return $false }
    if ($Segment -notmatch '(?:^|\s)(?:sudo\s+)?chmod(?:\s|$)') { return $false }
    $hasRec = $false; $hasMode = $false
    foreach ($tok in ($Segment -split '\s+')) {
        if ($tok -eq '--recursive' -or $tok -match '^-[A-Za-z]*R[A-Za-z]*$') { $hasRec = $true }
        if ($tok -match '^(?:777|666|000)$' -or $tok -eq 'a+rwx') { $hasMode = $true }
    }
    return ($hasRec -and $hasMode)
}

# --- PURA: `git checkout`/`switch` que descarta o working tree por FLAG? — GUARD_EQUIVALENTES_DESTRUTIVOS --
# `checkout -f`, `switch -f` e `switch --discard-changes` descartam tudo, como `checkout -- .`. Com
# caminho depois do `--`, quem decide é Test-IsDestructiveGit (arquivo nomeado passa). Só `-f` ou uma
# letra sem valor antes dele (`-qf`): em `-bfix`/`-cfix` o `f` é o nome da branch. Diferencia caixa.
function Test-IsForcedGit {
    param([string]$Segment)
    if ($Segment -cnotmatch '(?:^|\s)git(?:\s+(?:-[Cc]|--git-dir|--work-tree|--namespace|--config-env)\s+\S+|\s+-\S+)*\s+(?:checkout|switch)\s+(.+)$') { return $false }
    $forced = $false; $ddash = $false
    foreach ($tok in ($Matches[1].Trim() -split '\s+')) {
        if ($ddash) { return $false }                     # há caminho depois do `--`
        if ($tok -eq '--') { $ddash = $true; continue }
        if ($tok.Replace('"', '').Replace("'", '') -cmatch '^(?:--force|--discard-changes|-[qldm]?f[A-Za-z]*)$') { $forced = $true }
    }
    return $forced
}

# --- PURA: `chmod` recursivo com modo IGUAL a 777/666/000 em outra grafia? — GUARD_EQUIVALENTES_DESTRUTIVOS --
# Zero à esquerda (`0777`, `0`) e simbólico (`ugo+rwx`, `a=rwx`, `a=rw`, `a-rwx`, `a=`). Só o que é
# exato: `a+rw`, `a+rwX`, `go+rwx` e `+rwx` dependem do modo anterior ou do umask e seguem passando.
function Test-IsEquivalentChmod {
    param([string]$Segment)
    if ($Segment -cnotmatch '(?:^|\s)chmod\s+(.+)$') { return $false }
    $rec = $false; $mode = $null
    foreach ($tok in ($Matches[1].Trim() -split '\s+')) {
        if ($tok -cmatch '^(?:--recursive|-[A-Za-z]*R[A-Za-z]*)$') { $rec = $true }
        elseif ($null -eq $mode -and -not $tok.StartsWith('-')) { $mode = $tok }
    }
    if (-not $rec -or $null -eq $mode) { return $false }
    if ($mode -match '^0*(?:777|666|0)$') { return $true }
    if ($mode -cnotmatch '^([ugoa]+)([-+=])([rwx]*)$') { return $false }
    $who = $Matches[1]; $op = $Matches[2]; $perm = $Matches[3]
    if (-not ($who.Contains('a') -or ($who.Contains('u') -and $who.Contains('g') -and $who.Contains('o')))) { return $false }
    $rw = $perm.Contains('r') -and $perm.Contains('w')
    return (($rw -and $perm.Contains('x')) -or ($op -eq '=' -and ($perm -eq '' -or ($rw -and -not $perm.Contains('x')))))
}

# --- PURA: alguma das formas acima é COMANDO de fato? ---------------------------------------------
# Recebe o texto já sem aspas/heredoc (ou o bruto, quando algo o executa como código) e tira os
# comentários: citar `git checkout -f` em mensagem de commit ou doc não pede confirmação.
function Test-HasEquivalentForm {
    param([string]$View)
    if ($View -cnotmatch '(?:checkout|switch)\s(?:[^;&|\n]*\s)?["'']?(?:-[qldm]?f|--force|--discard-changes)' -and
        $View -cnotmatch '(?i:chmod)\s(?:[^;&|\n]*\s)?(?:0+|0*(?:777|666)|[ugoa]+[-+=][rwx]*)(?:\s|$)') { return $false }
    foreach ($seg in (Split-CommandSegment ([regex]::Replace($View, '(?m)(^|\s)#.*$', '$1')))) {
        $nseg = ConvertTo-GuardSegment $seg -Alt
        if ((Test-IsForcedGit $nseg) -or (Test-IsEquivalentChmod $nseg)) { return $true }
    }
    return $false
}

# --- PURA: alvos de um `chmod` (tokens não-flag depois do MODO) — DESTRUCTIVE_GUARD_AFROUXA ------
# `chmod [flags] MODO alvo…`; a flag pode vir depois do modo (`chmod 777 -R /srv`). O 1º não-flag é
# o modo, o resto é alvo.
function Get-ChmodTarget {
    param([string]$Segment)
    $targets = @(); $seen = $false; $mode = $false; $skip = $false
    foreach ($tok in ($Segment -split '\s+')) {
        if ($tok -eq '') { continue }
        if (-not $seen) { if ($tok -eq 'chmod') { $seen = $true }; continue }
        if ($skip) { $skip = $false; continue }
        if ($tok.StartsWith('-')) { continue }
        if (Test-IsGuardRedirect $tok) { $skip = ($tok -match '^(?:[0-9]*[<>]{1,2}|&>{1,2})$'); continue }
        if (-not $mode) { $mode = $true; continue }
        $targets += $tok
    }
    return , $targets
}

# --- PURA: alvo de chmod arriscado? Igual ao rm, e o próprio cwd (`.`) também conta ------------
# `chmod -R 777 .` abre o projeto inteiro (AT-011a); `./alvo` dentro dele, não.
function Test-IsRiskyChmodTarget {
    param([string]$Token, [string[]]$SafeRoots = @())
    $t = $Token.Trim().Replace('"', '').Replace("'", '').Replace('\', '/')
    if ($t -in @('.', './')) { return $true }
    return (Test-IsRiskyTarget $Token $SafeRoots)
}

# --- PURA: alguma parte do comando EXECUTA uma string como código? -----------------------------
# `bash -c "…"`, `pwsh -Command "…"`, `python -c`, `eval`/`source`, `bash <<EOF`, `iex "…"`: o texto
# entre aspas/heredoc é código, então os detectores de download-para-shell olham o comando BRUTO.
function Test-PipesToShell {      # `| sh`, `| sudo bash`: o que chega pelo pipe é código
    param([string]$Command)
    return $Command -match '(?i)\|\s*(?:sudo\s+)?(?:sh|bash|zsh|ksh|dash|pwsh|powershell)(?![\w.\-])'
}
function Test-RunsStringAsCode {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    if ($Command -match '(?i)(?:^|[\s;&|(])(?:eval|source)\s') { return $true }
    if ($Command -match '(?i)\b(?:sh|bash|zsh|ksh|dash|pwsh|powershell|python[0-9.]*|node|perl|ruby)\b[^|;&\n]*\s-(?:c|command|e|ne|pe)\b') { return $true }
    # `(?<![\w.\-])`: `cat > run.sh <<'EOF'` escreve um ARQUIVO .sh, não executa um shell (GUARD_MENOS_PEDIDOS).
    if ($Command -match '(?i)(?<![\w.\-])(?:sh|bash|zsh|ksh|dash|pwsh|powershell)\s*<<') { return $true }
    if ($Command -match '(?i)\b(?:iex|invoke-expression)(?:\s*[("`$]|\s+'')') { return $true }
    # Corpo de heredoc ENTREGUE a um shell por pipe (`cat <<EOF | bash`) ou a outra máquina (`ssh h <<EOF`)
    # também executa (GUARD_MENOS_PEDIDOS: o corpo só deixa de ser analisado quando nada o executa).
    if (Test-PipesToShell $Command) { return $true }
    if ($Command -match '(?i)(?<![\w.\-])(?:ssh|wsl)\b[^\n<]*<<') { return $true }
    return $false
}

# --- PURA: o comando sem o que é só TEXTO (aspas e corpo de heredoc) ------------------------------
# `git commit -m "… curl x | sh …"`, `sed 's/curl|sh/…/'`, `rg 'iwr.*iex'` citam o padrão sem executá-lo.
# Lê da esquerda para a direita, como o shell: `\"` solto não abre aspas, a aspa de um tipo dentro da outra é
# texto, e comentário sai. Senão `echo \" ; bash -c "…"` engolia o `bash -c`. `#>` fecha comentário de bloco do
# PowerShell: o que vem depois executa.
$script:GuardComentario = '(?<ini>^|[\s;&|(])#(?:[^>\n][^\n]*|$)'
function Remove-GuardQuotedText {
    param([string]$Command)
    if ([string]::IsNullOrEmpty($Command)) { return $Command }
    $t = ConvertTo-GuardAnalysisText $Command
    $t = (($t -split '\n') | Where-Object { -not $_.StartsWith('#HD ') }) -join "`n"
    return [regex]::Replace($t, ('(?<fica>\\[\s\S])|(?<a>'')[^'']*(?<b>'')|(?<a>")(?:[^"\\]|\\[\s\S])*(?<b>")|' + $script:GuardComentario), '${fica}${a}${b}${ini}')
}

# --- PURA: o comando sem o CORPO dos heredocs -----------------------------------------------------
# `python - <<'EOF' … rm -rf /x …`, `git commit -F - <<EOF … git checkout -- . …`: o corpo é DADO para
# quem lê o stdin, não comando. Aspas ficam (o alvo do `rm` mora nelas). Só vale quando nada executa o
# corpo como código (Test-RunsStringAsCode); com `bash <<EOF` o corpo continua sendo analisado.
# Remove o corpo, o terminador E o operador `<<TAG` da linha de abertura: um operador órfão faria a 2ª
# passada (ConvertTo-GuardAnalysisText) marcar como corpo TUDO o que vem depois, cegando o resto.
function Remove-GuardHeredocBody {
    param([string]$Command)
    if ([string]::IsNullOrEmpty($Command) -or -not $Command.Contains('<<')) { return $Command }
    $lines = @($Command -split '\r?\n')
    $out = [System.Collections.Generic.List[string]]::new()
    $i = 0
    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        # Tag literal (\w+) seguida de fronteira: `<<EOF-1` e `<<"E"OF` NAO casam (o bash le diferente).
        $m = [regex]::Match($line, '(?<!<)<<-?\s*([''"]?)(\w+)\1(?=[\s;|&)<>]|$)')
        if ($m.Success) {
            $tag = $m.Groups[2].Value
            $quoted = $m.Groups[1].Value -ne ''
            # Consumidor = 1a palavra do ULTIMO comando antes do `<<` (separa em `&& || ; | $( ( crase`).
            # So leitores comuns (cat, tee, git, gh, python, node, jq): `sh -s <<`, `bash -`, `$(sh -s <<` mantem o corpo.
            $pre = $line.Substring(0, $m.Index)
            $piece = ([regex]::Split($pre, '&&|\|\||;|\||\$\(|\(|`') | Select-Object -Last 1).Trim()
            while ($piece -match '^[A-Za-z_][A-Za-z0-9_]*=\S*\s+(.*)$') { $piece = $Matches[1] }
            $fw = (($piece -split '\s+')[0]).Replace('"', '').Replace("'", '')
            $fw = ($fw -replace '^.*[\/]', '').ToLowerInvariant() -replace '\.exe$', ''
            $ehMsg = $fw -in 'cat', 'tee', 'git', 'gh', 'python', 'python3', 'py', 'node', 'jq'
            # Pipe DEPOIS do operador (`cat <<EOF | bash`, `| crontab -`): o corpo segue para outro comando; mantem.
            if ($line.Substring($m.Index + $m.Length) -match '\|') { $ehMsg = $false }
            $end = -1
            for ($j = $i + 1; $j -lt $lines.Count; $j++) { if ($lines[$j].Trim() -ceq $tag) { $end = $j; break } }
            if ($end -gt 0 -and $ehMsg) {
                $body = ($lines[($i + 1)..($end - 1)] -join "`n")
                # Tag SEM aspas expande `$(...)`/crase: ai' o corpo e' codigo, nao dado.
                if ($quoted -or $body -notmatch '\$\(|`') {
                    $out.Add($line.Remove($m.Index, $m.Length))
                    $i = $end + 1
                    continue
                }
            }
        }
        $out.Add($line)
        $i++
    }
    return ($out -join "`n")
}

# --- PURA: o comando baixa um script e o executa direto no shell? (no comando bruto) ----------
function Test-IsDownloadToShell {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    # Interpretador com script INLINE (`python -c`, `node -e`, `perl -ne`, `python -m json.tool`) lê o
    # download como DADO no stdin, não o executa, também com opção antes (`python -I -X utf8 -c`). Idem o script em
    # arquivo (`python ler.py`). `python -` e sem nada depois executam o que chega: pedem.
    return ($Command -match '(?i)\b(?:curl|wget|fetch)\b[^|]*\|\s*(?:sudo\s+)?(?:(?:sh|bash|zsh|ksh|dash|pwsh|powershell)\b|(?>python[0-9.]*|perl|ruby|node)\b(?!(?:\s+-(?:[IsSuBEOqv]+|[XW]\s*[^\s|;&]+))*\s+(?:-(?:c|e|m|E|ne|pe)|[^\s|;&"''-][^\s|;&"'']*\.(?:py|[cm]?js|pl|rb))(?![\w.\-])))')   # atômico: `python3.11` não recua para `python3.`
}

# --- PURA: o segmento é um `Remove-Item` recursivo do PowerShell? (GUARDS_CEGOS_A_TOOL_POWERSHELL) --
# A tool PowerShell do Claude Code vem ligada por padrão no Windows: o idioma de lá é
# `Remove-Item -Recurse` (ou os aliases ri/del/erase/rd/rmdir), e `rm -Recurse`. Parâmetro do
# PowerShell aceita prefixo e não diferencia caixa (`-r`, `-Rec`, `-RECURSE`). Sem -Force também
# apaga: no PowerShell o -Recurse sozinho já remove a árvore, então -Force não é exigido.
# O `rm` com cluster POSIX (`-rf`, `-r -fo`) segue com Test-IsDestructiveRm; aqui o `rm` só entra
# pela forma longa (`-rec`…`-recurse`), para não mudar a semântica do `rm -r` POSIX.
function Test-IsDestructiveRemoveItem {
    param([string]$Segment)
    if ([string]::IsNullOrWhiteSpace($Segment)) { return $false }
    $tokens = @($Segment.Trim() -split '\s+' | Where-Object { $_ -ne '' })
    if ($tokens.Count -lt 2) { return $false }
    $cmd = $tokens[0].ToLowerInvariant()
    if ($cmd -notin @('remove-item', 'ri', 'del', 'erase', 'rd', 'rmdir', 'rm')) { return $false }
    $re = if ($cmd -eq 'rm') { '^-rec(?:u(?:r(?:s(?:e)?)?)?)?(?::\$true)?$' } else { '^-r(?:e(?:c(?:u(?:r(?:s(?:e)?)?)?)?)?)?(?::\$true)?$' }
    foreach ($tok in $tokens[1..($tokens.Count - 1)]) {
        if ($tok -imatch $re) { return $true }
    }
    return $false
}

# --- PURA: alvos de um `Remove-Item` (tokens não-flag, lista por vírgula aberta) ----------------
# O valor de -Filter/-Include/-Exclude/-Credential/-Stream não é alvo: é pulado.
function Get-RemoveItemTarget {
    param([string]$Segment)
    $targets = @()
    $tokens = @($Segment.Trim() -split '\s+' | Where-Object { $_ -ne '' })
    $skipNext = $false
    for ($i = 1; $i -lt $tokens.Count; $i++) {
        $tok = $tokens[$i]
        if ($skipNext) { $skipNext = $false; continue }
        if ($tok.StartsWith('-')) {
            if ($tok -imatch '^-(?:fil|inc|exc|cr|st)') { $skipNext = $true }
            continue
        }
        foreach ($t in ($tok -split ',')) { if ($t -ne '') { $targets += $t } }
    }
    return , $targets
}

# --- PURA: o comando baixa um script e o executa pelo PowerShell (`iwr … | iex`, `iex (irm …)`)? --
function Test-IsPowerShellDownloadExec {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    if ($Command -notmatch '(?i)\b(?:iex|invoke-expression)\b') { return $false }
    return ($Command -match '(?i)\b(?:iwr|irm|invoke-webrequest|invoke-restmethod|downloadstring|curl|wget)\b')
}

# --- PURA: argumento de `cd`/`git -C` -> diretório absoluto normalizado, ou $null se incerto -----
# Incerto (devolve $null, e o git volta a pedir): sem argumento, `-`, `~`, `..`, var não resolvida,
# relativo sem diretório de partida conhecido.
function Resolve-GuardDir {
    param([string]$Arg, [string]$From, $Vars, $EnvVars, $Poisoned)
    if ([string]::IsNullOrWhiteSpace($Arg)) { return $null }
    $a = (Expand-GuardVariable $Arg $Vars $EnvVars $Poisoned).Trim().TrimEnd(')').Replace('"', '').Replace("'", '')
    if ($a -eq '' -or $a -eq '-' -or $a.Contains('$') -or $a.Contains('`') -or $a.Contains('~') -or $a.Contains('..')) { return $null }
    $n = ConvertTo-GuardPath $a
    if ($n.StartsWith('/') -or $n -match '^[A-Z]:/') { return $n }
    if (-not $From) { return $null }
    if ($n -eq '.' -or $n -eq '') { return $From }
    return (ConvertTo-GuardPath ($From + '/' + ($n -replace '^\./', '')))
}

# --- PURA: comando -> decisão { Decision = 'ask'|'pass'; Reason } ------------------------------
# Contexto OPCIONAL (GUARD_RM_ESCOPO, D1): quem chama é o hook, que lê cwd do payload e temp/home/
# TEMP-TMP-TMPDIR do próprio env. Sem contexto, nenhuma raiz segura: todo absoluto é `ask`.
# --- PURA: apagar isto é estrago CONFIRMADO? — GUARD_IGNORA_O_MODO ---------------------------------
# Só em `bypassPermissions` e `auto`, e só para alvo que já deu "arriscado". Quem abriu mão das
# perguntas é interrompido por raiz, 1º nível, home (e filho direto), pasta de sistema, a própria cwd
# (ou acima) e `$X/` ou `$X/*`, que com X vazio vira `/`. Alvo só DUVIDOSO (`$X/dist`) passa.
function Test-IsCriticalTarget {
    param([string]$Target, [string]$Cwd, [string]$HomeDir)
    $t = $Target.Trim().Replace('"', '').Replace("'", '').Replace('\', '/')
    $t = $t -replace '^\$\{(?:env:)?([A-Za-z_][A-Za-z0-9_]*)(?::\?[^}]*)?\}', '$$$1' -replace '^\$env:', '$'
    $t = $t -replace '^\$(?:HOME|USERPROFILE)(?=/|$)', '~'
    if ($t -match '^\$([A-Za-z_][A-Za-z0-9_]*)(.*)$') {
        $resto = $Matches[2]
        if ($resto -eq '') { return -not (Get-PureVarName $t) }
        return ($resto -match '^/*\.?\**$')
    }
    if ($t -match '^(?:\./+|(?:\.\./+)+)?(?:\.\.?/*|\.?\*+|\.\.?/+\.?\*+)?$') { return $true }   # . .. ./* ../ * .*
    $b = $t -replace '/+\.?\*+$', '' -replace '(?<=.)/+$', ''
    if ($b.StartsWith('~')) { return ($b -match '^~[^/]*(?:/[^/]+)?$') }
    if ($b -match '^(?:/|[A-Za-z]:)?$') { return $true }
    if ($b -notmatch '^(?:/|[A-Za-z]:)') { return $false }
    # /etc, /var e /tmp do macOS são symlinks para /private/…: a mesma pasta nas duas grafias.
    $semPrivate = '^/private(?=/(?:etc|var|tmp)(?:/|$))'
    $n = (ConvertTo-GuardPath $b) -creplace $semPrivate, ''
    if ($n -match '^(?:/|[A-Z]:/)[^/]*$') { return $true }
    # No macOS: apps, dados do sistema em /var e, na raiz e no 1º nível, disco externo e a home de outro usuário.
    $sys = '^/(?:(?:etc|usr|bin|sbin|lib|lib32|lib64|boot|dev|proc|sys|System|Library|Applications)/|var/(?:db|root)(?:/|$)|(?:Volumes|Users|home)/[^/]+(?:/[^/]+)?$)'
    if ($n -cmatch $sys -or ($script:GuardIgnoreCase -and $n -match $sys)) { return $true }
    if ($n -match '^[A-Z]:/(?:Windows|Program Files|Program Files \(x86\)|ProgramData)/') { return $true }
    $k = Get-GuardPathKey $n
    if ($HomeDir) {
        $h = Get-GuardPathKey ((ConvertTo-GuardPath $HomeDir) -creplace $semPrivate, '')
        if ("$h/".StartsWith("$k/", [StringComparison]::Ordinal) -or ($k -replace '/[^/]*$', '') -ceq $h) { return $true }
    }
    if ($Cwd) {
        $c = Get-GuardPathKey ((ConvertTo-GuardPath $Cwd) -creplace $semPrivate, '')
        if ("$c/".StartsWith("$k/", [StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

# --- PURA: os corpos de `bash -c "…"`/`eval '…'`, cada um com o que veio antes ------------------
# A aspa colada (`"rm`, `-fd"`) esconderia o comando das regex. Cada corpo é decidido À PARTE: juntá-lo ao
# comando de fora faria uma variável definida lá dentro virar alarme no `rm -rf "$S/x"` de fora. O que veio
# antes entra só como contexto (cd, variáveis), sem os comandos, já julgados. Texto citado é pulado
# inteiro; dentro de contêiner, fica como está.
$script:GuardShellC = '(?:(?:^|[\s;&|(/\\])(?:(?:ba|z|k|da)?sh|[Pp]wsh|[Pp]ower[Ss]hell)(?:\.exe)?(?:(?:\s|\\\r?\n)+-\S+(?:\s+[^-\s\\]\S*)?)*(?:\s|\\\r?\n)+-[A-Za-z]*[cC](?:[oO][mM][mM][aA][nN][dD])?(?:\s|\\\r?\n)*|(?:^|[\s;&|(])eval(?:\s|\\\r?\n)+)\$?'
function Get-GuardShellCBody {
    param([string]$Text)
    $bodies = @()
    $fim = 0      # fim do último trecho entre aspas
    # Quantos `-c "…"` foram achados, e se algum ficou sem análise completa: contêiner, heredoc no corpo ou
    # comando que é o valor de uma variável (`bash -c "$X"`).
    $script:GuardCorpos = 0; $script:GuardCorpoSolto = $false
    # Escape solto, aspas simples, aspas duplas ou comentário; a ordem de leitura é a do shell.
    foreach ($m in [regex]::Matches($Text, ('\\[\s\S]|''([^'']*)''|"((?:[^"\\]|\\[\s\S])*)"|' + $script:GuardComentario))) {
        if ($m.Value[0] -notin '"', "'") { continue }
        $pre = $Text.Substring($fim, $m.Index - $fim)
        $ate = $fim
        $fim = $m.Index + $m.Length
        if ($pre -cnotmatch ($script:GuardShellC + '$')) { continue }
        $script:GuardCorpos++
        $antes = $Text.Substring(0, $ate) + $pre.Substring(0, $pre.Length - $Matches[0].Length)
        if ($antes -cmatch '(?:^|[\s;&|(/])(?:docker|podman|nerdctl|kubectl)\s[^;&|\n]*$') { $script:GuardCorpoSolto = $true; continue }
        $corpo = if ($m.Value[0] -eq "'") { $m.Groups[1].Value }
        else { $m.Groups[2].Value.Replace('\"', '"').Replace('\$', '$').Replace('\`', '`').Replace('\\', '\') }
        if ($corpo -match '<<|(?:^|[\n;&|(]|\b(?:exec|eval|sudo|env|command|then|do|else)\s|\s-l?c\s)\s*"?\$') { $script:GuardCorpoSolto = $true }
        # Sem nenhuma destas palavras, nada no corpo pode pedir confirmação.
        if ($corpo -notmatch 'rm|chmod|git|curl|wget|fetch|iex|expression|remove-item|ri|del|erase|rd|sh|eval') { continue }
        $antes = [regex]::Replace($antes, '(?m)(^|[ \t(])(?:rm|chmod|git|[Rr]emove-[Ii]tem|ri|del|erase|rd|rmdir|curl|wget|fetch)(?=\s|$)', '$1:')
        $bodies += "$antes`n$corpo"
    }
    return , $bodies
}

# --- PURA: `export A=1 B="$S/x"` vira um export por nome, para cada valor ser acompanhado --------
function Split-GuardExport {
    param([string]$Text)
    if ($Text -notmatch 'export\s') { return $Text }
    $rx = [regex]'(?m)(^|[;&|(])([ \t]*)export[ \t]+([A-Za-z_][A-Za-z0-9_]*=(?:"[^"\n]*"|''[^''\n]*''|[^\s"''`;&|()]*))[ \t]+(?=[A-Za-z_][A-Za-z0-9_]*=)'
    while ($rx.IsMatch($Text)) { $Text = $rx.Replace($Text, '$1$2export $3; export ') }
    return $Text
}

function Get-DestructiveDecision {
    param(
        [string]$Command,
        [string]$Cwd,
        [string[]]$TempDir,
        [string]$HomeDir,
        [hashtable]$TempVars,
        [switch]$ConfirmedOnly,
        [switch]$IgnoreCase      # macOS: caminho sem diferenciar caixa
    )
    $script:GuardIgnoreCase = [bool]$IgnoreCase
    if ([string]::IsNullOrWhiteSpace($Command)) {
        return [pscustomobject]@{ Decision = 'pass'; Reason = '' }
    }
    # 1) download-to-shell roda ANTES do split (que quebraria `curl x | sh`). Texto entre aspas/heredoc
    #    só conta quando algo o executa como código (`bash -c "…"`, `eval`, `iex "…"`): commit message,
    #    `sed`/`rg` e doc que CITAM `curl|sh` deixam de pedir confirmação.
    #    GUARD_MENOS_PEDIDOS: o gatilho `eval `/`source ` casava em PROSA (heredoc, commit message, doc) e
    #    marcava o comando inteiro como "executa código". Confirma no texto SEM aspas/heredoc: o que de
    #    fato executa (`bash -c "…"`, `bash <<EOF`, `iex "…"`) segue visível lá (QT-006..009).
    $qt = Remove-GuardQuotedText $Command
    # O `-c` tem de sobrar no texto SEM aspas/heredoc: ali ele é comando, e não citação.
    $temInterno = $false
    $nCorpos = 0; $solto = $false
    if ($qt -cmatch ($script:GuardShellC + '["'']')) {
        $corpos = Get-GuardShellCBody $Command
        $nCorpos = $script:GuardCorpos; $solto = $script:GuardCorpoSolto      # a chamada recursiva reescreve os dois
        foreach ($corpo in $corpos) {
            $temInterno = $true
            $d = Get-DestructiveDecision -Command $corpo -Cwd $Cwd -TempDir $TempDir -HomeDir $HomeDir -TempVars $TempVars -ConfirmedOnly:$ConfirmedOnly -IgnoreCase:$IgnoreCase
            if ($d.Decision -eq 'ask') { return $d }
        }
    }
    # Se o único código em string é o `-c "…"` já julgado acima, o resto do comando é lido como texto: gravar um
    # arquivo que CITA `curl | sh` e chamar `bash -c "ls"` não é download executado.
    $resto = $qt
    if ($nCorpos -gt 0 -and -not $solto) {
        $rx = $script:GuardShellC + '["'']'
        $semC = [regex]::Replace($qt, $rx, ' : "')
        if ([regex]::Matches($qt, $rx).Count -eq $nCorpos -and $semC -notmatch ' : "[^\n]*<<' -and -not (Test-PipesToShell $qt)) { $resto = $semC }
    }
    $codigo = (Test-RunsStringAsCode $Command) -and (Test-RunsStringAsCode $resto)
    $dlView = if ($codigo) { $Command } else { $qt }
    if (Test-IsDownloadToShell $dlView) {
        return [pscustomobject]@{ Decision = 'ask'
            Reason = 'Download de script executado direto no shell (curl/wget | sh). Confirmacao exigida.'
        }
    }
    if (Test-IsPowerShellDownloadExec $dlView) {
        return [pscustomobject]@{ Decision = 'ask'
            Reason = 'Download de script executado direto no PowerShell (iwr/irm | iex). Confirmacao exigida.'
        }
    }
    # Tudo o que vem abaixo é PREGUIÇOSO (espelho do .sh): quase todo comando de Bash não tem `rm`, e montar
    # raízes/dicionários antes de saber custaria em toda chamada.
    # - raízes: só no 1º segmento `rm` recursivo+force;
    # - variáveis: só com `$` E `rm` no comando — sem isso nada disso muda a decisão (e o heredoc
    #   marcado não muda a detecção de rm/git/chmod).
    $roots = $null
    # GUARD_MENOS_PEDIDOS: corpo de heredoc que nada executa é dado — fora da análise de rm/git/chmod.
    $base = if ($codigo) { $Command } else { Remove-GuardHeredocBody $Command }
    # `cd`/`git` só pagam a análise quando há git destrutivo possível (+150-250 ms no .sh, medido).
    $equiv = Test-HasEquivalentForm $dlView
    $wtRemove = $dlView -match '\bworktree\s+remove\s'
    $alt = Test-HasAltCommandForm $dlView
    $need = $base.Contains('$') -and ($equiv -or $alt -or $base -match '(?:^|\s)(?:rm|chmod)(?:\s|$)' -or
        ($base -match '(?:^|\s)git(?:\s|$)' -and $base -match '(?:^|\s)(?:clean|restore|checkout|stash)(?:\s|$)'))
    # Diretório efetivo de cada segmento (cwd, depois de `cd X`), para o git destrutivo dentro do
    # TEMP (DESTRUCTIVE_GUARD_AFROUXA). `$null` = não se sabe -> o git volta a pedir.
    $curDir = if ($Cwd) { ConvertTo-GuardPath $Cwd } else { $null }
    if ($curDir -and -not ($curDir.StartsWith('/') -or $curDir -match '^[A-Z]:/')) { $curDir = $null }
    $subSaved = [System.Collections.Generic.Stack[object]]::new()
    $tempRoots = $null
    $analise = $base
    $poisoned = $null; $vars = $null; $envVars = $null
    if ($need) {
        $analise = Split-GuardExport (ConvertTo-GuardAnalysisText $base)
        $poisoned = Get-GuardPoisonedName $analise
        # Nome de variável de shell diferencia caixa ($s != $S); hashtable do PowerShell não.
        $vars = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        $envVars = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        if ($TempVars) {
            foreach ($k in $TempVars.Keys) {
                if ([string]$k -cin @('TEMP', 'TMP', 'TMPDIR') -and $TempVars[$k]) { $envVars[[string]$k] = [string]$TempVars[$k] }
            }
        }
    }
    foreach ($seg in (Split-CommandSegment $analise)) {
        # Atribuição limpa ANTES do rm: registra o valor (a última vence — D4/D5).
        $asg = if ($need) { Get-LiteralAssignment $seg } else { $null }
        if ($asg) {
            $v = $null
            if (Test-IsMktempTemp $asg.Raw) {
                if (@($TempDir).Count -gt 0 -and $TempDir[0]) { $v = (ConvertTo-GuardPath $TempDir[0]) + '/mktemp.XXXXXX' }
            }
            else {
                $raw = $asg.Raw
                if ($raw -match '^"(.*)"$') { $raw = Expand-GuardVariable $Matches[1] $vars $envVars $poisoned }
                elseif ($raw -match "^'(.*)'$") { $raw = $Matches[1] }
                else { $raw = Expand-GuardVariable $raw $vars $envVars $poisoned }
                if ($raw -notmatch '[$`(]') { $v = $raw }
            }
            $vars[$asg.Name] = $v
            continue
        }
        # `cd X` / `( cd X`: atualiza o diretório efetivo. Subshell restaura no `)` que o fecha.
        if ($seg -match '^\s*(\(?)\s*cd(?:\s+(\S+))?\s*$') {
            if ($Matches[1]) { $subSaved.Push($curDir) }
            $curDir = Resolve-GuardDir -Arg $Matches[2] -From $curDir -Vars $vars -EnvVars $envVars -Poisoned $poisoned
            if ($subSaved.Count -gt 0 -and $seg.TrimEnd().EndsWith(')')) { $curDir = $subSaved.Pop() }   # `(cd X)`
            continue
        }
        # O `)` do subshell continua lido de $seg.
        $nseg = ConvertTo-GuardSegment $seg -Alt:$alt
        if (Test-IsDestructiveRm $nseg) {
            # ATENCAO: Get-RmTarget devolve `, $targets` (virgula unaria, para preservar o array
            # com 0/1 elemento). Mandar isso DIRETO para o pipe emite UM item -- o proprio array --
            # e o Where-Object testaria a coercao-para-string dele ("./a /etc/foo"), que nao casa
            # nenhum padrao de Test-IsRiskyTarget. Atribuir primeiro desembrulha. Nao repipe.
            $targets = Get-RmTarget $nseg
            if ($null -eq $roots) { $roots = Get-SafeRoot -Cwd $Cwd -TempDir $TempDir -HomeDir $HomeDir }
            $risky = @()
            foreach ($t in $targets) {
                $r = Expand-GuardVariable $t $vars $envVars $poisoned
                # GUARD_MENOS_PEDIDOS: `rm -rf "$X"` com X que o comando nunca define (env/argumento) passa.
                $pv = Get-PureVarName $r
                if ($pv -and -not (Test-GuardNameDefined $analise $pv $poisoned)) { continue }
                if ((Test-IsRiskyTarget $r $roots) -and (-not $ConfirmedOnly -or (Test-IsCriticalTarget $r $Cwd $HomeDir))) {
                    # D11: mostra o que será apagado de fato quando houve substituição.
                    $risky += if ($r -ne $t) { "$t (= $r)" } else { $t }
                }
            }
            if ($risky.Count -gt 0) {
                return [pscustomobject]@{ Decision = 'ask'
                    Reason = "Comando destrutivo (rm recursivo de alvo arriscado): $($risky -join ', '). Confirmacao exigida."
                }
            }
        }
        if (Test-IsDestructiveRemoveItem $nseg) {
            # Mesma atribuição-antes-de-usar do rm acima (Get-*Target devolve `, $targets`).
            $targets = Get-RemoveItemTarget $nseg
            if ($null -eq $roots) { $roots = Get-SafeRoot -Cwd $Cwd -TempDir $TempDir -HomeDir $HomeDir }
            $risky = @()
            foreach ($t in $targets) {
                if ((Test-IsRiskyTarget $t $roots) -and (-not $ConfirmedOnly -or (Test-IsCriticalTarget $t $Cwd $HomeDir))) { $risky += $t }
            }
            if ($risky.Count -gt 0) {
                return [pscustomobject]@{ Decision = 'ask'
                    Reason = "Comando destrutivo (Remove-Item recursivo de alvo arriscado): $($risky -join ', '). Confirmacao exigida."
                }
            }
        }
        if ((Test-IsRiskyChmod $nseg) -or ($equiv -and (Test-IsEquivalentChmod $nseg))) {
            $targets = Get-ChmodTarget $nseg
            if ($null -eq $roots) { $roots = Get-SafeRoot -Cwd $Cwd -TempDir $TempDir -HomeDir $HomeDir }
            foreach ($t in $targets) {
                $r = Expand-GuardVariable $t $vars $envVars $poisoned
                if ((Test-IsRiskyChmodTarget $r $roots) -and (-not $ConfirmedOnly -or (Test-IsCriticalTarget $r $Cwd $HomeDir))) {
                    return [pscustomobject]@{ Decision = 'ask'
                        Reason = 'Permissao recursiva perigosa (chmod -R 777/666/000). Confirmacao exigida.'
                    }
                }
            }
        }
        if ((Test-IsDestructiveGit $nseg -TemInterno:$temInterno) -or ($equiv -and (Test-IsForcedGit $nseg))) {
            $dir = $curDir
            if ($nseg -match '(?:^|\s)git\s+-C\s+(\S+)') {
                $dir = Resolve-GuardDir -Arg $Matches[1] -From $curDir -Vars $vars -EnvVars $envVars -Poisoned $poisoned
            }
            if ($null -eq $tempRoots) { $tempRoots = Get-SafeRoot -Cwd '' -TempDir $TempDir -HomeDir $HomeDir }
            if (-not ($dir -and (Test-IsUnderSafeRoot $dir $tempRoots))) {
                return [pscustomobject]@{ Decision = 'ask'
                    Reason = 'Git destrutivo de working-tree/stash (clean -f / restore / checkout -- ou -f / switch -f / stash drop). Confirmacao exigida.'
                }
            }
        }
        if ($wtRemove -and $null -ne ($alvo = Get-ForcedWorktreeTarget $nseg)) {
            $dir = $curDir
            if ($nseg -match '(?:^|\s)git\s+-C\s+(\S+)') {
                $dir = Resolve-GuardDir -Arg $Matches[1] -From $curDir -Vars $vars -EnvVars $envVars -Poisoned $poisoned
            }
            if ($null -eq $tempRoots) { $tempRoots = Get-SafeRoot -Cwd '' -TempDir $TempDir -HomeDir $HomeDir }
            $full = if ($alvo) { Resolve-GuardDir -Arg $alvo -From $dir -Vars $vars -EnvVars $envVars -Poisoned $poisoned }
            if (-not ($full -and (Test-IsUnderSafeRoot $full $tempRoots)) -and -not (Test-WorktreeIsClean -Base $dir -Target $alvo)) {
                return [pscustomobject]@{ Decision = 'ask'
                    Reason = 'git worktree remove --force com trabalho nao commitado (ou estado desconhecido). Confirmacao exigida.'
                }
            }
        }
        # `(cd T && ls) 2>&1; git clean -fd` já roda fora de T.
        if ($subSaved.Count -gt 0 -and $seg -match $script:GuardReFecho) { $curDir = $subSaved.Pop() }
    }
    return [pscustomobject]@{ Decision = 'pass'; Reason = '' }
}
