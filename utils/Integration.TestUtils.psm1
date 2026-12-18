# PowerShell module containing utility functions for Sentry console integration tests

function Invoke-CMakeBuild {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Preset,

        [Parameter(Mandatory)]
        [string]$Target
    )

    Write-Host "Building $Target..." -ForegroundColor Yellow
    $buildResult = & cmake --build --preset $Preset --target $Target 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'Build output:' -ForegroundColor Red
        $buildResult | Write-Host
        throw "Failed to build $Target. Exit code: $LASTEXITCODE"
    }
    Write-Host 'Build completed successfully.' -ForegroundColor Green

    # Validate test app exists after build
    if (-not (Test-Path $global:TestAppPath)) {
        throw "Test application not found at: $($global:TestAppPath) after build."
    }

    # "sentry-cli debug-files check" requires individual files (https://github.com/getsentry/sentryx-cli/issues/2033)
    # Invoke-SentryCLI -Version 'latest' debug-files check $global:TestAppDir 2>&1 | Out-File (Get-OutputFilePath 'debug-files-check.txt')

    Invoke-SentryCLI -Version 'latest' debug-files upload --include-sources --log-level=info $global:TestAppDir

}

$script:OutputDir = "output"

function Set-OutputDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # Validate that the path is a valid path name (doesn't have to exist)
    try {
        [System.IO.Path]::GetFullPath($Path) | Out-Null
    } catch {
        throw "Invalid path: $Path. $_"
    }

    $script:OutputDir = $Path
}

function Get-OutputFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    return Join-Path $script:OutputDir "$timestamp-$Name"
}

function Get-EventIds {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $AppOutput,

        [Parameter()]
        [int]$ExpectedCount = 1
    )

    $eventCapturedLines = $AppOutput | Where-Object { $_ -match 'EVENT_CAPTURED:' }

    # Provide detailed error message if count doesn't match
    if ($eventCapturedLines.Count -ne $ExpectedCount) {
        $errorMsg = "Expected $ExpectedCount EVENT_CAPTURED line(s) but found $($eventCapturedLines.Count).`n"
        $errorMsg += "`nSearched for lines matching: 'EVENT_CAPTURED:'`n"

        if ($eventCapturedLines.Count -gt 0) {
            $errorMsg += "`nFound lines:`n"
            $eventCapturedLines | ForEach-Object { $errorMsg += "  $_`n" }
        } else {
            $errorMsg += "`nNo EVENT_CAPTURED lines found in output.`n"

            # Show first and last few lines of output for debugging
            $outputArray = @($AppOutput)
            if ($outputArray.Count -gt 0) {
                $errorMsg += "`nApp output preview (first 10 lines):`n"
                $outputArray | Select-Object -First 10 | ForEach-Object { $errorMsg += "  $_`n" }

                if ($outputArray.Count -gt 20) {
                    $errorMsg += "`n  ... ($($outputArray.Count - 20) lines omitted) ...`n"
                }

                if ($outputArray.Count -gt 10) {
                    $errorMsg += "`nApp output preview (last 10 lines):`n"
                    $outputArray | Select-Object -Last 10 | ForEach-Object { $errorMsg += "  $_`n" }
                }
            } else {
                $errorMsg += "`nApp output was completely empty. The test app may have failed to run or produce output.`n"
            }
        }

        throw $errorMsg
    }

    [array]$eventIds = @()
    foreach ($eventLine in $eventCapturedLines) {
        $eventId = ($eventLine -split 'EVENT_CAPTURED: ')[1].Trim()
        $eventId | Should -Match '^[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}$'
        $eventIds += $eventId
    }

    # Verify all event IDs are unique if more than one
    if ($ExpectedCount -gt 1) {
        ($eventIds | Select-Object -Unique).Count | Should -Be $ExpectedCount
    }

    return , $eventIds  # Comma operator ensures array is returned
}

