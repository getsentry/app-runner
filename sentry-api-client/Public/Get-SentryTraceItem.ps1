function Get-SentryTraceItem {
    <#
    .SYNOPSIS
    Retrieves a single trace item (such as a span) with all of its attributes.

    .DESCRIPTION
    Fetches one trace item from the project's trace-items endpoint.
    The response contains 'attributes' as a list of name/type/value entries.
    For a span that was the root of a transaction, it also contains 'event'
    with the contexts, extra data and breadcrumbs of that transaction.

    .PARAMETER ItemId
    The ID of the item. For a span, this is the 16-character span ID.

    .PARAMETER TraceId
    The ID of the trace the item belongs to. Can be provided with or without hyphens.

    .PARAMETER ItemType
    The type of the item. Default is 'spans'.

    .EXAMPLE
    Get-SentryTraceItem -ItemId '3b17400e50f24a27' -TraceId '140df6870c0f406faf87cff1f0d9e280'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ItemId,

        [Parameter(Mandatory = $true)]
        [string]$TraceId,

        [Parameter(Mandatory = $false)]
        [string]$ItemType = 'spans'
    )

    $TraceId = $TraceId -replace '-', ''

    $QueryString = Build-QueryString -Parameters @{
        trace_id  = $TraceId
        item_type = $ItemType
    }
    $Uri = Get-SentryProjectUrl -Resource "trace-items/$ItemId/" -QueryString $QueryString

    return Invoke-SentryApiRequest -Uri $Uri -Method 'GET'
}
