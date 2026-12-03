function Add-ArgumentIfMissing {
    param(
        [array]$Arguments,
        [string]$ArgumentName,
        [string]$ArgumentValue
    )

    # Check if the argument is already present
    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        if ($Arguments[$i] -eq $ArgumentName) {
            return $Arguments
        }
    }

    # Add the argument and its value
    return $Arguments + @($ArgumentName, $ArgumentValue)
}

function Invoke-SentryCLI
{
    <#
    .SYNOPSIS
    Executes Sentry CLI commands with automatic configuration.

    .DESCRIPTION
    Wrapper for executing Sentry CLI commands with automatic organization and project
    configuration. Supports using a system-installed Sentry CLI or downloading specific
    versions. Downloaded versions are cached for reuse.

    .PARAMETER Version
    Version of the Sentry CLI to use. Default is 'system'.
    - 'system': Use `sentry` from PATH, or `sentry-cli` if there is no `sentry`
    - 'latest': Download/use latest version
    - Semantic version (e.g., '4.0.0'): Download/use specific version

    .PARAMETER Arguments
    Command line arguments to pass to the Sentry CLI. Automatically adds --org and --project
    when running 'debug-files upload' commands.

    .EXAMPLE
    Invoke-SentryCLI debug-files upload ./symbols
    # Uses the system-installed Sentry CLI with auto-configured org/project

    .EXAMPLE
    Invoke-SentryCLI -Version latest release list
    # Downloads/uses latest version (cached as sentry-latest)

    .EXAMPLE
    Invoke-SentryCLI -Version 4.0.0 project list
    # Downloads/uses version 4.0.0 (cached as sentry-4.0.0)

    .EXAMPLE
    Invoke-SentryCLI -Version 4.0.0 --version
    # Uses cached version (if already downloaded)
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateScript({
            $_ -eq 'system' -or $_ -eq 'latest' -or $_ -match '^[0-9]+\.[0-9]+\.[0-9]+$'
        }, ErrorMessage = "Version must be 'system', 'latest', or a semantic version like '4.0.0'")]
        [string]$Version = 'system',

        [Parameter(ValueFromRemainingArguments)]
        [string[]]$Arguments
    )

    $sentryCli = $null

    if ($Version -eq 'system')
    {
        # Use the system-installed Sentry CLI
        $sentryCli = Get-Command 'sentry' -ErrorAction SilentlyContinue
        if (-not $sentryCli)
        {
            $sentryCli = Get-Command 'sentry-cli' -ErrorAction SilentlyContinue
        }
        if (-not $sentryCli)
        {
            throw 'Sentry CLI command not found. Please ensure sentry is installed and available in PATH.'
        }
    }
    else
    {
        # Use specific version or latest
        $extension = if ($IsWindows -or $env:OS -eq 'Windows_NT') { '.exe' } else { '' }
        $versionedFileName = "sentry-$Version$extension"
        $versionedPath = Join-Path -Path $PWD.Path -ChildPath $versionedFileName

        # Check if we already have this version
        if (Test-Path $versionedPath)
        {
            Write-Verbose "Using cached Sentry CLI version $Version from $versionedPath"
            $sentryCli = Get-Command $versionedPath
        }
        else
        {
            Write-Host "Downloading Sentry CLI version $Version..."

            try
            {
                # Download the CLI
                $downloadedPath = Get-SentryCLI -Version $Version -DownloadDirectory $PWD.Path

                # Rename to versioned filename
                Move-Item -Path $downloadedPath -Destination $versionedPath -Force

                Write-Host "Downloaded and cached Sentry CLI $Version as $versionedFileName"
                $sentryCli = Get-Command $versionedPath
            }
            catch
            {
                throw "Failed to download Sentry CLI version $Version`: $_"
            }
        }
    }

    # Prepare final arguments
    $finalArgs = @($Arguments)

    # If the first two args are "debug-files upload", automatically add org and project
    if ($Arguments.Count -ge 2 -and $Arguments[0] -eq 'debug-files' -and $Arguments[1] -eq 'upload')
    {
        if ($Script:SentryApiConfig.Organization)
        {
            $finalArgs = Add-ArgumentIfMissing -Arguments $finalArgs -ArgumentName '--org' -ArgumentValue $Script:SentryApiConfig.Organization
        }
        else
        {
            Write-Warning "Organization not configured. Use Connect-SentryApi first to set up configuration."
        }

        if ($Script:SentryApiConfig.Project)
        {
            $finalArgs = Add-ArgumentIfMissing -Arguments $finalArgs -ArgumentName '--project' -ArgumentValue $Script:SentryApiConfig.Project
        }
        else
        {
            Write-Warning "Project not configured. Use Connect-SentryApi first to set up configuration."
        }
    }

    # Get the actual executable path
    $cliPath = if ($sentryCli.Source) { $sentryCli.Source } else { $sentryCli.Name }
    
    Write-Host "Invoking $cliPath (version $(& $cliPath --version)) with arguments: $($finalArgs -join ' ')"

    $prevAction = $ErrorActionPreference
    $prevPref = $PSNativeCommandUseErrorActionPreference
    try
    {
        $ErrorActionPreference = 'Stop'
        $PSNativeCommandUseErrorActionPreference = $true
        & $cliPath @finalArgs
    }
    finally
    {
        $ErrorActionPreference = $prevAction
        $PSNativeCommandUseErrorActionPreference = $prevPref
    }
}
