param(
	[switch]$SkipScheduledTaskRegistration,

	[ValidateRange(5, 1440)]
	[int]$RefreshIntervalMinutes = 60,

	[string]$TaskName = 'PowerBGInfo Refresh',

	[switch]$SkipModuleInstall
)

# Ensure PowerShell can negotiate modern TLS when talking to PSGallery.
function Enable-Tls12 {
	[CmdletBinding()]
	param()

	$securityProtocolType = [System.Net.SecurityProtocolType]
	[System.Net.ServicePointManager]::SecurityProtocol =
		[System.Net.ServicePointManager]::SecurityProtocol -bor
		$securityProtocolType::Tls12
}

# Install NuGet only when it is missing so module installation works on clean hosts.
function Install-NuGetProvider {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[bool]$IsAdministrator
	)

	$provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue
	if ($provider) {
		return
	}

	$scope = if ($IsAdministrator) { 'AllUsers' } else { 'CurrentUser' }
	Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Force -Scope $scope | Out-Null
}

# Scheduled task registration and machine-wide wallpaper changes need elevation.
function Test-IsAdministrator {
	[CmdletBinding()]
	param()

	$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
	$currentPrincipal = [Security.Principal.WindowsPrincipal]::new($currentIdentity)

	return $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Import the PowerBGInfo module, installing it first unless the caller explicitly disables that.
function Install-PowerBGInfoModule {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[bool]$IsAdministrator,

		[Parameter(Mandatory)]
		[bool]$SkipInstall
	)

	Enable-Tls12

	$module = Get-Module -ListAvailable -Name PowerBGInfo | Sort-Object Version -Descending | Select-Object -First 1
	if (-not $module) {
		if ($SkipInstall) {
			throw 'PowerBGInfo is not installed and -SkipModuleInstall was specified.'
		}

		Install-NuGetProvider -IsAdministrator $IsAdministrator

		$gallery = Get-PSRepository -Name 'PSGallery' -ErrorAction SilentlyContinue
		if ($gallery -and $gallery.InstallationPolicy -ne 'Trusted') {
			Set-PSRepository -Name 'PSGallery' -InstallationPolicy Trusted
		}

		$scope = if ($IsAdministrator) { 'AllUsers' } else { 'CurrentUser' }
		Install-Module -Name PowerBGInfo -Scope $scope -Repository PSGallery -Force -AllowClobber -Confirm:$false
	}

	Import-Module PowerBGInfo -Force
}

# Keep all generated assets under ProgramData so scheduled task runs have a stable shared location.
function Get-PowerBGInfoConfigurationDirectory {
	[CmdletBinding()]
	param()

	return Join-Path -Path $env:ProgramData -ChildPath 'PowerBGInfo'
}

# Use a persistent base image that PowerBGInfo can render onto repeatedly.
function Get-PowerBGInfoBaseWallpaperPath {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	return Join-Path -Path $ConfigurationDirectory -ChildPath 'BaseWallpaper.png'
}

# Reuse the current wallpaper when possible, otherwise generate a plain fallback image.
function Initialize-PowerBGInfoBaseWallpaper {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	if (-not (Test-Path -Path $ConfigurationDirectory)) {
		New-Item -Path $ConfigurationDirectory -ItemType Directory -Force | Out-Null
	}

	$baseWallpaperPath = Get-PowerBGInfoBaseWallpaperPath -ConfigurationDirectory $ConfigurationDirectory
	if (Test-Path -Path $baseWallpaperPath) {
		return $baseWallpaperPath
	}

	$currentWallpaperPath = $null
	try {
		$currentWallpaperPath = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallPaper -ErrorAction Stop).WallPaper
	}
	catch {
		Write-Verbose ("Unable to read the current wallpaper path from the user profile: {0}" -f $_.Exception.Message)
	}

	if ($currentWallpaperPath -and (Test-Path -Path $currentWallpaperPath)) {
		Copy-Item -Path $currentWallpaperPath -Destination $baseWallpaperPath -Force
		return $baseWallpaperPath
	}

	# Fall back to a plain image so the overlay still works on systems without a usable wallpaper path.
	Add-Type -AssemblyName System.Windows.Forms
	Add-Type -AssemblyName System.Drawing

	$virtualScreen = [System.Windows.Forms.SystemInformation]::VirtualScreen
	$bitmap = New-Object System.Drawing.Bitmap $virtualScreen.Width, $virtualScreen.Height
	$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
	$graphics.Clear([System.Drawing.Color]::Black)
	$bitmap.Save($baseWallpaperPath, [System.Drawing.Imaging.ImageFormat]::Png)
	$graphics.Dispose()
	$bitmap.Dispose()

	return $baseWallpaperPath
}