function Get-SentryTestEvent {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$EventId,

        [Parameter()]
        [string]$TagName,

        [Parameter()]
        [string]$TagValue,

        [Parameter()]
        [int]$TimeoutSeconds = 300
    )

    if ($EventId) {
        Write-Host "Fetching Sentry event by ID: $EventId" -ForegroundColor Yellow
        $progressActivity = "Waiting for Sentry event $EventId"
    } elseif ($TagName -and $TagValue) {
        Write-Host "Fetching Sentry event by tag: $TagName=$TagValue" -ForegroundColor Yellow
        $progressActivity = "Waiting for Sentry event with tag $TagName=$TagValue"
    } else {
        throw 'Must specify either EventId or both TagName and TagValue'
    }

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $sentryEvent = $null
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                if ($EventId) {
                    # Find by event ID
                    $sentryEvent = Get-SentryEvent -EventId $EventId
                } else {
                    # Find by tag
                    $result = Find-SentryEventByTag -TagName $TagName -TagValue $TagValue
                    $result.Count | Should -Be 1
                    $sentryEvent = $result[0]
                }
            } catch {
                $lastError = $_.Exception.Message
                # Event not found yet, continue waiting
                if ($EventId) {
                    Write-Debug "Event $EventId not found yet: $lastError"
                } else {
                    Write-Debug "Event with tag $TagName=$TagValue not found yet: $lastError"
                }
            }

            if ($sentryEvent) {
                Write-Host "Event $($sentryEvent.id) fetched from Sentry" -ForegroundColor Green
                $entries = $sentryEvent.entries
                $sentryEvent = $sentryEvent | Select-Object -ExcludeProperty 'entries'
                foreach ($entry in $entries) {
                    $sentryEvent | Add-Member -MemberType NoteProperty -Name $entry.type -Value $entry.data -Force
                }
                $sentryEvent | ConvertTo-Json -Depth 10 | Out-File -FilePath (Get-OutputFilePath "event-$($sentryEvent.id).json")
                return $sentryEvent
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    if ($EventId) {
        throw "Event $EventId not found in Sentry within $TimeoutSeconds seconds: $lastError"
    } else {
        throw "Event with tag $TagName=$TagValue not found in Sentry within $TimeoutSeconds seconds: $lastError"
    }
}

function Get-PackageAumid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PackagePath
    )

    if (Test-Path $PackagePath -PathType Container) {
        # PackagePath is a directory
        $manifest = Get-ChildItem -Path $PackagePath -Filter "*_appxmanifest.xml"
    } elseif (Test-Path $PackagePath -PathType Leaf) {
        # PackagePath is a file (e.g., .xvc package), will look for manifest alongside it
        $manifest = Get-Item "$([System.IO.Path]::GetFileNameWithoutExtension($PackagePath))_appxmanifest.xml"
    } else {
        throw "Package path not found: $PackagePath"
    }

    @($manifest).count | Should -Be 1 -Because "There must be a single appmanifest.xml for $PackagePath"

    if ($manifest.Name -match '^(.+)_\d+\.\d+\.\d+\.\d+_neutral__([^_]+)_') {
        $packageName = $matches[1]
        $familyNameHash = $matches[2]
    } else {
        throw "Unable to parse package family name from manifest filename: $($manifest.Name)"
    }

    [xml]$xml = Get-Content $manifest.FullName
    $appId = $xml.Package.Applications.Application.Id
    if (-not $appId) {
        throw "Unable to extract Application ID from manifest"
    }

    return "${packageName}_${familyNameHash}!${appId}"
}

function Get-SentryTestLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$AttributeName,

        [Parameter(Mandatory = $true)]
        [string]$AttributeValue,

        [Parameter()]
        [int]$ExpectedCount = 1,

        [Parameter()]
        [int]$TimeoutSeconds = 120,

        [Parameter()]
        [string]$StatsPeriod = '24h',

        [Parameter()]
        [string[]]$Fields
    )

    Write-Host "Fetching Sentry logs by attribute: $AttributeName=$AttributeValue" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry logs with $AttributeName=$AttributeValue"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $logs = @()
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $response = Get-SentryLogsByAttribute -AttributeName $AttributeName -AttributeValue $AttributeValue -StatsPeriod $StatsPeriod -Fields $Fields
                if ($response.data -and $response.data.Count -ge $ExpectedCount) {
                    $logs = $response.data
                }
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Logs with $AttributeName=$AttributeValue not found yet: $lastError"
            }

            if ($logs.Count -ge $ExpectedCount) {
                Write-Host "Found $($logs.Count) log(s) from Sentry" -ForegroundColor Green

                # Save logs to file for debugging
                $logsJson = $logs | ConvertTo-Json -Depth 10
                $logsJson | Out-File -FilePath (Get-OutputFilePath "logs-$AttributeName-$AttributeValue.json")

                # Use comma operator to ensure array is preserved (prevents PowerShell unwrapping single item)
                return , @($logs)
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    $foundCount = if ($logs) { $logs.Count } else { 0 }
    throw "Expected at least $ExpectedCount log(s) with $AttributeName=$AttributeValue but found $foundCount within $TimeoutSeconds seconds. Last error: $lastError"
}

