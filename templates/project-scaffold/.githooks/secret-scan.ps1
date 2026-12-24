<#
.SYNOPSIS
    git pre-commit — bloqueia (exit 1) o commit se houver segredo no que esta STAGED.

.DESCRIPTION
    Rede DETERMINISTICA do #1: protege contra qualquer agente E erro humano, nao so o Claude.
    Chamado pelo shim .githooks/pre-commit. Verifica:
      - arquivos staged cujo PATH é de segredo (.env, *.pem, id_rsa, secrets/…)  -> bloqueia
      - segredo de ALTA confianca nas linhas adicionadas do diff staged          -> bloqueia

    Usa a lib UNICA de deteccao (secret-patterns.ps1). Procura-a, em ordem:
      1. $PSScriptRoot/secret-patterns.ps1                       (copia vendorizada no scaffold — padrao)
      2. $env:USERPROFILE/.claude/hooks/lib/secret-patterns.ps1  (instalada pelo onboarding — fallback)
    A copia em .githooks/ é IDENTICA a canonica (templates/global-claude/hooks/lib/) — um teste
    anti-drift garante isso no repo do framework. Sem nenhuma das duas -> AVISA e NAO bloqueia
    (degradacao graciosa; o secret-guard do Claude + a managed policy seguem valendo).

    Só ALTA confianca bloqueia (baixo falso-positivo). Ruido medio fica para o hook "ask".
    Bypass consciente: git commit --no-verify.

    Compativel com Windows PowerShell 5.1+ e PowerShell 7+.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Carrega a lib unica de deteccao -----------------------------------------------------------
# $env:USERPROFILE só existe no Windows. No Linux/macOS ele é nulo, o Join-Path LANÇAVA e, com
# ErrorActionPreference=Stop, o pre-commit saía 1 — bloqueando TODO commit do projeto (medido no
# runner macos-15, 2026-09-10). $HOME existe nos dois (e no 5.1).
$userHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$libCandidates = @(
    (Join-Path $PSScriptRoot 'secret-patterns.ps1'),
    (Join-Path $userHome '.claude/hooks/lib/secret-patterns.ps1')
)
$lib = $libCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $lib) {
    Write-Host "[pre-commit] lib de deteccao de segredos nao encontrada — varredura PULADA." -ForegroundColor Yellow
    Write-Host "             (instale o onboarding ou copie secret-patterns.ps1 para .githooks/)" -ForegroundColor DarkGray
    exit 0
}
. $lib

# --- Coleta o que esta staged (read-only) ------------------------------------------------------
# Mesma lista do secret-scan.sh.
$script:TextExtension = 'txt md csv tsv log json jsonc yaml yml toml ini cfg conf config properties xml sql ps1 psm1 psd1 bat cmd vbs reg rc inf strings cs py js ts sh tf tfvars ipynb html' -split ' '

function Get-StagedFile {
    # -z: sem ele o git devolve "pasta\303\247/.env" entre aspas e o nome nao casa. R: renomear para .env.
    $files = & git diff --cached --name-only -z --diff-filter=ACMR 2>$null
    if ($LASTEXITCODE -ne 0) { return @() }
    return @((@($files) -join "`n") -split "`0" | Where-Object { $_ -and $_.Trim() -ne '' } | ForEach-Object { $_.Trim() })
}

function Get-StagedAddedLine {
    # As tres flags neutralizam config do usuario (color.ui=always, diff.external) que esconderia o '+'.
    $opts = @('diff', '--cached', '--unified=0', '--no-color', '--no-ext-diff', '--no-textconv')
    $d = & git @opts 2>$null
    if ($LASTEXITCODE -ne 0) { return '' }
    # Texto em UTF-16 (o `>` do Windows PowerShell grava assim) sai como "Binary files ... differ".
    # Reler como texto so' as extensoes de texto: imagem e audio ficam de fora.
    if (@(@($d) -match '^Binary files .* differ$').Count -gt 0) {
        $spec = @($script:TextExtension | ForEach-Object { ":(top,icase)*.$_" })
        $t = & git @opts --text -- @spec 2>$null
        if ($LASTEXITCODE -eq 0) { $d = @($d) + @(@($t) -replace "`0", '') }
    }
    # Filtro vetorizado (-match/-replace sobre o array): o laco linha a linha em PowerShell custava
    # 5,3 s numa cena de 14 MB; isto, 0,9 s (medido 2026-10-22). O @() segura o caso de uma linha so,
    # em que $d e string e -match devolveria bool.
    return ((@($d) -match '^\+(?!\+\+)') -replace '^\+', '') -join "`n"
}

# --- Avaliacao (PURA em relacao a saida: devolve os problemas, NAO decide o exit) ---------------
# O `exit` mora so no bloco de guard la embaixo. E de proposito: enquanto a decisao de bloqueio
# vivia solta no corpo do script, testar o hook exigia executa-lo, e ai o `exit 1` derrubava o
# host do Pester. Com a avaliacao numa funcao, o teste chama Get-SecretScanProblem e verifica a
# LISTA -- inclusive o caso que bloqueia, que e o que importa num hook de segredo.
function Get-SecretScanProblem {
    $problems = New-Object System.Collections.Generic.List[string]

    foreach ($f in (Get-StagedFile)) {
        if (Test-IsSecretFilePath $f) {
            $problems.Add("arquivo de segredo no commit: $f")
        }
    }

    $findings = Find-SecretMatch -Text (Get-StagedAddedLine) -MinConfidence 'High'
    foreach ($hit in $findings) {
        $problems.Add("$($hit.Pattern) detectado (amostra: $($hit.Sample))")
    }

    return @($problems)
}

function Write-SecretScanBlock {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Problem)

    Write-Host ''
    Write-Host '  COMMIT BLOQUEADO — possivel segredo no que esta staged:' -ForegroundColor Red
    foreach ($p in $Problem) { Write-Host "    - $p" -ForegroundColor Yellow }
    Write-Host ''
    Write-Host '  Remova/rotacione o segredo e refaca o stage. Se for falso-positivo:' -ForegroundColor DarkGray
    Write-Host '    git commit --no-verify   (pula a verificacao conscientemente)' -ForegroundColor DarkGray
    Write-Host ''
}

# --- Guard: roda o fluxo só quando NÃO dot-sourced (Pester faz `. secret-scan.ps1`) -------------
if ($MyInvocation.InvocationName -ne '.') {
    # O @() NAO e cosmetico: sob Set-StrictMode, uma lista VAZIA devolvida pela funcao nao emite
    # nada no pipeline e a variavel fica $null -- e $null.Count LANCA. Sem isto o hook explode no
    # caminho FELIZ (nada staged), que e justamente o que roda em todo commit.
    $problems = @(Get-SecretScanProblem)
    if ($problems.Count -eq 0) { exit 0 }
    Write-SecretScanBlock -Problem $problems
    exit 1
}
