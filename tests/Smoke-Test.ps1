#requires -version 5.1
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$script = Join-Path $root 'src\Minimize-PageFileHiberFile.ps1'
$exe = Join-Path $root 'bin\PagefileHiberfileMinimizer.exe'

$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$errors)
if ($errors) {
    $errors | Format-List | Out-String | Write-Error
}
if (-not (Test-Path -LiteralPath $exe)) {
    throw "Missing executable: $exe"
}
$item = Get-Item -LiteralPath $exe
if ($item.Length -le 0) {
    throw "Executable is empty: $exe"
}

'SMOKE_TEST_PASS'
