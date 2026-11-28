param(
    [int]$Port = 0
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RootDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PublicDir = [System.IO.Path]::GetFullPath((Join-Path $RootDir "public"))
$EnvFile = Join-Path $RootDir ".env"
$ModelId = "openai/gpt-oss-120b"

function Load-DotEnv {
    param([string]$Path)
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path)) {
        return $map
    }
    foreach ($rawLine in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith("#")) {
            continue
        }
        $eqIndex = $line.IndexOf("=")
        if ($eqIndex -lt 1) {
            continue
        }
        $key = $line.Substring(0, $eqIndex).Trim()
        $val = $line.Substring($eqIndex + 1).Trim()
        if (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))) {
            if ($val.Length -ge 2) {
                $val = $val.Substring(1, $val.Length - 2)
            }
        }
        $map[$key] = $val
    }
    return $map
}

$dotEnv = Load-DotEnv -Path $EnvFile
$ApiKey = if ($env:GROQ_API_KEY) { $env:GROQ_API_KEY } elseif ($dotEnv.ContainsKey("GROQ_API_KEY")) { $dotEnv["GROQ_API_KEY"] } else { "" }

if ($Port -le 0) {
    if ($env:PORT -and ($env:PORT -as [int])) {
        $Port = [int]$env:PORT
    } elseif ($dotEnv.ContainsKey("PORT") -and ($dotEnv["PORT"] -as [int])) {
        $Port = [int]$dotEnv["PORT"]
    } else {
        $Port = 8080
    }
}

$MimeTypes = @{
    ".html" = "text/html; charset=utf-8"
    ".css"  = "text/css; charset=utf-8"
    ".js"   = "application/javascript; charset=utf-8"
    ".json" = "application/json; charset=utf-8"
    ".svg"  = "image/svg+xml"
    ".png"  = "image/png"
    ".ico"  = "image/x-icon"
    ".txt"  = "text/plain; charset=utf-8"
}

$StatusReasons = @{
    200 = "OK"
    400 = "Bad Request"
    403 = "Forbidden"
    404 = "Not Found"
    405 = "Method Not Allowed"
    500 = "Internal Server Error"
    502 = "Bad Gateway"
}

function Send-HttpBytes {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [string]$ContentType,
        [byte[]]$Bytes,
        [bool]$HeadOnly = $false
    )
    $reason = if ($StatusReasons.ContainsKey($StatusCode)) { $StatusReasons[$StatusCode] } else { "OK" }
    $headerText = "HTTP/1.1 $StatusCode $reason`r`n" +
                  "Content-Type: $ContentType`r`n" +
                  "Content-Length: $($Bytes.Length)`r`n" +
                  "Cache-Control: no-store`r`n" +
                  "X-Content-Type-Options: nosniff`r`n" +
                  "Connection: close`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($headerText)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if (-not $HeadOnly -and $Bytes.Length -gt 0) {
        $Stream.Write($Bytes, 0, $Bytes.Length)
    }
    $Stream.Flush()
}

function Send-HttpJson {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [object]$Payload
    )
    $json = if ($Payload -is [string]) { $Payload } else { $Payload | ConvertTo-Json -Depth 10 -Compress }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Send-HttpBytes -Stream $Stream -StatusCode $StatusCode -ContentType "application/json; charset=utf-8" -Bytes $bytes
}

function Find-HeaderEnd {
    param([byte[]]$Buffer, [int]$Length)
    for ($i = 0; $i -le ($Length - 4); $i++) {
        if ($Buffer[$i] -eq 13 -and $Buffer[$i + 1] -eq 10 -and $Buffer[$i + 2] -eq 13 -and $Buffer[$i + 3] -eq 10) {
            return $i
        }
    }
    return -1
}