function Get-SentryTestMetric {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$MetricName,

        [Parameter(Mandatory = $true)]
        [string]$AttributeName,

        [Parameter(Mandatory = $true)]
        [string]$AttributeValue,

        [Parameter()]
        [int]$ExpectedCount = 1,

        [Parameter()]
        [int]$TimeoutSeconds = 120,

        [Parameter()]
        [string]$StatsPeriod = '24h',

        [Parameter()]
        [string[]]$Fields
    )

    Write-Host "Fetching Sentry metrics: $MetricName with $AttributeName=$AttributeValue" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry metrics $MetricName with $AttributeName=$AttributeValue"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $metrics = @()
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $fetchParams = @{
                    MetricName     = $MetricName
                    AttributeName  = $AttributeName
                    AttributeValue = $AttributeValue
                    StatsPeriod    = $StatsPeriod
                }
                if ($Fields) {
                    $fetchParams['Fields'] = $Fields
                }
                $response = Get-SentryMetricsByAttribute @fetchParams
                if ($response.data -and $response.data.Count -ge $ExpectedCount) {
                    $metrics = $response.data
                }
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Metrics $MetricName with $AttributeName=$AttributeValue not found yet: $lastError"
            }

            if ($metrics.Count -ge $ExpectedCount) {
                Write-Host "Found $($metrics.Count) metric(s) from Sentry" -ForegroundColor Green

                # Save metrics to file for debugging
                $metricsJson = $metrics | ConvertTo-Json -Depth 10
                $metricsJson | Out-File -FilePath (Get-OutputFilePath "metrics-$AttributeName-$AttributeValue.json")

                # Use comma operator to ensure array is preserved (prevents PowerShell unwrapping single item)
                return , @($metrics)
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    $foundCount = if ($metrics) { $metrics.Count } else { 0 }
    throw "Expected at least $ExpectedCount metric(s) $MetricName with $AttributeName=$AttributeValue but found $foundCount within $TimeoutSeconds seconds. Last error: $lastError"
}

# Converts the attribute list of a trace item into a table of name -> value.
function ConvertFrom-SentryTraceItemAttribute {
    [CmdletBinding()]
    param(
        [Parameter()]
        [object[]]$Attributes
    )

    $result = [ordered]@{}
    foreach ($attribute in $Attributes) {
        $name = $attribute.name
        # Sentry names an attribute that isn't a string and has no alias 'tags[<name>,<type>]'.
        if ($name -match '^tags\[(.+),(?:string|number|boolean|array)\]$') {
            $name = $Matches[1]
        }

        $value = $attribute.value
        # Relay stores a nested object or array as a JSON string.
        if ($value -is [string] -and $value -match '^\s*[\[{]') {
            try {
                $value = $value | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            } catch {
                Write-Debug "Attribute $name is not JSON, keeping it as a string"
            }
        }

        $result[$name] = $value
    }

    return $result
}

# Builds an object in the shape of a transaction event from the spans of that transaction.
# Sentry no longer stores the transaction event itself, only its spans.
function ConvertTo-SentryTestTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TraceId,

        [Parameter(Mandatory = $true)]
        [object]$RootSpan,

        [Parameter()]
        [object[]]$ChildSpans
    )

    $rootItem = Get-SentryTraceItem -ItemId $RootSpan.id -TraceId $TraceId
    $rootAttributes = ConvertFrom-SentryTraceItemAttribute -Attributes $rootItem.attributes

    # The root span carries the contexts and breadcrumbs of the transaction it came from.
    $contexts = $rootItem.event.contexts
    if (-not $contexts) {
        $contexts = [ordered]@{}
    }
    if (-not $contexts.trace) {
        $contexts['trace'] = [ordered]@{}
    }
    $traceDefaults = [ordered]@{
        trace_id = $TraceId -replace '-', ''
        span_id  = $RootSpan.id
        op       = $RootSpan.'span.op'
        status   = $RootSpan.'span.status'
        data     = $rootAttributes
    }
    foreach ($key in $traceDefaults.Keys) {
        if ($null -eq $contexts.trace[$key]) {
            $contexts.trace[$key] = $traceDefaults[$key]
        }
    }

    # Tags of the transaction are attributes of the root span.
    $tags = @(foreach ($key in $rootAttributes.Keys) {
            $value = $rootAttributes[$key]
            if ($value -is [string] -or $value -is [ValueType]) {
                [ordered]@{ key = $key; value = $value }
            }
        })

    $spans = @(foreach ($span in $ChildSpans) {
            $item = Get-SentryTraceItem -ItemId $span.id -TraceId $TraceId
            [ordered]@{
                span_id         = $span.id
                parent_span_id  = $span.parent_span
                op              = $span.'span.op'
                description     = $span.'span.description'
                status          = $span.'span.status'
                start_timestamp = $span.'precise.start_ts'
                timestamp       = $span.'precise.finish_ts'
                data            = ConvertFrom-SentryTraceItemAttribute -Attributes $item.attributes
            }
        })

    return [PSCustomObject][ordered]@{
        id             = $RootSpan.'transaction.event_id'
        type           = 'transaction'
        title          = $RootSpan.transaction
        platform       = $rootAttributes['platform']
        release        = $rootAttributes['release'] ? [ordered]@{ version = $rootAttributes['release'] } : $null
        sdk            = [ordered]@{ name = $rootAttributes['sdk.name']; version = $rootAttributes['sdk.version'] }
        startTimestamp = $RootSpan.'precise.start_ts'
        endTimestamp   = $RootSpan.'precise.finish_ts'
        contexts       = $contexts
        tags           = $tags
        spans          = $spans
        breadcrumbs    = $rootItem.event.breadcrumbs
    }
}

