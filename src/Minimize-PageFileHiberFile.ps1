#requires -version 5.1
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(16, 1048576)]
    [int]$PageFileInitialMb = 8192,

    [ValidateRange(16, 1048576)]
    [int]$PageFileMaximumMb = 10240,

    [ValidateSet('PreserveHibernateCapability', 'AllowReducedHiberfile')]
    [string]$HibernationMode = 'PreserveHibernateCapability',

    [switch]$EnableHibernateIfDisabled,

    [switch]$RebootNow
)

$ErrorActionPreference = 'Stop'

if ($PageFileInitialMb -gt $PageFileMaximumMb) {
    throw 'PageFileInitialMb cannot be greater than PageFileMaximumMb.'
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ProtectedSystemFileInfo {
    param([Parameter(Mandatory = $true)][string]$LiteralPath)

    $cmd = "dir /a `"$LiteralPath`" 2>nul"
    $raw = & "$env:ComSpec" /c $cmd
    $file = Get-Item -LiteralPath $LiteralPath -Force -ErrorAction SilentlyContinue
    $leaf = [regex]::Escape((Split-Path -Leaf $LiteralPath))
    $dirBytes = [int64]0
    foreach ($line in @($raw)) {
        if ($line -match "^\d{2}/\d{2}/\d{4}\s+\d{2}:\d{2}(?:\s+[AP]M)?\s+([0-9,]+)\s+$leaf$") {
            $dirBytes = [int64](($Matches[1]) -replace ',', '')
        }
    }
    $bytes = if ($file) { [int64]$file.Length } else { $dirBytes }

    [pscustomobject]@{
        Path = $LiteralPath
        Exists = [bool]($file -or $dirBytes -gt 0)
        Bytes = $bytes
        DirOutput = @($raw)
    }
}

function Get-CPageFileState {
    $memoryPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    $usage = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq 'C:\pagefile.sys' })
    $settings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq 'C:\pagefile.sys' })
    $pagingFiles = @((Get-ItemProperty -Path $memoryPath -Name PagingFiles -ErrorAction SilentlyContinue).PagingFiles)
    $matchingRegistry = @($pagingFiles | Where-Object { $_ -match '(?i)^c:\\pagefile\.sys(\s|$)' })
    $configuredMaximums = @()
    $configuredMaximums += @($settings | ForEach-Object { [int]$_.MaximumSize })
    $configuredMaximums += @($matchingRegistry |
        Where-Object { $_ -match '(?i)^c:\\pagefile\.sys\s+\d+\s+(\d+)' } |
        ForEach-Object { [int]$Matches[1] })
    $largestMaximum = if ($configuredMaximums.Count) { [int](@($configuredMaximums | Measure-Object -Maximum).Maximum) } else { 0 }
    $allocatedMb = @($usage | Measure-Object -Property AllocatedBaseSize -Sum).Sum
    if ($null -eq $allocatedMb) { $allocatedMb = 0 }

    [pscustomobject]@{
        AutomaticManagedPagefile = [bool]$computer.AutomaticManagedPagefile
        CPageFileUsage = @($usage | Select-Object Name, AllocatedBaseSize, CurrentUsage, PeakUsage)
        CPageFileSetting = @($settings | Select-Object Name, InitialSize, MaximumSize)
        RegistryPagingFiles = @($pagingFiles)
        MatchingCRegistryEntries = @($matchingRegistry)
        LargestConfiguredMaximumMb = $largestMaximum
        LiveCPageFileAllocatedMb = [int]$allocatedMb
        File = Get-ProtectedSystemFileInfo -LiteralPath 'C:\pagefile.sys'
    }
}

function Get-HibernationState {
    $powercfgA = @(& powercfg.exe /a 2>&1)
    $hiberFile = Get-ProtectedSystemFileInfo -LiteralPath 'C:\hiberfil.sys'
    $disabled = [bool]($powercfgA -match 'Hibernation has not been enabled')
    $available = -not $disabled -and -not [bool]($powercfgA -match 'Hibernate[\s\S]*not available')

    [pscustomobject]@{
        PowerCfgA = $powercfgA
        Disabled = $disabled
        HibernateAvailable = $available
        File = $hiberFile
    }
}

function Set-CPageFileCap {
    param(
        [Parameter(Mandatory = $true)][int]$InitialMb,
        [Parameter(Mandatory = $true)][int]$MaximumMb
    )

    $memoryPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($computer.AutomaticManagedPagefile) {
        Set-CimInstance -InputObject $computer -Property @{ AutomaticManagedPagefile = $false } | Out-Null
    }

    $existingPagingFiles = @((Get-ItemProperty -Path $memoryPath -Name PagingFiles -ErrorAction SilentlyContinue).PagingFiles)
    $keptPagingFiles = @($existingPagingFiles | Where-Object {
        $_ -and
        $_.Trim() -and
        ($_ -match '(?i)^[a-z]:\\') -and
        ($_ -notmatch '(?i)^c:\\pagefile\.sys(\s|$)')
    })
    $cappedCPageFile = "C:\pagefile.sys $InitialMb $MaximumMb"
    New-ItemProperty -Path $memoryPath -Name PagingFiles -PropertyType MultiString -Value @(@($cappedCPageFile) + $keptPagingFiles) -Force | Out-Null

    $cSettings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq 'C:\pagefile.sys' })
    foreach ($setting in $cSettings) {
        Set-CimInstance -InputObject $setting -Property @{
            InitialSize = [uint32]$InitialMb
            MaximumSize = [uint32]$MaximumMb
        } | Out-Null
    }
}

function Set-HiberfileMinimumSafe {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$BeforeState,
        [Parameter(Mandatory = $true)][string]$Mode,
        [switch]$EnableIfDisabled
    )

    $actions = New-Object System.Collections.Generic.List[string]
    if ($BeforeState.Disabled -and -not $EnableIfDisabled) {
        $actions.Add('hibernate-disabled-preserved-zero-file-state')
        return @($actions)
    }

    if ($BeforeState.Disabled -and $EnableIfDisabled) {
        & powercfg.exe /hibernate on | Out-Null
        $actions.Add('hibernate-enabled')
    }

    if ($Mode -eq 'AllowReducedHiberfile') {
        & powercfg.exe /hibernate /type reduced | Out-Null
        $actions.Add('hiberfile-type-reduced')
    }
    else {
        & powercfg.exe /hibernate /type full | Out-Null
        & powercfg.exe /hibernate /size 40 | Out-Null
        $actions.Add('hiberfile-type-full')
        $actions.Add('hiberfile-size-40-percent')
    }

    return @($actions)
}

if (-not (Test-IsAdministrator)) {
    throw 'Run this tool elevated. Pagefile and hibernation configuration requires administrator rights.'
}

$started = Get-Date
$beforePageFile = Get-CPageFileState
$beforeHibernate = Get-HibernationState

if ($PSCmdlet.ShouldProcess('C: pagefile', "cap at $PageFileInitialMb-$PageFileMaximumMb MB")) {
    Set-CPageFileCap -InitialMb $PageFileInitialMb -MaximumMb $PageFileMaximumMb
}

$hibernateActions = @()
if ($PSCmdlet.ShouldProcess('C: hiberfil.sys', "minimize safely using mode $HibernationMode")) {
    $hibernateActions = @(Set-HiberfileMinimumSafe -BeforeState $beforeHibernate -Mode $HibernationMode -EnableIfDisabled:$EnableHibernateIfDisabled)
}

$afterPageFile = Get-CPageFileState
$afterHibernate = Get-HibernationState
$pageFileConfiguredOk = -not $afterPageFile.AutomaticManagedPagefile -and
    $afterPageFile.MatchingCRegistryEntries.Count -gt 0 -and
    $afterPageFile.LargestConfiguredMaximumMb -le $PageFileMaximumMb
$pageFileLiveOk = $afterPageFile.LiveCPageFileAllocatedMb -le $PageFileMaximumMb
$hiberOk = $true
if ($beforeHibernate.Disabled -and -not $EnableHibernateIfDisabled) {
    $hiberOk = $afterHibernate.Disabled -and $afterHibernate.File.Bytes -eq 0
}
elseif ($HibernationMode -eq 'PreserveHibernateCapability') {
    $hiberOk = -not $afterHibernate.Disabled -and $afterHibernate.File.Bytes -gt 0
}
else {
    $hiberOk = -not $afterHibernate.Disabled
}

$result = [pscustomobject]@{
    ScriptPath = $PSCommandPath
    Started = $started.ToString('o')
    Finished = (Get-Date).ToString('o')
    PageFileInitialMb = $PageFileInitialMb
    PageFileMaximumMb = $PageFileMaximumMb
    HibernationMode = $HibernationMode
    EnableHibernateIfDisabled = [bool]$EnableHibernateIfDisabled
    BeforePageFile = $beforePageFile
    AfterPageFile = $afterPageFile
    BeforeHibernate = $beforeHibernate
    AfterHibernate = $afterHibernate
    HibernateActions = @($hibernateActions)
    PageFileConfiguredAtOrBelowLimit = [bool]$pageFileConfiguredOk
    PageFileLiveAtOrBelowLimit = [bool]$pageFileLiveOk
    HibernationMinimizedSafely = [bool]$hiberOk
    RebootRequiredForLivePageFileShrink = [bool](-not $pageFileLiveOk)
    RebootNowRequested = [bool]$RebootNow
}

$result | ConvertTo-Json -Depth 10

if (-not $pageFileConfiguredOk) {
    throw "Failed to configure C: pagefile at or below $PageFileMaximumMb MB."
}
if (-not $hiberOk) {
    throw 'Failed to minimize hibernation file safely.'
}

if ($RebootNow) {
    Restart-Computer -Force
}
