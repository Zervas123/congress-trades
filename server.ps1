param(
    [int]$Port = 8080
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Web.Extensions

$script:RootDir = Split-Path -Parent $PSCommandPath
$script:PublicDir = Join-Path $script:RootDir "public"
$script:CacheTtlMinutes = 2
$script:PageCache = @{}
$script:JsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer

function Send-TextResponse {
    param(
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][int]$StatusCode,
        [Parameter(Mandatory = $true)][string]$ContentType,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Content)
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = "$ContentType; charset=utf-8"
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.OutputStream.Close()
}

function Send-JsonResponse {
    param(
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][int]$StatusCode,
        [Parameter(Mandatory = $true)]$Payload
    )

    $json = $Payload | ConvertTo-Json -Depth 8
    Send-TextResponse -Context $Context -StatusCode $StatusCode -ContentType "application/json" -Content $json
}

function Send-FileResponse {
    param(
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ContentType
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        Send-TextResponse -Context $Context -StatusCode 404 -ContentType "text/plain" -Content "Not found"
        return
    }

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $Context.Response.StatusCode = 200
    $Context.Response.ContentType = "$ContentType; charset=utf-8"
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.OutputStream.Close()
}

function Get-QueryParameters {
    param(
        [Parameter(Mandatory = $true)][string]$QueryString
    )

    $result = @{}
    $trimmed = $QueryString.TrimStart("?")

    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        return $result
    }

    foreach ($pair in $trimmed -split "&") {
        if ([string]::IsNullOrWhiteSpace($pair)) {
            continue
        }

        $parts = $pair -split "=", 2
        $key = [System.Uri]::UnescapeDataString(($parts[0] -replace "\+", " "))
        $value = ""

        if ($parts.Count -gt 1) {
            $value = [System.Uri]::UnescapeDataString(($parts[1] -replace "\+", " "))
        }

        if ($result.ContainsKey($key)) {
            $result[$key] = @($result[$key]) + @($value)
        }
        else {
            $result[$key] = @($value)
        }
    }

    return $result
}

function Normalize-AssetTypes {
    param(
        [AllowNull()][string[]]$RequestedTypes
    )

    $allowed = @("stock", "crypto")
    $normalized = @($RequestedTypes | Where-Object { $_ -in $allowed } | Select-Object -Unique)

    if ($normalized.Count -eq 0) {
        return @("stock", "crypto")
    }

    return $normalized
}

function ConvertTo-FlatArray {
    param(
        [AllowNull()]$InputObject
    )

    if ($null -eq $InputObject) {
        return ,@()
    }

    [object[]]$items = @($InputObject | ForEach-Object { $_ })
    return ,$items
}

function Get-SafeSum {
    param(
        [AllowNull()]$Items,
        [Parameter(Mandatory = $true)][string]$Property
    )

    $list = ConvertTo-FlatArray $Items
    if ($list.Count -eq 0) {
        return 0
    }

    return ($list | Measure-Object -Property $Property -Sum).Sum
}

function Get-TickerLabel {
    param(
        [Parameter(Mandatory = $true)]$Trade
    )

    $ticker = [string]$Trade.issuer.issuerTicker
    if ([string]::IsNullOrWhiteSpace($ticker)) {
        return [string]$Trade.issuer.issuerName
    }

    return ($ticker -split ":")[0]
}