function Get-SentryTestTransaction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TraceId,

        [Parameter()]
        [int]$TimeoutSeconds = 300,

        [Parameter()]
        [string]$StatsPeriod = '24h'
    )

    Write-Host "Fetching Sentry transaction by trace ID: $TraceId" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry transaction with trace $TraceId"

    $spanFields = @(
        'id',
        'parent_span',
        'span.op',
        'span.description',
        'span.status',
        'is_transaction',
        'transaction',
        'transaction.event_id',
        'transaction.span_id',
        'precise.start_ts',
        'precise.finish_ts'
    )

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $lastSpanCount = -1
    $elapsedSeconds = 0

    try {
        do {
            $transaction = $null
            $sleepMilliseconds = 500
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $response = Get-SentrySpans -TraceId $TraceId -Limit 100 -StatsPeriod $StatsPeriod -Fields $spanFields
                $spans = @($response.data | Where-Object { $_ })
                $rootSpan = $spans | Where-Object { $_.is_transaction } | Select-Object -First 1
                if ($rootSpan) {
                    # A trace can hold several transactions: keep the spans of this one.
                    $childSpans = @($spans | Where-Object { $_.id -ne $rootSpan.id -and -not $_.is_transaction -and $_.'transaction.span_id' -in @($null, $rootSpan.id) } | Sort-Object { $_.'precise.start_ts' })

                    # Spans become queryable one by one. Read them only once their number has stopped changing.
                    if ($childSpans.Count -eq $lastSpanCount) {
                        $transaction = ConvertTo-SentryTestTransaction -TraceId $TraceId -RootSpan $rootSpan -ChildSpans $childSpans
                    } else {
                        $lastSpanCount = $childSpans.Count
                        $sleepMilliseconds = 2000
                    }
                }
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Transaction with trace $TraceId not found yet: $lastError"
            }

            if ($transaction) {
                Write-Host "Transaction $($transaction.id) fetched from Sentry" -ForegroundColor Green
                $transaction | ConvertTo-Json -Depth 10 | Out-File -FilePath (Get-OutputFilePath "transaction-$($transaction.id).json")
                return $transaction
            }

            Start-Sleep -Milliseconds $sleepMilliseconds
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    throw "Transaction with trace $TraceId not found in Sentry within $TimeoutSeconds seconds: $lastError"
}

function Get-SentryTestEventAttachments {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$EventId,

        [Parameter()]
        [int]$ExpectedCount = 1,

        [Parameter()]
        [int]$TimeoutSeconds = 120
    )

    Write-Host "Fetching Sentry event attachments for event: $EventId" -ForegroundColor Yellow
    $progressActivity = "Waiting for attachments on event $EventId"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $attachments = @()
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $response = Get-SentryEventAttachments -EventId $EventId
                if ($response.Count -ge $ExpectedCount) {
                    $attachments = $response
                }
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Attachments for event $EventId not found yet: $lastError"
            }

            if ($attachments.Count -ge $ExpectedCount) {
                Write-Host "Found $($attachments.Count) attachment(s) for event $EventId" -ForegroundColor Green

                $attachmentsJson = $attachments | ConvertTo-Json -Depth 10
                $attachmentsJson | Out-File -FilePath (Get-OutputFilePath "attachments-$EventId.json")

                return , @($attachments)
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    $foundCount = if ($attachments) { $attachments.Count } else { 0 }
    throw "Expected at least $ExpectedCount attachment(s) for event $EventId but found $foundCount within $TimeoutSeconds seconds. Last error: $lastError"
}