# Copy the script to ProgramData so scheduled task execution does not depend on the original checkout path.
function Publish-PowerBGInfoScript {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ScriptPath,

		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	$resolvedScriptPath = (Resolve-Path -Path $ScriptPath -ErrorAction Stop).ProviderPath
	$scriptFileName = Split-Path -Path $resolvedScriptPath -Leaf
	$publishedScriptPath = Join-Path -Path $ConfigurationDirectory -ChildPath $scriptFileName

	if (-not (Test-Path -Path $ConfigurationDirectory)) {
		New-Item -Path $ConfigurationDirectory -ItemType Directory -Force | Out-Null
	}

	if ([string]::Equals($resolvedScriptPath, $publishedScriptPath, [System.StringComparison]::OrdinalIgnoreCase)) {
		return $publishedScriptPath
	}

	Copy-Item -Path $resolvedScriptPath -Destination $publishedScriptPath -Force

	return $publishedScriptPath
}

# When running from a script file, resolve and publish the path used by the scheduled task.
function Resolve-PowerBGInfoScriptPath {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	if ($PSCommandPath) {
		return Publish-PowerBGInfoScript -ScriptPath $PSCommandPath -ConfigurationDirectory $ConfigurationDirectory
	}

	return $null
}

# Create the scheduled task that reapplies the overlay after startup, logon, and on a timer.
function Register-PowerBGInfoScheduledTask {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ScriptPath,

		[Parameter(Mandatory)]
		[string]$TaskName,

		[Parameter(Mandatory)]
		[int]$RefreshIntervalMinutes,

		[Parameter(Mandatory)]
		[bool]$IsAdministrator,

		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	if (-not $IsAdministrator) {
		throw 'Registering the scheduled task requires running this script as Administrator.'
	}

	$publishedScriptPath = Publish-PowerBGInfoScript -ScriptPath $ScriptPath -ConfigurationDirectory $ConfigurationDirectory
	$hostProcessPath = (Get-Process -Id $PID -ErrorAction Stop).Path
	$taskArguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $publishedScriptPath

	# Use the current PowerShell host path so the task matches the shell used to install it.
	$taskAction = New-ScheduledTaskAction -Execute $hostProcessPath -Argument $taskArguments
	$taskTriggers = @(
		New-ScheduledTaskTrigger -AtStartup
		New-ScheduledTaskTrigger -AtLogOn
		New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $RefreshIntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
	)
	$taskPrincipal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Users' -RunLevel Limited
	$taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

	$registeredTask = Register-ScheduledTask -TaskName $TaskName -Action $taskAction -Trigger $taskTriggers -Principal $taskPrincipal -Settings $taskSettings -Description 'Refreshes and reapplies the PowerBGInfo wallpaper overlay.' -Force

	[pscustomobject]@{
		TaskName = $registeredTask.TaskName
		TaskPath = $registeredTask.TaskPath
		ScriptPath = $publishedScriptPath
		RefreshIntervalMinutes = $RefreshIntervalMinutes
	}
}

function Test-PowerBGInfoScheduledTaskRegistration {
	[CmdletBinding()]
	[OutputType([bool])]
	param(
		[Parameter(Mandatory)]
		[Microsoft.Management.Infrastructure.CimInstance]$ScheduledTask,

		[Parameter(Mandatory)]
		[string]$HostProcessPath,

		[Parameter(Mandatory)]
		[string]$TaskArguments
	)

	$hasExpectedAction = $false
	foreach ($action in $ScheduledTask.Actions) {
		if ($action.Execute -eq $HostProcessPath -and $action.Arguments -eq $TaskArguments) {
			$hasExpectedAction = $true
			break
		}
	}

	if (-not $hasExpectedAction) {
		return $false
	}

	$principal = $ScheduledTask.Principal
	if ($null -eq $principal) {
		return $false
	}

	$principalGroupId = [string]$principal.GroupId
	$principalRunLevel = [string]$principal.RunLevel
	$principalLogonType = [string]$principal.LogonType

	return ($principalGroupId -eq 'Users' -or $principalGroupId -eq 'BUILTIN\Users') -and $principalRunLevel -eq 'Limited' -and $principalLogonType -eq 'Group'
}

