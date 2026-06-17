# PowerBGInfo

Applies a BGInfo-style wallpaper overlay on Windows by using the PowerShell `PowerBGInfo` module and a local refresh script.

The script captures or creates a base wallpaper, overlays system details onto it, and can register a scheduled task so the wallpaper stays current after startup, logon, and on a recurring interval.

## What It Displays

The generated wallpaper includes:

- Hostname
- Operating system name
- Primary IPv4 address
- Platform type such as Physical, Azure, VMware, Hyper-V, AWS, GCP, VirtualBox, or KVM
- Azure subscription ID, location, resource group, and VM size when Azure instance metadata is available
- Last reboot time

## Requirements

- Windows PowerShell with access to scheduled task cmdlets and CIM/WMI
- Internet access to PSGallery on first run if the `PowerBGInfo` module is not already installed
- Administrator rights if you want the script to register or update the scheduled task

## Script

Run [Apply-PowerBGInfo.ps1](c:/Users/Paul.Martin/Scripts/Wavenetuk/PowerBGInfo/Apply-PowerBGInfo.ps1) to install or import the module, generate the wallpaper, and optionally register the refresh task.

### Basic usage

```powershell
.\Apply-PowerBGInfo.ps1
```

### Common examples

Run once without touching the scheduled task:

```powershell
.\Apply-PowerBGInfo.ps1 -SkipScheduledTaskRegistration
```

Register or update the scheduled task to refresh every 30 minutes:

```powershell
.\Apply-PowerBGInfo.ps1 -RefreshIntervalMinutes 30
```

Use a custom scheduled task name:

```powershell
.\Apply-PowerBGInfo.ps1 -TaskName 'Desktop Inventory Refresh'
```

Use an already installed module and fail if it is missing:

```powershell
.\Apply-PowerBGInfo.ps1 -SkipModuleInstall
```

## Parameters

### `-SkipScheduledTaskRegistration`

Skips creation or update of the scheduled task and only applies the wallpaper for the current run.

### `-RefreshIntervalMinutes`

Sets the repeating refresh interval for the scheduled task. Valid range: `5` to `1440`. Default: `60`.

### `-TaskName`

Sets the scheduled task name. Default: `PowerBGInfo Refresh`.

### `-SkipModuleInstall`

Prevents automatic installation of the `PowerBGInfo` module. If the module is missing, the script exits with an error.

## How It Works

1. Ensures TLS 1.2 is enabled for PSGallery access.
2. Installs the NuGet provider and `PowerBGInfo` module when needed.
3. Creates or reuses `C:\ProgramData\PowerBGInfo`.
4. Copies the current wallpaper to `BaseWallpaper.png`, or creates a black image if no wallpaper can be resolved.
5. Copies the script into the configuration directory so the scheduled task can run a stable path.
6. Registers a scheduled task for logged-on members of the local `Users` group at startup, at logon, and on a repeating interval unless that step is skipped.
7. Builds the wallpaper overlay and applies it.
8. When the installer itself runs as `SYSTEM`, starts the scheduled task once so the current interactive user can receive the overlay immediately.

## Files and Output

The script stores its working files under `C:\ProgramData\PowerBGInfo`:

- `BaseWallpaper.png`
- `Apply-PowerBGInfo.ps1`
- `PowerBGInfo-Wallpaper.png`

## Notes

- If you run the script without elevation, wallpaper generation still works, but scheduled task registration is skipped.
- If you deploy the script as `SYSTEM`, the scheduled task is registered for interactive users rather than for the `SYSTEM` account so wallpaper changes land in the user session.
- On first run, the script trusts `PSGallery` if the repository exists and is not already trusted.
- Azure fields show `N/A` when the machine is not an Azure VM or the metadata endpoint is unavailable.