function Get-PoliticianName {
    param(
        [Parameter(Mandatory = $true)]$Trade
    )

    $parts = @(
        [string]$Trade.politician.firstName,
        [string]$Trade.politician.lastName
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    return ($parts -join " ").Trim()
}

function Get-CachedPageData {
    param(
        [Parameter(Mandatory = $true)][string]$AssetType,
        [Parameter(Mandatory = $true)][int]$Page
    )

    $key = "$AssetType|$Page"
    if (-not $script:PageCache.ContainsKey($key)) {
        return $null
    }

    $entry = $script:PageCache[$key]
    if ([datetime]::UtcNow -gt $entry.ExpiresAt) {
        $script:PageCache.Remove($key)
        return $null
    }

    return $entry.Data
}

function Set-CachedPageData {
    param(
        [Parameter(Mandatory = $true)][string]$AssetType,
        [Parameter(Mandatory = $true)][int]$Page,
        [Parameter(Mandatory = $true)]$Data
    )

    $key = "$AssetType|$Page"
    $script:PageCache[$key] = [pscustomobject]@{
        ExpiresAt = [datetime]::UtcNow.AddMinutes($script:CacheTtlMinutes)
        Data      = $Data
    }
}

function Get-CapitolTradesPage {
    param(
        [Parameter(Mandatory = $true)][string]$AssetType,
        [Parameter(Mandatory = $true)][int]$Page
    )

    $cached = Get-CachedPageData -AssetType $AssetType -Page $Page
    if ($null -ne $cached) {
        return $cached
    }

    $url = "https://www.capitoltrades.com/trades?assetType=$AssetType&page=$Page"
    $html = (Invoke-WebRequest -UseBasicParsing -Uri $url).Content
    $payloadMatches = [regex]::Matches(
        $html,
        'self\.__next_f\.push\(\[\d+,"(?<payload>.*?)"\]\)</script>',
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    if ($payloadMatches.Count -eq 0) {
        throw "Capitol Trades payload not found for $AssetType page $Page."
    }

    $joinedPayload = ($payloadMatches | ForEach-Object {
            $script:JsonSerializer.DeserializeObject('"' + $_.Groups["payload"].Value + '"')
        }) -join "`n"
    $dataMatch = [regex]::Match(
        $joinedPayload,
        '"data":(?<data>\[.*?\]),"columnVisibility"',
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    if (-not $dataMatch.Success) {
        throw "Trade table data was not found for $AssetType page $Page."
    }

    $totalsMatch = [regex]::Match($joinedPayload, '"totalCount":(?<count>\d+),"totalPages":(?<pages>\d+)')
    if (-not $totalsMatch.Success) {
        throw "Pagination totals were not found for $AssetType page $Page."
    }

    $trades = ConvertTo-FlatArray ($dataMatch.Groups["data"].Value | ConvertFrom-Json)
    $result = [pscustomobject]@{
        assetType  = $AssetType
        page       = $Page
        totalCount = [int]$totalsMatch.Groups["count"].Value
        totalPages = [int]$totalsMatch.Groups["pages"].Value
        trades     = $trades
    }

    Set-CachedPageData -AssetType $AssetType -Page $Page -Data $result
    return $result
}

function Get-CapitolTradesBatch {
    param(
        [Parameter(Mandatory = $true)][string[]]$AssetTypes,
        [Parameter(Mandatory = $true)][int]$PagesToFetch
    )

    $allTrades = @()
    $assetSummaries = @()

    foreach ($assetType in $AssetTypes) {
        $tradesForAsset = @()
        $firstPage = $null

        for ($page = 1; $page -le $PagesToFetch; $page++) {
            $pageData = Get-CapitolTradesPage -AssetType $assetType -Page $page
            if ($null -eq $firstPage) {
                $firstPage = $pageData
            }

            foreach ($trade in $pageData.trades) {
                $trade | Add-Member -NotePropertyName assetType -NotePropertyValue $assetType -Force
                $tradesForAsset += $trade
                $allTrades += $trade
            }
        }

        $assetSummaries += [pscustomobject]@{
            assetType    = $assetType
            totalCount   = $firstPage.totalCount
            totalPages   = $firstPage.totalPages
            pagesFetched = $PagesToFetch
            trades       = $tradesForAsset
        }
    }

    return [pscustomobject]@{
        assetSummaries = $assetSummaries
        trades         = $allTrades
    }
}

function Get-SignalCandidate {
    param(
        [Parameter(Mandatory = $true)]$Group
    )

    $trades = ConvertTo-FlatArray $Group.Group
    $firstTrade = $trades[0]
    $buyCount = @($trades | Where-Object { $_.txType -eq "buy" }).Count
    $sellCount = @($trades | Where-Object { $_.txType -eq "sell" }).Count
    $exchangeCount = @($trades | Where-Object { $_.txType -eq "exchange" }).Count
    $receiveCount = @($trades | Where-Object { $_.txType -eq "receive" }).Count
    $buyValue = Get-SafeSum -Items ($trades | Where-Object { $_.txType -eq "buy" }) -Property "value"
    $sellValue = Get-SafeSum -Items ($trades | Where-Object { $_.txType -eq "sell" }) -Property "value"
    $netValue = [double]($buyValue - $sellValue)
    $politicianCount = @($trades | Select-Object -ExpandProperty _politicianId -Unique).Count
    $netTradeCount = $buyCount - $sellCount
    $activityCount = $buyCount + $sellCount + $exchangeCount + $receiveCount
    $score = ($netValue / 1000.0) + ($netTradeCount * 12) + ($politicianCount * 5) + ($activityCount * 1.5)
    $latestTradeDate = ($trades | Sort-Object txDate -Descending | Select-Object -First 1).txDate
    $latestPublication = ($trades | Sort-Object pubDate -Descending | Select-Object -First 1).pubDate

    [pscustomobject]@{
        ticker              = Get-TickerLabel -Trade $firstTrade
        issuerName          = [string]$firstTrade.issuer.issuerName
        issuerTicker        = [string]$firstTrade.issuer.issuerTicker
        sector              = [string]$firstTrade.issuer.sector
        buyCount            = $buyCount
        sellCount           = $sellCount
        exchangeCount       = $exchangeCount
        receiveCount        = $receiveCount
        netValue            = [math]::Round($netValue, 2)
        signalScore         = [math]::Round($score, 1)
        distinctPoliticians = $politicianCount
        lastTradeDate       = $latestTradeDate
        lastPublication     = $latestPublication
        rationale           = "$buyCount buys, $sellCount sells, $politicianCount politicians, net flow $($netValue.ToString('N0'))"
    }
}

function Get-AssetSummary {
    param(
        [Parameter(Mandatory = $true)]$AssetBatch
    )

    $trades = ConvertTo-FlatArray $AssetBatch.trades
    $buyCount = @($trades | Where-Object { $_.txType -eq "buy" }).Count
    $sellCount = @($trades | Where-Object { $_.txType -eq "sell" }).Count
    $exchangeCount = @($trades | Where-Object { $_.txType -eq "exchange" }).Count
    $receiveCount = @($trades | Where-Object { $_.txType -eq "receive" }).Count
    $distinctIssuers = @($trades | Select-Object -ExpandProperty _issuerId -Unique).Count
    $distinctPoliticians = @($trades | Select-Object -ExpandProperty _politicianId -Unique).Count
    $avgReportingGap = ($trades | Measure-Object -Property reportingGap -Average).Average
    $issuerGroups = @($trades | Group-Object { Get-TickerLabel -Trade $_ })
    $signalCandidates = @($issuerGroups | ForEach-Object { Get-SignalCandidate -Group $_ })

    $topSectors = @(
        $trades |
        Group-Object { [string]$_.issuer.sector } |
        ForEach-Object {
            $sectorTrades = @($_.Group)
            $sectorBuy = Get-SafeSum -Items ($sectorTrades | Where-Object { $_.txType -eq "buy" }) -Property "value"
            $sectorSell = Get-SafeSum -Items ($sectorTrades | Where-Object { $_.txType -eq "sell" }) -Property "value"
            [pscustomobject]@{
                label    = if ([string]::IsNullOrWhiteSpace($_.Name)) { "unknown" } else { $_.Name }
                trades   = $_.Count
                netValue = [math]::Round(([double]$sectorBuy - [double]$sectorSell), 2)
            }
        } |
        Sort-Object trades -Descending |
        Select-Object -First 6
    )

    $topPoliticians = @(
        $trades |
        Group-Object { Get-PoliticianName -Trade $_ } |
        Sort-Object Count -Descending |
        Select-Object -First 6 |
        ForEach-Object {
            [pscustomobject]@{
                label  = $_.Name
                trades = $_.Count
            }
        }
    )

    $mostActiveIssuers = @(
        $signalCandidates |
        Sort-Object { $_.buyCount + $_.sellCount + $_.exchangeCount + $_.receiveCount } -Descending |
        Select-Object -First 8
    )

    $buyCandidates = @(
        $signalCandidates |
        Where-Object { ($_.buyCount -gt $_.sellCount) -or ($_.netValue -gt 0) } |
        Sort-Object signalScore -Descending |
        Select-Object -First 5
    )

    $sellCandidates = @(
        $signalCandidates |
        Where-Object { ($_.sellCount -gt $_.buyCount) -or ($_.netValue -lt 0) } |
        Sort-Object signalScore |
        Select-Object -First 5
    )

    return [pscustomobject]@{
        assetType           = $AssetBatch.assetType
        sourceTradeCount    = $AssetBatch.totalCount
        sourceTotalPages    = $AssetBatch.totalPages
        pagesFetched        = $AssetBatch.pagesFetched
        fetchedTrades       = $trades.Count
        distinctIssuers     = $distinctIssuers
        distinctPoliticians = $distinctPoliticians
        buyCount            = $buyCount
        sellCount           = $sellCount
        exchangeCount       = $exchangeCount
        receiveCount        = $receiveCount
        averageReportingGap = if ($avgReportingGap) { [math]::Round([double]$avgReportingGap, 1) } else { 0 }
        latestPublication   = ($trades | Sort-Object pubDate -Descending | Select-Object -First 1).pubDate
        latestTradeDate     = ($trades | Sort-Object txDate -Descending | Select-Object -First 1).txDate
        earliestTradeDate   = ($trades | Sort-Object txDate | Select-Object -First 1).txDate
        topSectors          = $topSectors
        topPoliticians      = $topPoliticians
        topIssuers          = $mostActiveIssuers
        buyCandidates       = $buyCandidates
        sellCandidates      = $sellCandidates
    }
}

function Get-RecentTrades {
    param(
        [Parameter(Mandatory = $true)]$Trades,
        [Parameter(Mandatory = $true)][int]$Limit
    )

    return @(
        $Trades |
        Sort-Object pubDate -Descending |
        Select-Object -First $Limit |
        ForEach-Object {
            [pscustomobject]@{
                assetType       = [string]$_.assetType
                txId            = $_._txId
                ticker          = Get-TickerLabel -Trade $_
                issuerName      = [string]$_.issuer.issuerName
                sector          = [string]$_.issuer.sector
                politician      = Get-PoliticianName -Trade $_
                party           = [string]$_.politician.party
                chamber         = [string]$_.chamber
                owner           = [string]$_.owner
                txType          = [string]$_.txType
                value           = [double]$_.value
                price           = [double]$_.price
                tradeDate       = [string]$_.txDate
                publicationDate = [string]$_.pubDate
                reportingGap    = [int]$_.reportingGap
            }
        }
    )
}

function Build-ApiPayload {
    param(
        [Parameter(Mandatory = $true)][string[]]$AssetTypes,
        [Parameter(Mandatory = $true)][int]$PagesToFetch
    )

    $batch = Get-CapitolTradesBatch -AssetTypes $AssetTypes -PagesToFetch $PagesToFetch
    $assetSummaries = @($batch.assetSummaries | ForEach-Object { Get-AssetSummary -AssetBatch $_ })
    $allTrades = ConvertTo-FlatArray $batch.trades

    $overallBuy = @($allTrades | Where-Object { $_.txType -eq "buy" }).Count
    $overallSell = @($allTrades | Where-Object { $_.txType -eq "sell" }).Count
    $overallDistinctIssuers = @($allTrades | Select-Object -ExpandProperty _issuerId -Unique).Count
    $overallDistinctPoliticians = @($allTrades | Select-Object -ExpandProperty _politicianId -Unique).Count

    return [pscustomobject]@{
        generatedAt  = (Get-Date).ToUniversalTime().ToString("o")
        sourceUrl    = "https://www.capitoltrades.com/trades?assetType=crypto&assetType=stock"
        pagesFetched = $PagesToFetch
        assetTypes   = $AssetTypes
        notes        = @(
            "Signals are heuristic watchlists based on recent Capitol Trades activity, not investment advice.",
            "Mixed summaries are assembled from separate stock and crypto queries because the embedded trade rows do not expose asset type directly."
        )
        overview     = [pscustomobject]@{
            fetchedTrades       = $allTrades.Count
            buyCount            = $overallBuy
            sellCount           = $overallSell
            distinctIssuers     = $overallDistinctIssuers
            distinctPoliticians = $overallDistinctPoliticians
            latestPublication   = ($allTrades | Sort-Object pubDate -Descending | Select-Object -First 1).pubDate
            latestTradeDate     = ($allTrades | Sort-Object txDate -Descending | Select-Object -First 1).txDate
        }
        assets       = $assetSummaries
        recentTrades = Get-RecentTrades -Trades $allTrades -Limit 30
    }
}

function Handle-ApiRequest {
    param(
        [Parameter(Mandatory = $true)]$Context
    )

    $query = Get-QueryParameters -QueryString $Context.Request.Url.Query
    $assetTypes = Normalize-AssetTypes -RequestedTypes $query["assetType"]
    $pages = 3

    if ($query.ContainsKey("pages")) {
        $parsedPages = 0
        if ([int]::TryParse($query["pages"][0], [ref]$parsedPages)) {
            $pages = [math]::Min([math]::Max($parsedPages, 1), 10)
        }
    }

    $payload = Build-ApiPayload -AssetTypes $assetTypes -PagesToFetch $pages
    Send-JsonResponse -Context $Context -StatusCode 200 -Payload $payload
}

function Handle-Request {
    param(
        [Parameter(Mandatory = $true)]$Context
    )

    $path = $Context.Request.Url.AbsolutePath

    switch ($path) {
        "/" {
            Send-FileResponse -Context $Context -Path (Join-Path $script:PublicDir "index.html") -ContentType "text/html"
            return
        }
        "/styles.css" {
            Send-FileResponse -Context $Context -Path (Join-Path $script:PublicDir "styles.css") -ContentType "text/css"
            return
        }
        "/app.js" {
            Send-FileResponse -Context $Context -Path (Join-Path $script:PublicDir "app.js") -ContentType "application/javascript"
            return
        }
        "/api/summary" {
            Handle-ApiRequest -Context $Context
            return
        }
        default {
            Send-TextResponse -Context $Context -StatusCode 404 -ContentType "text/plain" -Content "Not found"
        }
    }
}

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()

Write-Host "Capitol Trades watcher running at http://localhost:$Port"

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()

        try {
            Handle-Request -Context $context
        }
        catch {
            $message = if ($_.Exception) { $_.Exception.Message } else { "Unknown error" }
            if ($context.Response.OutputStream.CanWrite) {
                Send-JsonResponse -Context $context -StatusCode 500 -Payload ([pscustomobject]@{
                    error = $message
                })
            }
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
}