# Update the task only when the current registration does not already point at this script and arguments.
function Sync-PowerBGInfoScheduledTask {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[string]$ScriptPath,

		[Parameter(Mandatory)]
		[string]$TaskName,

		[Parameter(Mandatory)]
		[int]$RefreshIntervalMinutes,

		[Parameter(Mandatory)]
		[bool]$IsAdministrator,

		[Parameter(Mandatory)]
		[string]$ConfigurationDirectory
	)

	$publishedScriptPath = Publish-PowerBGInfoScript -ScriptPath $ScriptPath -ConfigurationDirectory $ConfigurationDirectory

	if (-not $IsAdministrator) {
		return [pscustomobject]@{
			Changed = $false
			Skipped = $true
			Reason = 'NotAdministrator'
			TaskName = $TaskName
			TaskPath = '\'
			ScriptPath = $publishedScriptPath
		}
	}

	$hostProcessPath = (Get-Process -Id $PID -ErrorAction Stop).Path
	$taskArguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $publishedScriptPath
	$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

	if ($existingTask -and (Test-PowerBGInfoScheduledTaskRegistration -ScheduledTask $existingTask -HostProcessPath $hostProcessPath -TaskArguments $taskArguments)) {
		return [pscustomobject]@{
			Changed = $false
			Skipped = $false
			Reason = 'AlreadyRegistered'
			TaskName = $existingTask.TaskName
			TaskPath = $existingTask.TaskPath
			ScriptPath = $publishedScriptPath
		}
		}

	$registeredTask = Register-PowerBGInfoScheduledTask -ScriptPath $publishedScriptPath -TaskName $TaskName -RefreshIntervalMinutes $RefreshIntervalMinutes -IsAdministrator $IsAdministrator -ConfigurationDirectory $ConfigurationDirectory

	[pscustomobject]@{
		Changed = $true
		Skipped = $false
		Reason = if ($existingTask) { 'Updated' } else { 'Created' }
		TaskName = $registeredTask.TaskName
		TaskPath = $registeredTask.TaskPath
		ScriptPath = $registeredTask.ScriptPath
	}
}

function Start-PowerBGInfoScheduledTask {
	[CmdletBinding(SupportsShouldProcess)]
	[OutputType([bool])]
	param(
		[Parameter(Mandatory)]
		[string]$TaskName
	)

	if (-not $PSCmdlet.ShouldProcess($TaskName, 'Start scheduled task')) {
		return $false
	}

	try {
		Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
		return $true
	}
	catch {
		Write-Verbose ("Unable to start scheduled task '{0}' immediately: {1}" -f $TaskName, $_.Exception.Message)
		return $false
	}
}

# Query Azure IMDS when available so Azure-specific fields can be shown without external dependencies.
function Get-AzureInstanceDetail {
	[CmdletBinding()]
	param()

	try {
		$headers = @{ Metadata = 'true' }
		$versionsResponse = Invoke-RestMethod -Headers $headers -Method Get -Proxy $null -TimeoutSec 5 -Uri 'http://169.254.169.254/metadata/versions'
		$apiVersion = $versionsResponse.apiVersions | Sort-Object -Descending | Select-Object -First 1

		if (-not $apiVersion) {
			return $null
		}

		return Invoke-RestMethod -Headers $headers -Method Get -Proxy $null -TimeoutSec 5 -Uri "http://169.254.169.254/metadata/instance?api-version=$apiVersion"
	}
	catch {
		return $null
	}
}

