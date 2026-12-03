function Get-SentryCLI
{
    <#
    .SYNOPSIS
    Downloads the Sentry CLI executable for the current platform.

    .DESCRIPTION
    Downloads the specified version of the Sentry CLI (`sentry`) from the official
    Sentry release registry. Automatically detects the platform and architecture,
    verifies the SHA256 checksum, and sets appropriate permissions.

    .PARAMETER Version
    The version of Sentry CLI to download. Default is 'latest'.
    Can be a specific version of the `sentry` CLI, like '4.0.0'.

    .PARAMETER DownloadDirectory
    The directory to save the executable. Default is the current directory.

    .EXAMPLE
    Get-SentryCLI
    # Downloads the latest version to the current directory

    .EXAMPLE
    Get-SentryCLI -Version '4.0.0' -DownloadDirectory './bin'
    # Downloads version 4.0.0 to the ./bin directory

    .EXAMPLE
    $cliPath = Get-SentryCLI -Version 'latest' -DownloadDirectory "$HOME/.local/bin"
    & $cliPath --version
    # Downloads to a specific location and verifies installation

    .OUTPUTS
    System.String
    Returns the full path to the downloaded executable.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$Version = 'latest',

        [Parameter()]
        [string]$DownloadDirectory = $PWD.Path
    )

    # Determine platform and architecture, as used in the release file names
    $platform = if ($IsWindows -or $env:OS -eq 'Windows_NT') { 'windows' }
    elseif ($IsMacOS) { 'darwin' }
    elseif ($IsLinux) { 'linux' }
    else { throw 'Unsupported platform' }

    $arch = switch -Regex ([System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture)
    {
        'X64' { 'x64' }
        'Arm64' { 'arm64' }
        default { throw "Unsupported architecture: $_" }
    }

    $extension = if ($platform -eq 'windows') { '.exe' } else { '' }
    $releaseFileName = "sentry-$platform-$arch$extension"
    $outputPath = Join-Path -Path $DownloadDirectory -ChildPath "sentry$extension"
    $releaseUrl = "https://release-registry.services.sentry.io/apps/sentry/$Version"

    try
    {
        Write-Verbose "Looking up Sentry CLI release: $releaseUrl"
        $release = Invoke-RestMethod -Uri $releaseUrl

        $file = $release.files.$releaseFileName
        if (-not $file)
        {
            throw "Sentry CLI $($release.version) has no $releaseFileName binary"
        }

        Write-Verbose "Downloading Sentry CLI from: $($file.url)"
        Write-Verbose "Output path: $outputPath"
        Invoke-WebRequest -Uri $file.url -OutFile $outputPath

        $expectedHash = $file.checksums.'sha256-hex'
        if ($expectedHash)
        {
            $actualHash = (Get-FileHash -Path $outputPath -Algorithm SHA256).Hash
            if ($actualHash -ne $expectedHash)
            {
                throw "SHA256 checksum verification failed. Expected: $expectedHash, Got: $actualHash"
            }
            Write-Verbose "SHA256 checksum verified successfully"
        }
        else
        {
            Write-Warning "No SHA256 checksum in the release registry. Skipping checksum verification."
        }
    }
    catch
    {
        if (Test-Path $outputPath)
        {
            Remove-Item -Path $outputPath -Force
        }
        throw "Failed to download Sentry CLI: $_"
    }

    # Set executable permissions on non-Windows platforms
    if ($platform -ne 'windows')
    {
        try
        {
            chmod +x $outputPath
            Write-Verbose "Set executable permissions on $outputPath"
        }
        catch
        {
            Write-Warning "Failed to set executable permissions. You may need to run: chmod +x $outputPath"
        }
    }

    # Verify the executable works
    try
    {
        $versionOutput = & $outputPath --version 2>&1
        if ($LASTEXITCODE -ne 0)
        {
            throw "Failed to execute sentry: $versionOutput"
        }

        Write-Host "Successfully downloaded and verified: sentry $versionOutput"
        Write-Host "Location: $outputPath"

        # Return the path to the downloaded executable
        return $outputPath
    }
    catch
    {
        throw "Downloaded file does not appear to be a valid executable: $_"
    }
}
