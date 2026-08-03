<#
.SYNOPSIS
    Creates a Microsoft Store screenshot for every localized resource in the app.

.DESCRIPTION
    The script expects a Windows jpackage app image by default.  It finds the
    keystoremanager locale bundles in the image (or in a JAR in the image),
    starts the app once per locale, captures its main window, and writes
    screenshot.png below data/Microsoft Store/<language>.

    The locale-to-folder names are deliberately kept here because the folder
    names are Microsoft Store display-language names, rather than locale IDs.
#>
[CmdletBinding()]
param(
    [string] $BundlePath = (Join-Path $PSScriptRoot '..\..\build\jpackage\KeystoreManager'),
    [string] $OutputRoot = (Join-Path $PSScriptRoot '..\Microsoft Store'),
    [int] $WindowTimeoutSeconds = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$localeFolders = @{
    de      = 'German'
    en      = 'English'
    es      = 'Spanish'
    fr      = 'French'
    id      = 'Indonesian'
    it      = 'Italian'
    ja      = 'Japanese'
    ko      = 'Korean'
    zh      = 'Chinese'
    zh_Hant = 'Chinese (Traditional)'
}

function Get-LanguageFolderName {
    param([string] $LocaleId)

    if ($localeFolders.ContainsKey($LocaleId)) {
        return $localeFolders[$LocaleId]
    }

    # Keep the script useful when a new bundle is added: use the culture's
    # English display name instead of silently omitting that language.
    try {
        return [Globalization.CultureInfo]::GetCultureInfo($LocaleId.Replace('_', '-')).EnglishName
    }
    catch [Globalization.CultureNotFoundException] {
        return $LocaleId
    }
}

if (-not (Test-Path -LiteralPath $BundlePath -PathType Container)) {
    throw "Application bundle not found: $BundlePath"
}
$BundlePath = (Resolve-Path -LiteralPath $BundlePath).Path
if (-not [IO.Path]::IsPathRooted($OutputRoot)) {
    $OutputRoot = Join-Path (Get-Location) $OutputRoot
}
$OutputRoot = [IO.Path]::GetFullPath($OutputRoot)

function Get-LocaleIds {
    param([string] $Root)

    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    # This covers exploded application images and development app bundles.
    Get-ChildItem -LiteralPath $Root -Recurse -File -Filter 'keystoremanager_*.properties' |
        ForEach-Object {
            [void] $names.Add($_.BaseName.Substring('keystoremanager_'.Length))
        }

    # jpackage may put the application module in a modular JAR instead.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    Get-ChildItem -LiteralPath $Root -Recurse -File -Filter '*.jar' |
        ForEach-Object {
            $zip = [IO.Compression.ZipFile]::OpenRead($_.FullName)
            try {
                $zip.Entries |
                    Where-Object { $_.FullName -match '(^|/)keystoremanager_([^/]+)\.properties$' } |
                    ForEach-Object {
                        $fileName = [IO.Path]::GetFileNameWithoutExtension([IO.Path]::GetFileName($_.FullName))
                        [void] $names.Add($fileName.Substring('keystoremanager_'.Length))
                    }
            }
            finally {
                $zip.Dispose()
            }
        }

    # A jpackage runtime can embed the application module in its jimage
    # instead of leaving a JAR in the app directory.
    $modules = Join-Path $Root 'runtime\lib\modules'
    if (Test-Path -LiteralPath $modules -PathType Leaf) {
        $jimage = Join-Path $Root 'runtime\bin\jimage.exe'
        if (-not (Test-Path -LiteralPath $jimage -PathType Leaf)) {
            $jimageCommand = Get-Command jimage -ErrorAction SilentlyContinue
            if ($null -ne $jimageCommand) { $jimage = $jimageCommand.Source }
        }
        if (Test-Path -LiteralPath $jimage -PathType Leaf) {
            & $jimage list $modules 2>$null |
                ForEach-Object {
                    if ($_ -match '(?:^|/)keystoremanager_([^/]+)\.properties$') {
                        [void] $names.Add($Matches[1])
                    }
                }
        }
    }

    $names | Sort-Object
}

$localeIds = @(Get-LocaleIds $BundlePath)
if ($localeIds.Count -eq 0) {
    # Some JDK distributions do not ship the jimage utility.  When running
    # from this repository, the same bundles are available in the build
    # resources (or directly in src), so use those to enumerate the app's
    # supported languages.
    $projectRoot = [IO.Path]::GetFullPath((Join-Path $BundlePath '..\..\..'))
    foreach ($resourceRoot in @(
        (Join-Path $projectRoot 'build\resources\main'),
        (Join-Path $projectRoot 'src\main\resources')
    )) {
        if (Test-Path -LiteralPath $resourceRoot -PathType Container) {
            $localeIds = @(Get-LocaleIds $resourceRoot)
            if ($localeIds.Count -gt 0) { break }
        }
    }
}
if ($localeIds.Count -eq 0) {
    throw "No localized keystoremanager resource bundles were found in $BundlePath"
}

if (-not ('WindowCaptureDpi' -as [type])) {
    $drawingLoaded = $false
    foreach ($drawingPath in @(
        (Join-Path $PSHOME 'System.Drawing.Common.dll'),
        (Join-Path $PSHOME 'System.Drawing.dll')
    )) {
        if ((-not $drawingLoaded) -and (Test-Path -LiteralPath $drawingPath -PathType Leaf)) {
            try {
                Add-Type -Path $drawingPath -ErrorAction Stop
                $drawingLoaded = $true
            }
            catch [System.Exception] {
                # Try the next assembly form available on this PowerShell version.
            }
        }
    }
    if (-not $drawingLoaded) {
        try {
            Add-Type -AssemblyName System.Drawing.Common -ErrorAction Stop
            $drawingLoaded = $true
        }
        catch [System.Exception] {
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
            $drawingLoaded = $true
        }
    }
    $drawingAssembly = [System.Drawing.Bitmap].Assembly.Location
    $windowsCoreAssembly = Join-Path $PSHOME 'System.Private.Windows.Core.dll'
    $captureReferences = @($drawingAssembly)
    if (Test-Path -LiteralPath $windowsCoreAssembly) {
        $captureReferences += $windowsCoreAssembly
    }
    Add-Type -ReferencedAssemblies $captureReferences @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class WindowCaptureDpi {
    [DllImport("user32.dll")] private static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint flags);
    [StructLayout(LayoutKind.Sequential)] private struct RECT {
        public int Left, Top, Right, Bottom;
    }

    public static void EnableDpiAwareness() {
        // -4 is DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2.
        if (!SetProcessDpiAwarenessContext(new IntPtr(-4))) SetProcessDPIAware();
    }

    public static void Save(IntPtr hWnd, string path) {
        RECT rect;
        if (!GetWindowRect(hWnd, out rect)) throw new InvalidOperationException("Could not determine window bounds.");
        int width = rect.Right - rect.Left;
        int height = rect.Bottom - rect.Top;
        if (width <= 0 || height <= 0) throw new InvalidOperationException("The application window has no usable bounds.");

        using (var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb))
        using (var graphics = Graphics.FromImage(bitmap)) {
            IntPtr hdc = graphics.GetHdc();
            try {
                if (!PrintWindow(hWnd, hdc, 2)) throw new InvalidOperationException("Could not capture the application window.");
            }
            finally { graphics.ReleaseHdc(hdc); }
            bitmap.Save(path, ImageFormat.Png);
        }
    }
}
'@
}
[WindowCaptureDpi]::EnableDpiAwareness()

