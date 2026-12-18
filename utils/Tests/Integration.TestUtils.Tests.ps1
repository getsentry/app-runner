BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' '..' 'sentry-api-client' 'SentryApiClient.psd1') -Force
    Import-Module (Join-Path $PSScriptRoot '..' 'Integration.TestUtils.psm1') -Force

    $script:TraceId = '140df6870c0f406faf87cff1f0d9e280'

    # Rows of the spans query for a trace that holds two transactions.
    $script:SpansJson = @'
[
  {"id":"3b17400e50f24a27","parent_span":null,"span.op":"e2e.test","span.description":"integration.tracing.test","span.status":"ok","is_transaction":true,"transaction":"integration.tracing.test","transaction.event_id":"3fa68dec13e748034c26057a02a4b093","transaction.span_id":"3b17400e50f24a27","precise.start_ts":1739778960.0,"precise.finish_ts":1739778968.0},
  {"id":"a5537479a7d646ba","parent_span":"ac393fe1e00d4ecb","span.op":"e2e.grandchild","span.description":"Grandchild span description","span.status":"ok","is_transaction":false,"transaction":"integration.tracing.test","transaction.event_id":"3fa68dec13e748034c26057a02a4b093","transaction.span_id":"3b17400e50f24a27","precise.start_ts":1739778963.0,"precise.finish_ts":1739778964.0},
  {"id":"ac393fe1e00d4ecb","parent_span":"3b17400e50f24a27","span.op":"e2e.child","span.description":"Child span description","span.status":"ok","is_transaction":false,"transaction":"integration.tracing.test","transaction.event_id":"3fa68dec13e748034c26057a02a4b093","transaction.span_id":"3b17400e50f24a27","precise.start_ts":1739778962.0,"precise.finish_ts":1739778965.0},
  {"id":"0f0f0f0f0f0f0f0f","parent_span":null,"span.op":"e2e.other","span.description":"other.transaction","span.status":"ok","is_transaction":true,"transaction":"other.transaction","transaction.event_id":"9c102ccfddfa4e8c86d7bac562acb0dd","transaction.span_id":"0f0f0f0f0f0f0f0f","precise.start_ts":1739778970.0,"precise.finish_ts":1739778971.0},
  {"id":"1e1e1e1e1e1e1e1e","parent_span":"0f0f0f0f0f0f0f0f","span.op":"e2e.other.child","span.description":"Child of the other transaction","span.status":"ok","is_transaction":false,"transaction":"other.transaction","transaction.event_id":"9c102ccfddfa4e8c86d7bac562acb0dd","transaction.span_id":"0f0f0f0f0f0f0f0f","precise.start_ts":1739778970.2,"precise.finish_ts":1739778970.8}
]
'@

    # Responses of the trace-items endpoint, by span ID.
    $script:TraceItemsJson = @'
{
  "3b17400e50f24a27": {
    "itemId": "3b17400e50f24a27",
    "attributes": [
      {"name": "is_transaction", "type": "bool", "value": true},
      {"name": "tags[retries,number]", "type": "int", "value": "2"},
      {"name": "environment", "type": "str", "value": "integration-test"},
      {"name": "platform", "type": "str", "value": "native"},
      {"name": "release", "type": "str", "value": "test-app@1.0.0"},
      {"name": "sdk.name", "type": "str", "value": "sentry.native"},
      {"name": "sdk.version", "type": "str", "value": "0.17.8"},
      {"name": "test.type", "type": "str", "value": "tracing"},
      {"name": "test_data", "type": "str", "value": "{\"data_key\":\"data_value\"}"}
    ],
    "event": {
      "contexts": {
        "os": {"name": "Linux", "type": "os"},
        "trace": {
          "trace_id": "140df6870c0f406faf87cff1f0d9e280",
          "span_id": "3b17400e50f24a27",
          "op": "e2e.test",
          "status": "ok",
          "data": {"test_data": {"data_key": "data_value"}},
          "type": "trace"
        }
      },
      "breadcrumbs": {"values": [{"message": "Integration test started"}]}
    }
  },
  "ac393fe1e00d4ecb": {
    "itemId": "ac393fe1e00d4ecb",
    "attributes": [
      {"name": "span_data", "type": "str", "value": "{\"span_key\":\"span_value\"}"},
      {"name": "note", "type": "str", "value": "[not json] plain text"}
    ]
  },
  "a5537479a7d646ba": {
    "itemId": "a5537479a7d646ba",
    "attributes": []
  }
}
'@

    Set-OutputDir -Path $TestDrive
}

