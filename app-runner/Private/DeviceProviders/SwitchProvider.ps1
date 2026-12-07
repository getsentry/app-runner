# Switch Device Provider Implementation
# Implements device operations for Nintendo Switch development units


# Load the base provider
. "$PSScriptRoot\DeviceProvider.ps1"

<#
.SYNOPSIS
Device provider for Nintendo Switch development units.

.DESCRIPTION
This provider implements Nintendo Switch specific device operations using the Nintendo Switch development CLI tools.
It handles connection management, device lifecycle operations, and application management.
#>
class SwitchProvider : DeviceProvider {
    [string]$TargetControlTool = 'ControlTarget.exe'
    [string]$ApplicationRunnerTool = 'RunOnTarget.exe'
    [string]$Target = $null  # Target device identifier (serial number, IP address or name) given to Connect()

    SwitchProvider() {
        $this.Platform = 'Switch'

        # Switch supports checking if a default target is set even with multiple targets registered,
        # so start detection at state 0 (check default first) instead of state 1 (list all targets)
        $this.DetectTargetInitialState = 0

        # Set SDK path if NINTENDO_SDK_ROOT environment variable is available
        $nintendoSdkRoot = $env:NINTENDO_SDK_ROOT
        if ($nintendoSdkRoot) {
            $this.SdkPath = Join-Path $nintendoSdkRoot 'Tools\CommandLineTools'
        } else {
            Write-Warning 'NINTENDO_SDK_ROOT environment variable not set. Assuming Nintendo Switch SDK tools are in PATH.'
            $this.SdkPath = $null
        }

        $this.ConfigureCommands()
    }

    # Configure Nintendo Switch specific commands using Command objects.
    # With a target, every command that acts on a devkit names it explicitly. The default target is shared by the
    # whole machine, so a command that relies on it ends up on whichever devkit another process selected last.
    [void] ConfigureCommands() {
        # The tools can print log lines such as '[WARNING] ...' before the JSON.
        $fromJson = {
            $json = $input | ForEach-Object { $_ -split '\r?\n' } | Where-Object { $_ -notmatch '^\[[A-Z]+\] ' }
            # Joined, so the lines are always read as one document.
            if ($json) { $json -join "`n" | ConvertFrom-Json }
        }

        $targetArg = ''
        $launchTargetArg = ''
        $status = @('get-default --detail --json', $fromJson)
        if (-not [string]::IsNullOrEmpty($this.Target)) {
            $targetId = $this.Target
            # Braces are doubled because BuildCommand() runs the arguments through the format operator.
            $escapedTargetId = $targetId -replace '([{}])', '$1$1'
            $targetArg = " --target `"$escapedTargetId`""
            $launchTargetArg = "--target=`"$escapedTargetId`" "
            # get-default takes no target, so pick the target's entry from the registered ones instead.
            $status = @('list-target --detail --json', {
                    $input | & $fromJson |
                        Where-Object { $targetId -in $_.SerialNumber, $_.IpAddress, $_.Name } |
                        Select-Object -First 1
                }.GetNewClosure())
        }

        $this.Commands = @{
            'connect'            = @($this.TargetControlTool, "connect --force$targetArg")
            'disconnect'         = @($this.TargetControlTool, "disconnect$targetArg")
            'poweron'            = @($this.TargetControlTool, "power-on$targetArg")
            'poweroff'           = @($this.TargetControlTool, "power-off$targetArg")
            'press-power-button' = @($this.TargetControlTool, "press-power-button$targetArg")
            'reset'              = @($this.TargetControlTool, "reset$targetArg")
            'getstatus'          = @($this.TargetControlTool, $status[0], $status[1])
            'get-default-target' = @($this.TargetControlTool, 'get-default --json', $fromJson)
            'set-default-target' = @($this.TargetControlTool, 'set-default --target "{0}"')
            'list-target'        = @($this.TargetControlTool, 'list-target --json', $fromJson)
            'detect-target'      = @($this.TargetControlTool, 'detect-target --json', $fromJson)
            'register-target'    = @($this.TargetControlTool, 'register --target "{0}"')
            'launch'             = @($this.ApplicationRunnerTool, "$launchTargetArg`"{0}`" -- {1}")
            'screenshot'         = @($this.TargetControlTool, "take-screenshot$targetArg --directory `"{0}`" --file-name `"{1}`"")
            'test-internet'      = @($this.TargetControlTool, "devmenu$targetArg -- network confirm-internet-connection")
        }
    }

    # Override GetDeviceStatus to fail clearly when the target isn't registered in Target Manager
    [hashtable] GetDeviceStatus() {
        $status = ([DeviceProvider] $this).GetDeviceStatus()
        if ($null -eq $status.StatusData -and -not [string]::IsNullOrEmpty($this.Target)) {
            throw "Target '$($this.Target)' not found in Target Manager."
        }
        return $status
    }

    [string] GetDeviceIdentifier() {
        $status = $this.GetDeviceStatus()
        $statusData = $status.StatusData
        return $statusData.IpAddress
    }