function Read-HttpRequest {
    param([System.Net.Sockets.NetworkStream]$Stream)
    $Stream.ReadTimeout = 15000
    $ms = New-Object System.IO.MemoryStream
    $chunk = New-Object byte[] 8192
    $headerEnd = -1

    while ($true) {
        $read = $Stream.Read($chunk, 0, $chunk.Length)
        if ($read -le 0) { break }
        $ms.Write($chunk, 0, $read)
        $buf = $ms.GetBuffer()
        $len = [int]$ms.Length
        $headerEnd = Find-HeaderEnd -Buffer $buf -Length $len
        if ($headerEnd -ge 0) { break }
        if ($len -gt 65536) { throw "Request headers too large" }
    }

    if ($headerEnd -lt 0) { return $null }

    $allBytes = $ms.ToArray()
    $headerText = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd)
    $lines = $headerText -split "`r`n"
    if ($lines.Count -eq 0) { return $null }

    $reqParts = $lines[0].Split(" ")
    if ($reqParts.Count -lt 2) { return $null }

    $method = $reqParts[0].ToUpperInvariant()
    $target = $reqParts[1]

    $headers = @{}
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $colon = $lines[$i].IndexOf(":")
        if ($colon -gt 0) {
            $hName = $lines[$i].Substring(0, $colon).Trim().ToLowerInvariant()
            $hVal = $lines[$i].Substring($colon + 1).Trim()
            $headers[$hName] = $hVal
        }
    }

    $contentLength = 0
    if ($headers.ContainsKey("content-length")) {
        [void][int]::TryParse($headers["content-length"], [ref]$contentLength)
    }

    $bodyStart = $headerEnd + 4
    $bodyStream = New-Object System.IO.MemoryStream
    $alreadyRead = $allBytes.Length - $bodyStart
    if ($alreadyRead -gt 0) {
        $take = if ($contentLength -gt 0) { [Math]::Min($alreadyRead, $contentLength) } else { $alreadyRead }
        $bodyStream.Write($allBytes, $bodyStart, $take)
    }

    while ($bodyStream.Length -lt $contentLength) {
        $remaining = $contentLength - [int]$bodyStream.Length
        $toRead = [Math]::Min($chunk.Length, $remaining)
        $read = $Stream.Read($chunk, 0, $toRead)
        if ($read -le 0) { break }
        $bodyStream.Write($chunk, 0, $read)
    }

    $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyStream.ToArray())
    return @{
        Method  = $method
        Path    = $target.Split("?")[0]
        Headers = $headers
        Body    = $bodyText
    }
}