AfterAll {
    Remove-Module Integration.TestUtils -Force
    Remove-Module SentryApiClient -Force
}

Describe 'Get-SentryTestTransaction' {
    BeforeAll {
        Mock -ModuleName Integration.TestUtils Start-Sleep {}

        Mock -ModuleName Integration.TestUtils Get-SentrySpans {
            $script:SpanCalls++
            $data = $script:SpansJson | ConvertFrom-Json -AsHashtable
            if ($script:SpanCalls -le $script:RootOnlyCalls) {
                $data = @($data | Where-Object { $_.is_transaction })
            }
            return @{ data = $data }
        }

        Mock -ModuleName Integration.TestUtils Get-SentryTraceItem {
            return ($script:TraceItemsJson | ConvertFrom-Json -AsHashtable)[$ItemId]
        }
    }

    BeforeEach {
        $script:SpanCalls = 0
        $script:RootOnlyCalls = 0
    }

    It 'Builds an object in the shape of a transaction event' {
        $transaction = Get-SentryTestTransaction -TraceId $script:TraceId -TimeoutSeconds 5

        $transaction.id | Should -Be '3fa68dec13e748034c26057a02a4b093'
        $transaction.type | Should -Be 'transaction'
        $transaction.title | Should -Be 'integration.tracing.test'
        $transaction.platform | Should -Be 'native'
        $transaction.release.version | Should -Be 'test-app@1.0.0'
        $transaction.sdk.name | Should -Be 'sentry.native'
        $transaction.sdk.version | Should -Be '0.17.8'
        $transaction.startTimestamp | Should -Be 1739778960.0
        $transaction.endTimestamp | Should -Be 1739778968.0

        $transaction.contexts.os.name | Should -Be 'Linux'
        $transaction.contexts.trace.trace_id | Should -Be $script:TraceId
        $transaction.contexts.trace.op | Should -Be 'e2e.test'
        $transaction.contexts.trace.data.test_data.data_key | Should -Be 'data_value'
        $transaction.breadcrumbs.values[0].message | Should -Be 'Integration test started'

        ($transaction.tags | Where-Object { $_.key -eq 'test.type' }).value | Should -Be 'tracing'
        ($transaction.tags | Where-Object { $_.key -eq 'retries' }).value | Should -Be 2
        $transaction.tags | Where-Object { $_.key -eq 'removed.tag' } | Should -BeNullOrEmpty
        # Nested data is not a tag.
        $transaction.tags | Where-Object { $_.key -eq 'test_data' } | Should -BeNullOrEmpty
    }

    It 'Lists the child spans with their data' {
        $transaction = Get-SentryTestTransaction -TraceId $script:TraceId -TimeoutSeconds 5

        $child = $transaction.spans | Where-Object { $_.op -eq 'e2e.child' }
        $child.description | Should -Be 'Child span description'
        $child.parent_span_id | Should -Be $transaction.contexts.trace.span_id
        $child.status | Should -Be 'ok'
        $child.start_timestamp | Should -Be 1739778962.0
        $child.timestamp | Should -Be 1739778965.0
        $child.data.span_data.span_key | Should -Be 'span_value'
        $child.data.note | Should -Be '[not json] plain text'

        $grandchild = $transaction.spans | Where-Object { $_.op -eq 'e2e.grandchild' }
        $grandchild.parent_span_id | Should -Be $child.span_id
    }

    It 'Leaves out the spans of other transactions in the trace' {
        $transaction = Get-SentryTestTransaction -TraceId $script:TraceId -TimeoutSeconds 5

        $transaction.spans | Should -HaveCount 2
        $transaction.spans | Where-Object { $_.op -like 'e2e.other*' } | Should -BeNullOrEmpty
    }

    It 'Waits until the number of spans has stopped changing' {
        $script:RootOnlyCalls = 1

        $transaction = Get-SentryTestTransaction -TraceId $script:TraceId -TimeoutSeconds 5

        $transaction.spans | Should -HaveCount 2
        Should -Invoke -ModuleName Integration.TestUtils Get-SentrySpans -Times 3 -Exactly
    }

    It 'Fails when the root span has no trace context' {
        Mock -ModuleName Integration.TestUtils Get-SentryTraceItem {
            return @{ itemId = $ItemId; attributes = @() }
        }

        { Get-SentryTestTransaction -TraceId $script:TraceId -TimeoutSeconds 1 } |
            Should -Throw '*has no trace context of a transaction'
    }
}
