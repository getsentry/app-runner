BeforeAll {
    $ModulePath = Join-Path $PSScriptRoot '..' 'SentryApiClient.psd1'
    Import-Module $ModulePath -Force

    # A release registry response for app:sentry with a binary for every platform
    function New-MockSentryRelease
    {
        $files = @{}
        foreach ($name in 'sentry-darwin-arm64', 'sentry-darwin-x64', 'sentry-linux-arm64', 'sentry-linux-x64', 'sentry-windows-arm64.exe', 'sentry-windows-x64.exe')
        {
            $files[$name] = [pscustomobject]@{
                url = "https://example.invalid/$name"
                checksums = [pscustomobject]@{ 'sha256-hex' = '00' }
            }
        }
        [pscustomobject]@{ version = '4.0.0'; files = [pscustomobject]$files }
    }
}

AfterAll {
    Remove-Module SentryApiClient -Force
}

Describe 'Get-SentryCLI - Unit Tests' {
    Context 'Function Availability' {
        It 'Should be exported by the module' {
            $module = Get-Module SentryApiClient
            $module.ExportedFunctions.Keys | Should -Contain 'Get-SentryCLI'
        }

        It 'Should have correct parameters' {
            $command = Get-Command Get-SentryCLI
            $command.Parameters.Keys | Should -Contain 'Version'
            $command.Parameters.Keys | Should -Contain 'DownloadDirectory'

            # Check parameter defaults
            $command.Parameters['Version'].Attributes.Where({$_ -is [System.Management.Automation.ParameterAttribute]}).DefaultValue | Should -BeNullOrEmpty
            $command.Parameters['DownloadDirectory'].Attributes.Where({$_ -is [System.Management.Automation.ParameterAttribute]}).DefaultValue | Should -BeNullOrEmpty
        }
    }

    Context 'Release Lookup' {
        BeforeEach {
            $script:capturedReleaseUrl = $null
            $script:capturedDownloadUrl = $null

            Mock -ModuleName SentryApiClient Invoke-RestMethod {
                $script:capturedReleaseUrl = $Uri
                New-MockSentryRelease
            }

            Mock -ModuleName SentryApiClient Invoke-WebRequest {
                $script:capturedDownloadUrl = $Uri
                throw "Mock download - testing URL construction only"
            }
        }

        It 'Should look up the latest version by default' {
            { Get-SentryCLI } | Should -Throw "*Mock download*"
            $script:capturedReleaseUrl | Should -Be 'https://release-registry.services.sentry.io/apps/sentry/latest'
        }

        It 'Should look up a specific version' {
            { Get-SentryCLI -Version '4.0.0' } | Should -Throw "*Mock download*"
            $script:capturedReleaseUrl | Should -Be 'https://release-registry.services.sentry.io/apps/sentry/4.0.0'
        }

        It 'Should download the binary for the current platform' {
            { Get-SentryCLI } | Should -Throw "*Mock download*"
            $script:capturedDownloadUrl | Should -Match '^https://example\.invalid/sentry-(darwin|linux|windows)-(x64|arm64)(\.exe)?$'
        }

        It 'Should fail when the release has no binary for the current platform' {
            Mock -ModuleName SentryApiClient Invoke-RestMethod {
                [pscustomobject]@{ version = '4.0.0'; files = [pscustomobject]@{} }
            }

            { Get-SentryCLI } | Should -Throw "*has no sentry-*"
        }

        It 'Should fail and remove the file when the checksum does not match' {
            $downloadDir = Join-Path $TestDrive 'checksum'
            New-Item -ItemType Directory -Path $downloadDir -Force | Out-Null

            Mock -ModuleName SentryApiClient Invoke-WebRequest {
                Set-Content -Path $OutFile -Value 'not the real binary'
            }

            { Get-SentryCLI -DownloadDirectory $downloadDir } | Should -Throw "*checksum verification failed*"
            Get-ChildItem -Path $downloadDir | Should -BeNullOrEmpty
        }
    }

    Context 'Error Handling' {
        It 'Should provide meaningful error on download failure' {
            Mock -ModuleName SentryApiClient Invoke-RestMethod {
                throw "Network connection failed"
            }

            { Get-SentryCLI } | Should -Throw "*Failed to download Sentry CLI*"
        }

        It 'Should handle missing directory gracefully' {
            $invalidPath = Join-Path $TestDrive 'non-existent-dir' 'deep' 'path'

            Mock -ModuleName SentryApiClient Invoke-RestMethod { New-MockSentryRelease }

            Mock -ModuleName SentryApiClient Invoke-WebRequest {
                # Check that the directory gets created
                $parentDir = Split-Path $OutFile -Parent
                if (-not (Test-Path $parentDir)) {
                    New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
                }
                Set-Content -Path $OutFile -Value "mock"
                throw "Mock - directory test"
            }

            { Get-SentryCLI -DownloadDirectory $invalidPath } | Should -Throw "*Mock - directory test*"
        }
    }
}

Describe 'Get-SentryCLI - Integration Tests' {
    BeforeEach {
        $script:testDir = Join-Path $TestDrive 'integration-test'
        New-Item -ItemType Directory -Path $script:testDir -Force | Out-Null
    }

    Context 'Live Download Test' {
        It 'Should successfully download and verify sentry' {
            $result = Get-SentryCLI -DownloadDirectory $script:testDir -Version 'latest'

            # Verify file exists
            Test-Path $result | Should -Be $true

            # Verify it's executable (basic check)
            $fileInfo = Get-Item $result
            $fileInfo.Length | Should -BeGreaterThan 1000000  # Should be > 1MB

            # Verify the path returned
            $fileInfo.BaseName | Should -Be 'sentry'
            $fileInfo.DirectoryName | Should -Be (Get-Item $script:testDir).FullName

            & $fileInfo.FullName --version | Should -Match "^\d+\.\d+\.\d+"
        }
    }
}