function Invoke-GroqChat {
    param(
        [string]$RequestJson,
        [string]$Key
    )
    $parsed = $RequestJson | ConvertFrom-Json
    if (-not $parsed.messages -or $parsed.messages.Count -eq 0) {
        return @{ Status = 400; Body = '{"error":{"message":"messages array is required"}}' }
    }

    $bodyObj = [ordered]@{
        model                 = $ModelId
        messages              = @($parsed.messages)
        temperature           = if ($null -ne $parsed.temperature) { [double]$parsed.temperature } else { 0.4 }
        max_completion_tokens = if ($null -ne $parsed.max_completion_tokens) { [int]$parsed.max_completion_tokens } else { 4096 }
        reasoning_effort      = if ($parsed.reasoning_effort) { [string]$parsed.reasoning_effort } else { "medium" }
        include_reasoning     = $false
    }

    if ($null -ne $parsed.response_format) {
        $bodyObj["response_format"] = $parsed.response_format
    }

    $outboundJson = $bodyObj | ConvertTo-Json -Depth 12 -Compress
    $outboundBytes = [System.Text.Encoding]::UTF8.GetBytes($outboundJson)

    $webReq = [System.Net.HttpWebRequest]::Create("https://api.groq.com/openai/v1/chat/completions")
    $webReq.Method = "POST"
    $webReq.ContentType = "application/json; charset=utf-8"
    $webReq.Headers.Add("Authorization", "Bearer $Key")
    $webReq.Timeout = 90000
    $webReq.ReadWriteTimeout = 90000
    $webReq.ContentLength = $outboundBytes.Length

    $reqStream = $webReq.GetRequestStream()
    try {
        $reqStream.Write($outboundBytes, 0, $outboundBytes.Length)
    } finally {
        $reqStream.Close()
    }

    try {
        $webResp = $webReq.GetResponse()
        try {
            $reader = New-Object System.IO.StreamReader($webResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            try {
                $respText = $reader.ReadToEnd()
                return @{ Status = [int]$webResp.StatusCode; Body = $respText }
            } finally {
                $reader.Close()
            }
        } finally {
            $webResp.Close()
        }
    } catch [System.Net.WebException] {
        $errResp = $_.Exception.Response
        if ($null -ne $errResp) {
            $statusCode = [int]$errResp.StatusCode
            $errReader = New-Object System.IO.StreamReader($errResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            try {
                $errText = $errReader.ReadToEnd()
                if ([string]::IsNullOrWhiteSpace($errText)) {
                    $errText = (@{ error = @{ message = $_.Exception.Message } } | ConvertTo-Json -Compress)
                }
                return @{ Status = $statusCode; Body = $errText }
            } finally {
                $errReader.Close()
                $errResp.Close()
            }
        }
        $msg = (@{ error = @{ message = $_.Exception.Message } } | ConvertTo-Json -Compress)
        return @{ Status = 502; Body = $msg }
    }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
try {
    $listener.Start()
} catch {
    Write-Error "Failed to start server on http://localhost:$Port : $($_.Exception.Message)"
    exit 1
}

Write-Host "AI Career Assistant running at http://localhost:$Port" -ForegroundColor Green
Write-Host "Model: $ModelId | Resume storage: disabled (in-memory only)" -ForegroundColor Cyan
Write-Host "Press Ctrl+C to stop."

try {
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $req = Read-HttpRequest -Stream $stream
            if ($null -eq $req) { continue }

            $rawPath = $req.Path
            $method = $req.Method

            if ($rawPath -eq "/api/health" -and $method -eq "GET") {
                Send-HttpJson -Stream $stream -StatusCode 200 -Payload @{
                    ok         = $true
                    model      = $ModelId
                    configured = (-not [string]::IsNullOrWhiteSpace($ApiKey))
                    storage    = "none"
                }
                continue
            }

            if ($rawPath -eq "/api/chat" -and $method -eq "POST") {
                if ([string]::IsNullOrWhiteSpace($ApiKey)) {
                    Send-HttpJson -Stream $stream -StatusCode 500 -Payload @{
                        error = @{ message = "GROQ_API_KEY is not configured in .env or environment variables." }
                    }
                    continue
                }

                $result = Invoke-GroqChat -RequestJson $req.Body -Key $ApiKey
                Send-HttpJson -Stream $stream -StatusCode $result.Status -Payload $result.Body
                continue
            }

            if ($method -ne "GET" -and $method -ne "HEAD") {
                Send-HttpJson -Stream $stream -StatusCode 405 -Payload @{
                    error = @{ message = "Method not allowed" }
                }
                continue
            }

            $relativePath = if ($rawPath -eq "/") { "index.html" } else { $rawPath.TrimStart("/") }
            $relativePath = [System.Uri]::UnescapeDataString($relativePath).Replace("/", [System.IO.Path]::DirectorySeparatorChar)
            $fullPath = [System.IO.Path]::GetFullPath((Join-Path $PublicDir $relativePath))
            $publicPrefix = $PublicDir + [System.IO.Path]::DirectorySeparatorChar

            if (-not $fullPath.StartsWith($publicPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                Send-HttpJson -Stream $stream -StatusCode 403 -Payload @{
                    error = @{ message = "Forbidden" }
                }
                continue
            }

            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
                Send-HttpJson -Stream $stream -StatusCode 404 -Payload @{
                    error = @{ message = "Not found" }
                }
                continue
            }

            $ext = [System.IO.Path]::GetExtension($fullPath).ToLowerInvariant()
            $contentType = if ($MimeTypes.ContainsKey($ext)) { $MimeTypes[$ext] } else { "application/octet-stream" }
            $fileBytes = [System.IO.File]::ReadAllBytes($fullPath)
            Send-HttpBytes -Stream $stream -StatusCode 200 -ContentType $contentType -Bytes $fileBytes -HeadOnly ($method -eq "HEAD")
        } catch {
            try {
                if ($null -ne $stream -and $stream.CanWrite) {
                    Send-HttpJson -Stream $stream -StatusCode 500 -Payload @{
                        error = @{ message = "Internal server error" }
                    }
                }
            } catch {
                # Ignore broken pipe
            }
        } finally {
            $client.Close()
        }
    }
} finally {
    $listener.Stop()
}