function Get-SentryTestReplay {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ReplayId,

        [Parameter()]
        [int]$TimeoutSeconds = 300
    )

    Write-Host "Fetching Sentry replay by ID: $ReplayId" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry replay $ReplayId"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $sentryReplay = $null
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $sentryReplay = Get-SentryReplay -ReplayId $ReplayId
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Replay $ReplayId not found yet: $lastError"
            }

            if ($sentryReplay) {
                Write-Host "Replay $($sentryReplay.id) fetched from Sentry" -ForegroundColor Green
                $sentryReplay | ConvertTo-Json -Depth 10 | Out-File -FilePath (Get-OutputFilePath "replay-$($sentryReplay.id).json")
                return $sentryReplay
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    throw "Replay $ReplayId not found in Sentry within $TimeoutSeconds seconds: $lastError"
}

function Get-SentryTestReplayRecordingSegments {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ReplayId,

        [Parameter()]
        [int]$TimeoutSeconds = 300
    )

    Write-Host "Fetching Sentry replay recording segments for replay: $ReplayId" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry replay recording segments of $ReplayId"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null
    $elapsedSeconds = 0

    try {
        do {
            $segments = $null
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $segments = Get-SentryReplayRecordingSegments -ReplayId $ReplayId
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Recording segments for replay $ReplayId not found yet: $lastError"
            }

            if ($segments -and @($segments).Count -gt 0) {
                Write-Host "Recording segments for replay $ReplayId fetched from Sentry" -ForegroundColor Green
                # Pass as -InputObject so a single-segment array is not enumerated away
                ConvertTo-Json -InputObject $segments -Depth 10 | Out-File -FilePath (Get-OutputFilePath "replay-recording-$ReplayId.json")
                # Use comma operator to ensure array is preserved (prevents PowerShell unwrapping single item)
                return , @($segments)
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    throw "Recording segments for replay $ReplayId not found in Sentry within $TimeoutSeconds seconds: $lastError"
}

function Get-SentryTestFeedback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$MessageContains,

        [Parameter()]
        [int]$TimeoutSeconds = 300
    )

    Write-Host "Fetching Sentry feedback matching: $MessageContains" -ForegroundColor Yellow
    $progressActivity = "Waiting for Sentry feedback matching $MessageContains"

    $startTime = Get-Date
    $endTime = $startTime.AddSeconds($TimeoutSeconds)
    $lastError = $null

    try {
        do {
            $feedback = $null
            $elapsedSeconds = [int]((Get-Date) - $startTime).TotalSeconds
            $percentComplete = [math]::Min(100, ($elapsedSeconds / $TimeoutSeconds) * 100)

            Write-Progress -Activity $progressActivity -Status "Elapsed: $elapsedSeconds/$TimeoutSeconds seconds" -PercentComplete $percentComplete

            try {
                $result = @(Get-SentryFeedback -Query $MessageContains -IncludeAssociatedEvent |
                    Where-Object { $_.metadata.message -like "*$MessageContains*" })
                $result.Count | Should -Be 1
                $feedback = $result[0]
            } catch {
                $lastError = $_.Exception.Message
                Write-Debug "Feedback matching $MessageContains not found yet: $lastError"
            }

            if ($feedback) {
                Write-Host "Feedback $($feedback.id) fetched from Sentry" -ForegroundColor Green
                $feedback | ConvertTo-Json -Depth 10 | Out-File -FilePath (Get-OutputFilePath "feedback-$($feedback.id).json")
                return $feedback
            }

            Start-Sleep -Milliseconds 500
            $currentTime = Get-Date
        } while ($currentTime -lt $endTime)
    } finally {
        Write-Progress -Activity $progressActivity -Completed
    }

    throw "Feedback matching $MessageContains not found in Sentry within $TimeoutSeconds seconds: $lastError"
}

# Export module functions
Export-ModuleMember -Function Invoke-CMakeConfigure, Invoke-CMakeBuild, Set-OutputDir, Get-OutputFilePath, Get-EventIds, Get-SentryTestEvent, Get-SentryTestEventAttachments, Get-SentryTestLog, Get-SentryTestMetric, Get-SentryTestTransaction, Get-SentryTestReplay, Get-SentryTestReplayRecordingSegments, Get-SentryTestFeedback, Get-PackageAumid
