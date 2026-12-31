<#
.SYNOPSIS
    hooks-lint — verifica que os hooks versionados sao PORTAVEIS.

.DESCRIPTION
    Espelha o padrao dos demais lints do repo (config-lint/agent-lint): funcoes
    PURAS + I/O fino, sem dependencia externa, dot-sourceaveis para teste.

    Checa:
      - error `missing-sh-pair` : um hook `*.ps1` (guard) sem o par `*.sh` ao lado -> nao portavel.
      - error `missing-dir`     : um diretorio de hooks configurado que nao existe (rename/move da
                                  pasta -> o glob casaria 0 e o lint passaria em silencio).
      - error `no-targets`      : nenhum `.ps1` em NENHUM dos diretorios existentes (falso-verde por
                                  ausencia de alvo). Espelha o `missing-dir` do command-lint.
    E expoe `Get-HookDispatchCommand`, a forma canonica do `command` portavel registrado no
    settings.json: tenta `pwsh` (com ele, roda o .ps1 atual = zero regressao); sem ele, cai p/ `bash`.

    A verificacao real do COMPORTAMENTO (paridade .ps1 x .sh) vive na suite de cada hook —
    destructive-guard, complementary-repo-guard — e o dispatch em hook-triggers.Tests.ps1.
    Este lint so garante a ESTRUTURA (todo guard tem par shell) e a forma do dispatch.
#>

Set-StrictMode -Version Latest

# PURA: monta um finding (mesmo shape dos demais lints).
function New-HookFinding {
    param(
        [Parameter(Mandatory)][ValidateSet('error', 'warn')][string]$Severity,
        [Parameter(Mandatory)][string]$Rule,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Message
    )
    [pscustomobject]@{ Severity = $Severity; Rule = $Rule; Path = $Path; Message = $Message }
}

# PURA: a dispatch-line POSIX que escolhe o runtime. Um settings.json, cross-OS.
#
# -SkipIf / -SkipArg: teste POSIX opcional avaliado ANTES de subir o interpretador (subir o pwsh custa
# centenas de ms, e muitas vezes o .ps1 so vai ler um arquivo e sair calado). O teste recebe o alvo em
# `$3` (nunca interpolado na expressao): assim o caminho aparece UMA vez por dispatch-line e da para
# compara-lo com a constante do .ps1 num teste.
#
# Duas invariantes deste gate, e as duas sao testadas:
#   1. FAIL-OPEN. Qualquer duvida (arquivo ausente, `find` ausente, erro) -> o teste da falso e o
#      pwsh sobe. O gate so pode ADIANTAR um `return` que o .ps1 ja faria; nunca suprimir saida.
#   2. DRENA O STDIN antes de sair -- sair sem ler o
#      payload deixaria o processo pai escrevendo num pipe fechado.
#
# -GateCase: gate sobre o CONTEUDO do stdin, para o hook que precisa ler o payload para saber se tem o
# que fazer. O `sh` le o stdin uma vez, casa contra os padroes de `case` e so sobe o interpretador
# (repassando o payload) se algum casar. Mesmas duas invariantes: os padroes sao SUPERCONJUNTO do que o
# hook detecta (travado por teste contra as funcoes puras dos guards), e o stdin ja foi drenado pelo
# `$(cat)`.
#
# -PayloadGate (junto de -SkipIf): antes do pwsh, pergunta ao proprio .sh do hook (`--gate "$3"`, payload no
# stdin) se ha o que olhar. So o codigo 3 pula; qualquer outro, inclusive erro, sobe o interpretador.
# `${BASH:-bash}`: no Git Bash o `sh` ja e' o bash, e assim o `bash` do WSL nunca entra no lugar dele.
function Get-HookDispatchCommand {
    param(
        [Parameter(Mandatory)][string]$PsPath,
        [Parameter(Mandatory)][string]$ShPath,
        [string]$SkipIf = '',
        [string]$SkipArg = '',
        [switch]$PayloadGate,
        [string[]]$GateCase = @()
    )
    $dispatch = "if command -v pwsh >/dev/null 2>&1; then exec pwsh -NoProfile -File `"`$1`"; else exec bash `"`$2`"; fi"
    if (@($GateCase).Count -gt 0) {
        $pats = $GateCase -join '|'
        return "sh -c 'IN=`$(cat); case `"`$IN`" in $pats) ;; *) exit 0;; esac; printf `"%s`" `"`$IN`" | $dispatch' _ `"$PsPath`" `"$ShPath`""
    }
    if ([string]::IsNullOrWhiteSpace($SkipIf)) {
        return "sh -c '$dispatch' _ `"$PsPath`" `"$ShPath`""
    }
    if ($PayloadGate) {
        $gate = "IN=`$(cat); printf `"%s`" `"`$IN`" | `"`${BASH:-bash}`" `"`$2`" --gate `"`$3`" >/dev/null 2>&1; [ `$? -eq 3 ] && exit 0; printf `"%s`" `"`$IN`" | "
        return "sh -c 'if $SkipIf; then cat >/dev/null 2>&1; exit 0; fi; $gate$dispatch' _ `"$PsPath`" `"$ShPath`" `"$SkipArg`""
    }
    return "sh -c 'if $SkipIf; then cat >/dev/null 2>&1; exit 0; fi; $dispatch' _ `"$PsPath`" `"$ShPath`" `"$SkipArg`""
}