    # Override Connect to support target parameter
    [hashtable] Connect([string]$target) {
        if (-not [string]::IsNullOrEmpty($target)) {
            Write-Debug "$($this.Platform): Setting target device: $target"
            $this.Target = $target
            $this.ConfigureCommands()
            # The commands of this provider name the target themselves. The default target is still set for tools
            # run outside of it that rely on the default.
            $this.InvokeCommand('set-default-target', @($target))
        }
        return $this.Connect()
    }

    # Override Connect to provide Switch specific wakeup
    [hashtable] Connect() {
        Write-Debug 'Connecting to Switch Devkit...'

        $this.DetectAndSetDefaultTarget()

        # Note: Connect may hang so we run it in a background job and manually time out.
        $builtCommand = $this.BuildCommand('connect', @())
        $job = Start-Job { param($cmd) Invoke-Expression $cmd } -ArgumentList $builtCommand.Command

        $nextTimeout = 20
        for ($i = 0; $i -le 3; $i++) {
            $jobStatus = Wait-Job $job -Timeout 20

            # Get device status using base class method
            $info = $this.GetDeviceStatus().StatusData

            if ($jobStatus -ne $null) {
                if (("$($info.Status)" -eq 'Asleep') -and ($i -ne 0)) {
                    $i = 0
                    continue
                } elseif ("$($info.Status)" -eq 'Connected') {
                    break
                } else {
                    Write-Warning "Switch Devkit is in an unexpected state: $($info.Status)."
                }
            }

            switch ($i) {
                0 {
                    Write-Warning 'Attempting to wake up the Devkit from sleep...'
                    $this.InvokeCommand('press-power-button', @())
                }
                1 {
                    Write-Warning 'Attempting to start the Devkit...'
                    $this.StartDevice()
                }
                2 {
                    Write-Warning 'Attempting to reboot the Devkit...'
                    $powerOff = $this.BuildCommand('poweroff', @()).Command
                    $powerOn = $this.BuildCommand('poweron', @()).Command
                    $job2 = Start-Job {
                        param($powerOff, $powerOn)
                        Invoke-Expression $powerOff
                        Start-Sleep -Seconds 5
                        Invoke-Expression $powerOn
                    } -ArgumentList $powerOff, $powerOn
                    Wait-Job $job2 -Timeout 20 | Out-Null
                }
                3 {
                    if ($info.IpAddress -ne $null) {
                        Write-Warning 'Attempting to reboot host bridge...'
                        Invoke-WebRequest -Uri "http://$($info.IpAddress)/cgi-bin/config?reboot"
                        $nextTimeout = 300 # This takes a long time so wait longer next time
                    }
                }
            }
        }

        if ((Wait-Job $job -Timeout $nextTimeout) -eq $null) {
            Stop-Job $job
            throw 'Failed to connect to the Switch Devkit.'
        }

        Write-Debug 'Successfully connected to the Switch Devkit.'
        return $this.CreateSessionInfo()
    }

    # override StopDevice because it exits immediately but actually takes a while to finish
    [DevicePowerResult] StopDevice() {
        $result = ([DeviceProvider] $this).StopDevice()
        if ($result -eq [DevicePowerResult]::PoweredOff) {
            Start-Sleep -Seconds 3
        }
        return $result
    }

    # override GetDeviceLogs to provide Switch specific log retrieval
    [hashtable] GetDeviceLogs([string]$LogType, [int]$MaxEntries) {
        $session = Get-DeviceSession

        $result = @{}
        if ($LogType -eq 'System' -or $LogType -eq 'All') {
            $url = "http://$($session.StatusData.IpAddress)/cgi-bin/messages"
            Write-Debug "Retrieving system logs from $url"
            $text = (Invoke-WebRequest -Uri $url).Content
            $result['System'] = $text -split "`n" | Select-Object -Last $MaxEntries | ForEach-Object {
                # Parse 'Jan  1 18:38:07 XAL06100010154 user.info pc_control[936]: 1970/01/01 18:38:07 [user@WIN01 187]stream.Recv() returned err, rpc error: code = Canceled desc = context canceled. End SetUser'
                $logLine = $_.Trim()
                if ([string]::IsNullOrEmpty($logLine) -or $logLine.Length -lt 16) {
                    return $null
                }
                try {
                    $date = $logLine.Substring(0, 15)
                    $rest = $logLine.Substring(16).Split(' ')
                    @{
                        Timestamp = $date
                        Device    = $rest[0]
                        Level     = $rest[1]
                        Source    = $rest[2].TrimEnd(':')
                        Message   = $rest[3..($rest.Length - 1)] -join ' '
                    }
                } catch {
                    Write-Warning "Failed to parse log entry: $logLine"
                    return $null
                }
            } | Where-Object { $_ -ne $null }
        } else {
            Write-Error 'Unknown log type requested. Only System logs are supported.'
        }

        return $result
    }

    # override TestInternetConnection to provide Switch specific implementation
    [bool] TestInternetConnection() {
        Write-Debug 'Testing internet connection on Switch Devkit...'

        $result = $this.InvokeCommand('test-internet', @())

        # Check if the output contains the success indicator
        if ($result -match 'Internet Connection: Confirmed') {
            Write-Debug 'Internet connection confirmed on Switch Devkit'
            return $true
        } else {
            Write-Debug 'No internet connection detected on Switch Devkit'
            return $false
        }
    }
}
