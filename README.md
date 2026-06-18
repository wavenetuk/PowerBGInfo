# PowerBGInfo

Applies a BGInfo-style wallpaper overlay on Windows by using the PowerShell `PowerBGInfo` module.

The script captures or creates a base wallpaper, overlays system details onto it, and when run with elevation applies the wallpaper across all user profiles, including Default User.

## What It Displays

The generated wallpaper includes:

- Hostname
- Operating system name
- Profile name
- Primary IPv4 address
- Platform type such as Physical, Azure, VMware, Hyper-V, AWS, GCP, VirtualBox, or KVM
- Azure subscription ID, location, resource group, and VM size when Azure instance metadata is available

## Requirements

- Windows PowerShell with access to CIM/WMI
- Internet access to PSGallery on first run if the `PowerBGInfo` module is not already installed
- Administrator rights if you want the script to apply to all user profiles, including Default User

## Script

Run [Apply-PowerBGInfo.ps1](c:/Users/Paul.Martin/Scripts/Wavenetuk/PowerBGInfo/Apply-PowerBGInfo.ps1) to install or import the module and generate the wallpaper.

### Basic usage

```powershell
.\Apply-PowerBGInfo.ps1
```

Use an already installed module and fail if it is missing:

```powershell
.\Apply-PowerBGInfo.ps1 -SkipModuleInstall
```

## Parameters

### `-SkipModuleInstall`

Prevents automatic installation of the `PowerBGInfo` module. If the module is missing, the script exits with an error.

## How It Works

1. Ensures TLS 1.2 is enabled for PSGallery access.
2. Installs the NuGet provider and `PowerBGInfo` module when needed.
3. Creates or reuses `C:\ProgramData\PowerBGInfo`.
4. Copies the current wallpaper to `BaseWallpaper.png`, or creates a black image if no wallpaper can be resolved.
5. Builds the wallpaper overlay and applies it.
6. When run with elevation, uses PowerBGInfo's built-in all-user application mode so the wallpaper is written for every profile, including Default User.

## Files and Output

The script stores its working files under `C:\ProgramData\PowerBGInfo`:

- `BaseWallpaper.png`
- `PowerBGInfo-Wallpaper.png`

## Notes

- If you run the script without elevation, wallpaper generation still works, but the wallpaper is applied only to the current user profile.
- If you run the script with elevation, PowerBGInfo applies the wallpaper to all profiles and does not exclude Default User.
- On first run, the script trusts `PSGallery` if the repository exists and is not already trusted.
- Azure fields show `N/A` when the machine is not an Azure VM or the metadata endpoint is unavailable.