# PURA: o `powershell` de cada hook do settings.json do scaffold. O GitHub Copilot CLI le os hooks do
# `.claude/settings.json` do repositorio e, no Windows, roda o `command` pelo PowerShell: ali nao ha
# `sh`, e o `${CLAUDE_PROJECT_DIR}` chega vazio. Como ele e' fail-closed, um PreToolUse quebrado nega
# TODA escrita. O campo `powershell` toma o lugar do `command` la; o Claude Code o ignora. O caminho e'
# relativo porque o hook roda com cwd na raiz do projeto.
function Get-HookPowerShellCommand {
    param([Parameter(Mandatory)][string]$HookName)
    "pwsh -NoProfile -File .claude/hooks/$HookName.ps1"
}

# PURA: um literal -> padrao de `case` POSIX que o acha em qualquer caixa, em qualquer posicao.
# Os guards casam com `-match` (sem diferenciar caixa), entao o gate tambem nao pode diferenciar.
# Letra vira classe (`r` -> `[Rr]`); espaco e `|` vao entre aspas duplas (o script do `sh -c` esta
# entre aspas simples); `\` vira `\\`. Cada literal de -Parts aparece nessa ordem, com qualquer
# coisa entre eles.
function ConvertTo-CaseGlob {
    param([Parameter(Mandatory)][string[]]$Parts)
    $globs = foreach ($part in $Parts) {
        $sb = [System.Text.StringBuilder]::new()
        foreach ($ch in $part.ToCharArray()) {
            if ([char]::IsLetter($ch)) { [void]$sb.Append('[' + [char]::ToUpperInvariant($ch) + [char]::ToLowerInvariant($ch) + ']') }
            elseif ($ch -eq ' ') { [void]$sb.Append('" "') }
            elseif ($ch -eq '|') { [void]$sb.Append('"|"') }
            elseif ($ch -eq '\') { [void]$sb.Append('\\') }
            else { [void]$sb.Append($ch) }
        }
        $sb.ToString()
    }
    return '*' + ($globs -join '*') + '*'
}

# PURA: os padroes do gate do bash-guards — o que precisa aparecer no payload para que ALGUM dos
# dois guards possa dizer `ask`. Superconjunto por construcao (substring, sem fronteira de palavra).
# O stdin e o JSON INTEIRO do PreToolUse, nao so o comando: por isso nada de padrao curto que case
# chave do proprio payload (`id_` casaria `tool_use_id` em toda chamada).
#   destructive-guard: `rm` recursivo (seguido de espaco, ou de `\` = tab/quebra escapados no JSON, e
#     de um `-…r`), `chmod`, download-to-shell (`curl|wget|fetch` ... `|` ... interpretador),
#     git clean/restore/checkout/stash, e `git switch`/`git worktree remove` so com flag de descarte.
#   secret-guard: git commit/push (varre o diff) e leitura de arquivo de segredo
#     (Test-IsSecretFilePath: `.env*`, `id_rsa|dsa|ecdsa|ed25519`, `.pem|pfx|p12|key|keystore|jks`,
#     `secret/`/`secrets/`).
#   tool PowerShell (mesmo dispatcher, matcher proprio): `Remove-Item -Recurse` e aliases, `iex`.
function Get-BashGuardGatePattern {
    $parts = @(
        # `rm` so pergunta recursivo (Test-IsDestructiveRm: cluster com r/R mais f; Remove-Item: -Recurse):
        # sem um `-` e um `r` depois do `rm`, nenhum guard tem o que dizer.
        , @('rm ', '-', 'r')
        , @('rm\', '-', 'r')
        , @('chmod')
        # Download so pergunta se o pipe entrega a um interpretador (Test-IsDownloadToShell). `sh` cobre
        # bash/zsh/ksh/dash/pwsh/powershell por substring; `curl … | jq`/`| head` deixam de subir o pwsh.
        foreach ($t in 'curl', 'wget', 'fetch') { foreach ($i in 'sh', 'python', 'perl', 'ruby', 'node') { , @($t, '|', $i) } }
        foreach ($s in 'clean', 'restore', 'checkout', 'stash', 'commit', 'push') { , @('git', $s) }
        # `git switch` so pergunta com `-f`/`-qf`/`--force`/`--discard-changes`: `git switch main` segue sem
        # subir o pwsh. O `?` é o curinga do `case`: ` -?f` cobre `--force` e `-qf`.
        foreach ($f in ' -f', ' -?f', ' --discard') { , @('git', 'switch', $f) }
        foreach ($f in ' -f', ' --f') { , @('git', 'worktree', 'remove', $f) }
        foreach ($p in '.env', 'id_rsa', 'id_dsa', 'id_ecdsa', 'id_ed25519', '.pem', '.pfx', '.p12', '.key', '.jks', 'secret') { , @($p) }
        # PowerShell: `Remove-Item -Recurse` e aliases (o `rm` ja
        # entra acima) e download executado por `iex`. Alias curto vai com espaco: `ri`/`rd` soltos
        # casariam `description` em todo payload.
        foreach ($a in 'remove-item', 'ri ', 'del ', 'erase ', 'rd ', 'rmdir') { , @($a, '-r') }
        # `iex` com fronteira de palavra: solto casava `index`, `Complex`, `codex`... em todo payload. O
        # `[!A-Za-z0-9_]` faz o papel da fronteira de palavra no `case`.
        , @('<word>iex')
        , @('invoke-expression')
    )
    return , @($parts | ForEach-Object {
            if ($_[0] -ceq '<word>iex') { '*[!A-Za-z0-9_][Ii][Ee][Xx][!A-Za-z0-9_]*' }
            else { ConvertTo-CaseGlob -Parts $_ }
        })
}

# PURA: dada a lista de nomes de arquivo de um diretorio de hooks, aponta os .ps1 sem par .sh.
# (Considera apenas guards de hook; a lib/ tambem entra se houver .ps1 com .sh — generico por nome.)
function Get-HookPairFindings {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$FileNames,
        [string]$Source = '(hooks)'
    )
    $set = @{}
    foreach ($f in $FileNames) { $set[$f.ToLowerInvariant()] = $true }
    $findings = @()
    foreach ($f in $FileNames) {
        if ($f -notmatch '\.ps1$') { continue }
        $sh = ($f -replace '\.ps1$', '.sh').ToLowerInvariant()
        if (-not $set.ContainsKey($sh)) {
            $findings += New-HookFinding -Severity 'error' -Rule 'missing-sh-pair' -Path "$Source/$f" `
                -Message "hook '$f' nao tem o par '.sh' — nao roda sem pwsh (J4: portabilidade)."
        }
    }
    return @($findings)
}

# PURA: relatorio legivel (mesmo formato dos demais lints).
function Format-HookLintReport {
    param([AllowEmptyCollection()][object[]]$Findings)
    if (-not $Findings -or $Findings.Count -eq 0) { return 'hooks-lint: OK (todos os hooks tem par .sh).' }
    $lines = foreach ($f in $Findings) { '[{0}] {1} — {2} ({3})' -f $f.Severity.ToUpper(), $f.Rule, $f.Message, $f.Path }
    return ($lines -join "`n")
}

# PURA: gate — $false se ha >=1 error.
function Test-HookLintGate {
    param([AllowEmptyCollection()][object[]]$Findings)
    return -not (@($Findings | Where-Object { $_.Severity -eq 'error' }).Count -gt 0)
}

# I/O fino: varre diretorios de hooks e agrega os findings de pareamento.
function Invoke-HookLint {
    param([Parameter(Mandatory)][string[]]$Dirs)
    $all = @()
    $totalPs1 = 0
    foreach ($d in $Dirs) {
        $rel = $d -replace '[\\/]+$', ''
        if (-not (Test-Path -LiteralPath $d -PathType Container)) {
            $all += New-HookFinding -Severity 'error' -Rule 'missing-dir' -Path $rel `
                -Message "diretorio de hooks inexistente (rename/move? o lint passaria em silencio)."
            continue
        }
        $names = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        $totalPs1 += @($names | Where-Object { $_ -match '\.ps1$' }).Count
        $all += Get-HookPairFindings -FileNames $names -Source $rel
    }
    if ($totalPs1 -eq 0) {
        $all += New-HookFinding -Severity 'error' -Rule 'no-targets' -Path '(hooks)' `
            -Message "nenhum hook .ps1 encontrado em nenhum diretorio — alvo vazio (falso-verde)."
    }
    return @($all)
}
