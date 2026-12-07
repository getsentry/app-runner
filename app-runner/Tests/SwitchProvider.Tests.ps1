$ErrorActionPreference = 'Stop'

BeforeAll {
    Import-Module "$PSScriptRoot\..\SentryAppRunner.psd1" -Force

    # Creates a SwitchProvider that resolves its tools to empty files, so commands can be built without the SDK.
    function New-TestSwitchProvider {
        param([string]$Target)

        $sdkPath = Join-Path $TestDrive 'CommandLineTools'
        New-Item -ItemType Directory -Path $sdkPath -Force | Out-Null
        'ControlTarget.exe', 'RunOnTarget.exe' | ForEach-Object {
            New-Item -ItemType File -Path (Join-Path $sdkPath $_) -Force | Out-Null
        }

        & (Get-Module SentryAppRunner) {
            param($sdkPath, $target)
            $provider = [SwitchProvider]::new()
            $provider.SdkPath = $sdkPath
            $provider.Target = $target
            $provider.ConfigureCommands()
            return $provider
        } $sdkPath $Target 3>$null
    }

    $script:Targets = @'
[
    { "Name": "DevKitA", "SerialNumber": "XAL00000000001", "IpAddress": "192.168.0.10", "Status": "Connected" },
    { "Name": "DevKitB", "SerialNumber": "HAL00000000002", "IpAddress": "192.168.0.11", "Status": "Asleep" }
]
'@
}

AfterAll {
    Remove-Module SentryAppRunner -Force -ErrorAction SilentlyContinue
}

Describe 'SwitchProvider commands' -Tag 'Unit' {
    BeforeDiscovery {
        $DeviceActions = @(
            @{ Action = 'connect'; Parameters = @() }
            @{ Action = 'disconnect'; Parameters = @() }
            @{ Action = 'poweron'; Parameters = @() }
            @{ Action = 'poweroff'; Parameters = @() }
            @{ Action = 'press-power-button'; Parameters = @() }
            @{ Action = 'reset'; Parameters = @() }
            @{ Action = 'screenshot'; Parameters = @('C:\out', 'screen.png') }
            @{ Action = 'test-internet'; Parameters = @() }
            @{ Action = 'launch'; Parameters = @('app.nsp', '--arg') }
        )
    }

    Context 'With a target' {
        BeforeAll {
            $provider = New-TestSwitchProvider -Target 'HAL00000000002'
        }

        It 'Names the target in <Action>' -ForEach $DeviceActions {
            $provider.BuildCommand($Action, $Parameters).Command | Should -Match '--target[ =]"HAL00000000002"'
        }

        It 'Puts the target before the program to launch' {
            $command = $provider.BuildCommand('launch', @('app.nsp', '--arg')).Command
            $command | Should -Match 'RunOnTarget\.exe'' --target="HAL00000000002" "app\.nsp" -- --arg '
        }

        It 'Puts the target before the DevMenuCommand arguments' {
            $command = $provider.BuildCommand('test-internet', @()).Command
            $command | Should -Match 'devmenu --target "HAL00000000002" -- network confirm-internet-connection'
        }

        It 'Reads the status of the target by <Field>' -ForEach @(
            @{ Field = 'serial number'; Target = 'HAL00000000002' }
            @{ Field = 'IP address'; Target = '192.168.0.11' }
            @{ Field = 'name'; Target = 'devkitb' }
        ) {
            $provider = New-TestSwitchProvider -Target $Target
            $command = $provider.BuildCommand('getstatus', @())
            $command.Command | Should -Match 'list-target --detail --json'

            $status = $provider.ProcessOutput($script:Targets, $command.ProcessingCommand)
            $status.SerialNumber | Should -Be 'HAL00000000002'
            $status.Status | Should -Be 'Asleep'
        }

        It 'Reads no status for a target that is not registered' {
            $provider = New-TestSwitchProvider -Target 'XAL99999999999'
            $command = $provider.BuildCommand('getstatus', @())
            $provider.ProcessOutput($script:Targets, $command.ProcessingCommand) | Should -BeNullOrEmpty
        }

        It 'Reads the status when the tool prints a warning before the JSON' {
            $command = $provider.BuildCommand('getstatus', @())
            $output = @('[WARNING] The --platform option is not specified.') + ($script:Targets -split "`n")
            $provider.ProcessOutput($output, $command.ProcessingCommand).SerialNumber | Should -Be 'HAL00000000002'
        }

        It 'Keeps braces in a target name' {
            $provider = New-TestSwitchProvider -Target 'Dev{0}Kit'
            $provider.BuildCommand('connect', @()).Command | Should -Match '--target "Dev\{0\}Kit"'
        }
    }

    Context 'Without a target' {
        BeforeAll {
            $provider = New-TestSwitchProvider
        }

        It 'Leaves the target out of <Action>' -ForEach $DeviceActions {
            $provider.BuildCommand($Action, $Parameters).Command | Should -Not -Match '--target'
        }

        It 'Reads the status of the default target' {
            $provider.BuildCommand('getstatus', @()).Command | Should -Match 'get-default --detail --json'
        }

        It 'Reads <Action> when the tool prints a warning before the JSON' -ForEach @(
            @{ Action = 'getstatus' }
            @{ Action = 'get-default-target' }
            @{ Action = 'list-target' }
            @{ Action = 'detect-target' }
        ) {
            $command = $provider.BuildCommand($Action, @())
            $output = "[WARNING] The --platform option is not specified.`n$($script:Targets)"
            @($provider.ProcessOutput($output, $command.ProcessingCommand)).SerialNumber | Should -Be 'XAL00000000001', 'HAL00000000002'
        }

        It 'Reads the lines as one JSON document' {
            $command = $provider.BuildCommand('list-target', @())
            $output = @('[{"SerialNumber":"XAL00000000001"}]', '')
            @($provider.ProcessOutput($output, $command.ProcessingCommand)).Count | Should -Be 1
        }

        It 'Reads nothing when the tool prints no JSON' {
            $command = $provider.BuildCommand('list-target', @())
            $provider.ProcessOutput('[WARNING] The --platform option is not specified.', $command.ProcessingCommand) | Should -BeNullOrEmpty
        }
    }
}