# Infer the hosting platform from Azure metadata first, then from common virtualization signatures.
function Get-PlatformInfo {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory)]
		[Microsoft.Management.Infrastructure.CimInstance]$ComputerSystem,

		[Parameter()]
		[object]$AzureInstance
	)

	$manufacturer = [string]$ComputerSystem.Manufacturer
	$model = [string]$ComputerSystem.Model
	$environment = 'Physical'

	if ($null -ne $AzureInstance -and $null -ne $AzureInstance.compute -and $null -ne $AzureInstance.compute.azEnvironment) {
		$environment = 'Azure'
	}
	elseif ($manufacturer -match 'VMware' -or $model -like 'VMware*') {
		$environment = 'VMware'
	}
	elseif ($manufacturer -eq 'Microsoft Corporation' -and $model -match '^Virtual Machine') {
		$environment = 'Hyper-V'
	}
	elseif ($manufacturer -match 'Xen|Amazon' -or $model -match 'HVM domU|EC2') {
		$environment = 'AWS'
	}
	elseif ($manufacturer -match 'Google' -or $model -match 'Google') {
		$environment = 'GCP'
	}
	elseif ($manufacturer -match 'innotek|Oracle' -or $model -match 'VirtualBox') {
		$environment = 'VirtualBox'
	}
	elseif ($manufacturer -match 'QEMU|KVM' -or $model -match 'KVM|QEMU') {
		$environment = 'KVM'
	}
	elseif ($model -match 'Virtual|VM') {
		$environment = 'Virtual Machine'
	}

	[pscustomobject]@{
		Environment  = $environment
		Manufacturer = if ($manufacturer) { $manufacturer } else { 'Unknown' }
		Model        = if ($model) { $model } else { 'Unknown' }
	}
}

# Prefer the primary routable IPv4 address and fall back to older WMI-compatible discovery if needed.
function Get-PrimaryIPv4Address {
	[CmdletBinding()]
	[OutputType([string])]
	param()

	try {
		$ipAddress = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
			Where-Object {
				$_.IPAddress -notlike '169.254.*' -and
				$_.IPAddress -ne '127.0.0.1' -and
				$_.PrefixOrigin -ne 'WellKnown'
			} |
			Sort-Object SkipAsSource, InterfaceMetric |
			Select-Object -ExpandProperty IPAddress -First 1

		if ($ipAddress) {
			return [string]$ipAddress
		}
	}
	catch {
		Write-Verbose ("Get-NetIPAddress lookup failed, falling back to CIM network adapter data: {0}" -f $_.Exception.Message)
	}

	try {
		$adapterConfig = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = True' |
			Where-Object { $_.IPAddress } |
			ForEach-Object { $_.IPAddress } |
			Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notlike '169.254.*' -and $_ -ne '127.0.0.1' } |
			Select-Object -First 1

		if ($adapterConfig) {
			return [string]$adapterConfig
		}
	}
	catch {
		Write-Verbose ("CIM network adapter lookup failed while resolving the primary IPv4 address: {0}" -f $_.Exception.Message)
	}

	return 'N/A'
}

# Normalise empty or null inventory values so the wallpaper always renders a readable placeholder.
function Get-BGInfoDisplayValue {
	[CmdletBinding()]
	param(
		[AllowNull()]
		[AllowEmptyString()]
		[object]$Value,

		[string]$Fallback = 'N/A'
	)

	if ($null -eq $Value) {
		return $Fallback
	}

	$stringValue = [string]$Value
	if ([string]::IsNullOrWhiteSpace($stringValue)) {
		return $Fallback
	}

	return $stringValue
}

# Gather the small inventory surface that is rendered onto the wallpaper.
function Get-InventoryData {
	[CmdletBinding()]
	param()
	$computerSystem = Get-CimInstance -ClassName Win32_ComputerSystem
	$operatingSystem = Get-CimInstance -ClassName Win32_OperatingSystem
	$azureInstance = Get-AzureInstanceDetail
	$platformInfo = Get-PlatformInfo -ComputerSystem $computerSystem -AzureInstance $azureInstance

	$lastBoot = [datetime]$operatingSystem.LastBootUpTime
	$azureCompute = if ($azureInstance) { $azureInstance.compute } else { $null }

	[pscustomobject]([ordered]@{
		LastReboot           = $lastBoot.ToString('yyyy-MM-dd HH:mm:ss zzz')
		IPAddress            = Get-PrimaryIPv4Address
		Platform             = $platformInfo.Environment
		PlatformManufacturer = $platformInfo.Manufacturer
		PlatformModel        = $platformInfo.Model
		AzureSubscriptionId  = if ($azureCompute) { [string]$azureCompute.subscriptionId } else { $null }
		AzureLocation        = if ($azureCompute) { [string]$azureCompute.location } else { $null }
		AzureResourceGroup   = if ($azureCompute) { [string]$azureCompute.resourceGroupName } else { $null }
		AzureVmSize          = if ($azureCompute) { [string]$azureCompute.vmSize } else { $null }
	})
}

