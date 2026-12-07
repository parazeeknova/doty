[CmdletBinding()]
param(
    [string] $ReportPath = "$env:ProgramData\Apostrophe\windows-vm-profile.json"
)

$ErrorActionPreference = 'Stop'
$identifier = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identifier)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run the Apostrophe Windows VM profile as an administrator.'
}

$profileSettings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'profile.json') -Raw | ConvertFrom-Json
$report = [ordered] @{
    RemovedApps = @()
    DeprovisionedApps = @()
    DisabledServices = @()
    WidgetsAllowed = $null
    UpdatePolicy = @{}
    FirmwareDriver = $null
    Drivers = @()
    DeviceProblems = @()
    Errors = @()
}

if ($profileSettings.disableWindowsUpdate) {
    $updateKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $automaticKey = Join-Path $updateKey 'AU'
    foreach ($key in @($updateKey, $automaticKey)) {
        if (!(Test-Path -LiteralPath $key)) {
            New-Item -Path $key | Out-Null
        }
    }
    New-ItemProperty -Path $automaticKey -Name NoAutoUpdate -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $updateKey -Name SetDisableUXWUAccess -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $updateKey -Name ExcludeWUDriversInQualityUpdate -PropertyType DWord -Value 1 -Force | Out-Null
    $report.UpdatePolicy = @{
        NoAutoUpdate = Get-ItemPropertyValue -Path $automaticKey -Name NoAutoUpdate
        SetDisableUXWUAccess = Get-ItemPropertyValue -Path $updateKey -Name SetDisableUXWUAccess
        ExcludeWUDriversInQualityUpdate = Get-ItemPropertyValue -Path $updateKey -Name ExcludeWUDriversInQualityUpdate
    }
}

if ($profileSettings.trimGuest) {
    $widgetsKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'
    if (!(Test-Path -LiteralPath $widgetsKey)) {
        New-Item -Path $widgetsKey | Out-Null
    }
    New-ItemProperty -Path $widgetsKey -Name AllowNewsAndInterests -PropertyType DWord -Value 0 -Force | Out-Null
    $report.WidgetsAllowed = Get-ItemPropertyValue -Path $widgetsKey -Name AllowNewsAndInterests

    # The local desktop profile does not use Xbox, offline maps, phone pairing,
    # retail demos, Internet media sharing, or Insider enrollment.
    $services = @(
        'DiagTrack', 'dmwappushservice', 'Fax', 'MapsBroker', 'PhoneSvc',
        'RetailDemo', 'WalletService', 'wisvc', 'WMPNetworkSvc',
        'XboxGipSvc', 'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc'
    )
    foreach ($name in $services) {
        $service = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($null -eq $service) {
            continue
        }
        try {
            Set-Service -Name $name -StartupType Disabled
            if ($service.Status -ne 'Stopped') {
                Stop-Service -Name $name
            }
            $service.Refresh()
            $report.DisabledServices += [ordered] @{
                Name = $service.Name
                StartType = $service.StartType.ToString()
                Status = $service.Status.ToString()
            }
        }
        catch {
            $report.Errors += "Service ${name}: $($_.Exception.Message)"
        }
    }

    # Exact package names keep shared runtimes and the Windows shell out of scope.
    $apps = @(
        'Clipchamp.Clipchamp', 'Microsoft.BingNews', 'Microsoft.BingWeather',
        'Microsoft.GamingApp', 'Microsoft.GetHelp', 'Microsoft.Getstarted',
        'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.MixedReality.Portal',
        'Microsoft.People', 'Microsoft.SkypeApp', 'Microsoft.Windows.DevHome',
        'Microsoft.WindowsFeedbackHub', 'Microsoft.WindowsMaps',
        'Microsoft.Xbox.TCUI', 'Microsoft.XboxApp', 'Microsoft.XboxGameOverlay',
        'Microsoft.XboxGamingOverlay', 'Microsoft.XboxIdentityProvider',
        'Microsoft.XboxSpeechToTextOverlay', 'Microsoft.YourPhone',
        'Microsoft.ZuneMusic', 'Microsoft.ZuneVideo'
    )

    try {
        $provisioned = Get-AppxProvisionedPackage -Online |
            Where-Object { $_.DisplayName -in $apps }
        foreach ($package in $provisioned) {
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $package.PackageName | Out-Null
                $report.DeprovisionedApps += $package.DisplayName
            }
            catch {
                $report.Errors += "Provisioned app $($package.DisplayName): $($_.Exception.Message)"
            }
        }
        $installed = Get-AppxPackage -AllUsers | Where-Object { $_.Name -in $apps }
        foreach ($package in $installed) {
            if ($package.NonRemovable) {
                continue
            }
            try {
                Remove-AppxPackage -AllUsers -Package $package.PackageFullName
                $report.RemovedApps += $package.Name
            }
            catch {
                $report.Errors += "Installed app $($package.Name): $($_.Exception.Message)"
            }
        }
    }
    catch {
        $report.Errors += "App inventory: $($_.Exception.Message)"
    }
}

$firmwareInf = Join-Path $PSScriptRoot 'qemufwcfg\qemufwcfg.inf'
if (Test-Path -LiteralPath $firmwareInf) {
    try {
        $firmwareDevice = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'ACPI\QEMU0002\*' }
        if ($firmwareDevice -and $firmwareDevice.Status -ne 'OK') {
            $installOutput = & pnputil.exe /add-driver $firmwareInf /install 2>&1
            if ($LASTEXITCODE -notin @(0, 3010)) {
                throw ($installOutput -join ' ')
            }
            $report.FirmwareDriver = 'Installed the signed QEMU firmware configuration INF.'
        }
    }
    catch {
        $report.Errors += "QEMU firmware driver: $($_.Exception.Message)"
    }
}

try {
    $report.Drivers = @(
        Get-CimInstance Win32_PnPSignedDriver |
            Where-Object {
                $_.DeviceID -like 'PCI\VEN_1AF4*' -or
                $_.DeviceID -like 'ACPI\QEMU0002\*' -or
                $_.DeviceClass -eq 'DISPLAY'
            } |
            Select-Object DeviceName, DeviceClass, DriverProviderName, DriverVersion, InfName, IsSigned
    )
    $report.DeviceProblems = @(
        Get-CimInstance Win32_PnPEntity |
            Where-Object { $_.Present -and $_.ConfigManagerErrorCode -ne 0 } |
            Select-Object Name, PNPClass, HardwareID, ConfigManagerErrorCode
    )
}
catch {
    $report.Errors += "Driver inventory: $($_.Exception.Message)"
}

$parent = Split-Path -Parent $ReportPath
if ($parent) {
    New-Item -Path $parent -ItemType Directory -Force | Out-Null
}
$report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
if ($report.Errors.Count -ne 0) {
    throw "Some guest profile operations failed. See $ReportPath."
}