$launcher = Join-Path $BundlePath 'KeystoreManager.exe'
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    $launcher = Join-Path $BundlePath 'runtime\bin\keystoremanager.bat'
}
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    throw "No application launcher was found in $BundlePath"
}

$oldJavaToolOptions = $env:JAVA_TOOL_OPTIONS
try {
    foreach ($localeId in $localeIds) {
        $parts = $localeId -split '_', 2
        $env:JAVA_TOOL_OPTIONS = "-Duser.language=$($parts[0])"
        if ($parts.Count -eq 2) { $env:JAVA_TOOL_OPTIONS += " -Duser.country=$($parts[1])" }

        $languageFolder = Join-Path $OutputRoot (Get-LanguageFolderName $localeId)
        New-Item -ItemType Directory -Force -Path $languageFolder | Out-Null
        $screenshot = Join-Path $languageFolder 'screenshot.png'

        Write-Host "[$localeId] starting application"
        $startedAt = Get-Date
        Start-Process -FilePath $launcher -WorkingDirectory $BundlePath | Out-Null
        Start-Sleep -Seconds 2
        $windowProcess = $null
        # Windows process start times have only second-level precision.
        $processSearchStart = $startedAt.AddSeconds(-2)
        while (((Get-Date) - $startedAt).TotalSeconds -lt $WindowTimeoutSeconds) {
            Start-Sleep -Milliseconds 250
            $windowProcess = Get-Process | Where-Object {
                $_.StartTime -ge $processSearchStart -and $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -and
                $_.ProcessName -in @('KeystoreManager', 'java', 'javaw')
            } | Select-Object -First 1
            if ($null -ne $windowProcess) { break }
        }
        if ($null -eq $windowProcess) { throw "Timed out waiting for the $localeId main window." }

        [WindowCaptureDpi]::Save($windowProcess.MainWindowHandle, $screenshot)
        Write-Host "[$localeId] saved $screenshot"
        Stop-Process -Id $windowProcess.Id -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }
}
finally {
    if ($null -eq $oldJavaToolOptions) { Remove-Item Env:JAVA_TOOL_OPTIONS -ErrorAction SilentlyContinue }
    else { $env:JAVA_TOOL_OPTIONS = $oldJavaToolOptions }
}