# Main flow: prepare local assets, ensure the module is available, then refresh the wallpaper overlay.
$isAdministrator = Test-IsAdministrator
$isSystemContext = [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
$configurationDirectory = Get-PowerBGInfoConfigurationDirectory
$baseWallpaperPath = Initialize-PowerBGInfoBaseWallpaper -ConfigurationDirectory $configurationDirectory
$publishedScriptPath = Resolve-PowerBGInfoScriptPath -ConfigurationDirectory $configurationDirectory
Install-PowerBGInfoModule -IsAdministrator $isAdministrator -SkipInstall ([bool]$SkipModuleInstall)

if (-not $SkipScheduledTaskRegistration) {
	if (-not $publishedScriptPath) {
		throw 'Unable to resolve the current script path for scheduled task registration.'
	}

	# Keep the background refreshed after the initial interactive run.
	$scheduledTask = Sync-PowerBGInfoScheduledTask -ScriptPath $publishedScriptPath -TaskName $TaskName -RefreshIntervalMinutes $RefreshIntervalMinutes -IsAdministrator $isAdministrator -ConfigurationDirectory $configurationDirectory
	if ($scheduledTask.Changed) {
		Write-Output ("Scheduled task '{0}' {1} at '{2}' using script '{3}'." -f $scheduledTask.TaskName, $scheduledTask.Reason.ToLowerInvariant(), $scheduledTask.TaskPath, $scheduledTask.ScriptPath)
	}
}

$inventory = Get-InventoryData

# Use cool-neutral labels and warm values so the inventory block stays readable on blue wallpapers.
$bgInfoParameters = @{
	MonitorIndex = 0
	ConfigurationDirectory = $configurationDirectory
	FilePath = $baseWallpaperPath
	OutputFileName = 'PowerBGInfo-Wallpaper.png'
	BackgroundColor = 'Black'
	Color = '#D9DEE7'
	ValueColor = '#FFF4CC'
	FontSize = 22
	ValueFontSize = 20
	TextPosition = 'MiddleRight'
	WallpaperFit = 'Fill'
}

New-BGInfo {
	# Keep the hostname as the strongest accent so it anchors the block visually.
	New-BGInfoValue -BuiltinValue Hostname -Color '#FFD166' -FontSize 34
	New-BGInfoValue -BuiltinValue OSName -Name 'OS'
	New-BGInfoValue -Name 'IP Address' -Value (Get-BGInfoDisplayValue $inventory.IPAddress)
	New-BGInfoValue -Name 'Platform' -Value (Get-BGInfoDisplayValue $inventory.Platform)
	New-BGInfoValue -Name 'Subscription ID' -Value (Get-BGInfoDisplayValue $inventory.AzureSubscriptionId)
	New-BGInfoValue -Name 'Location' -Value (Get-BGInfoDisplayValue $inventory.AzureLocation)
	New-BGInfoValue -Name 'Resource Group' -Value (Get-BGInfoDisplayValue $inventory.AzureResourceGroup)
	New-BGInfoValue -Name 'VM Size' -Value (Get-BGInfoDisplayValue $inventory.AzureVmSize)
	New-BGInfoValue -Name 'Last Reboot' -Value (Get-BGInfoDisplayValue $inventory.LastReboot)
} @bgInfoParameters

if (-not $SkipScheduledTaskRegistration -and $scheduledTask -and -not $scheduledTask.Skipped -and ($scheduledTask.Changed -or $isSystemContext)) {
	Start-PowerBGInfoScheduledTask -TaskName $scheduledTask.TaskName -Confirm:$false | Out-Null
}
