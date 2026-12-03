Set-StrictMode -Version Latest

function New-KelivelaClient {
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$Token,
        [int]$TimeoutSeconds = 10
    )
    if ([string]::IsNullOrWhiteSpace($BaseUrl)) { throw 'baseUrl is required' }
    if ([string]::IsNullOrWhiteSpace($Token)) { throw 'token is required' }
    [pscustomobject]@{
        BaseUrl = $BaseUrl.TrimEnd('/') + '/sandbox/v1'
        Token = $Token
        TimeoutSeconds = $TimeoutSeconds
    }
}

function Invoke-KelivelaRequest {
    param(
        [Parameter(Mandatory = $true)]$Client,
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $true)][string]$Path,
        $Body = $null,
        [string]$IdempotencyKey = ''
    )
    $headers = @{ Authorization = "Bearer $($Client.Token)" }
    if ($IdempotencyKey) { $headers['Idempotency-Key'] = $IdempotencyKey }
    $params = @{
        Method = $Method
        Uri = $Client.BaseUrl + $Path
        Headers = $headers
        SkipHttpErrorCheck = $true
        StatusCodeVariable = 'status'
        TimeoutSec = $Client.TimeoutSeconds
    }
    if ($null -ne $Body) {
        $params['ContentType'] = 'application/json'
        $params['Body'] = ($Body | ConvertTo-Json -Depth 20 -Compress)
    }
    $value = Invoke-RestMethod @params
    if ($status -lt 200 -or $status -ge 300) {
        $code = if ($value.error.code) { $value.error.code } else { 'UNAVAILABLE' }
        $message = if ($value.error.message) { $value.error.message } else { "unexpected status $status" }
        $errorRecord = [System.Exception]::new("kelivela: ${code}: ${message}")
        $errorRecord.Data['Status'] = $status
        $errorRecord.Data['Code'] = $code
        throw $errorRecord
    }
    if ($null -eq $value -or $value -eq '') { return @{} }
    return $value
}

function Get-KelivelaInfo {
    param($Client)
    Invoke-KelivelaRequest -Client $Client -Method GET -Path '/info'
}

function New-KelivelaSandbox {
    param($Client, [string]$IdempotencyKey, $Request)
    if ([string]::IsNullOrWhiteSpace($IdempotencyKey)) { throw 'idempotencyKey is required' }
    Invoke-KelivelaRequest -Client $Client -Method POST -Path '/sandboxes' -Body $Request -IdempotencyKey $IdempotencyKey
}

function Get-KelivelaSandbox {
    param($Client, [string]$SandboxId)
    Invoke-KelivelaRequest -Client $Client -Method GET -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))"
}

function Wait-KelivelaSandbox {
    param($Client, [string]$SandboxId, [double]$TimeoutSeconds = 30, [switch]$Closed)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        $value = Get-KelivelaSandbox -Client $Client -SandboxId $SandboxId
        $states = if ($Closed) { @('closed', 'failed', 'cleanup_unknown') } else { @('ready', 'closed', 'failed', 'cleanup_unknown') }
        if ($states -contains $value.state) { return $value }
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "kelivela: DEADLINE_EXCEEDED: sandbox $SandboxId remained $($value.state)"
        }
        Start-Sleep -Milliseconds 50
    }
}

function Close-KelivelaSandbox {
    param($Client, [string]$SandboxId, [string]$IdempotencyKey)
    if ([string]::IsNullOrWhiteSpace($IdempotencyKey)) { throw 'idempotencyKey is required' }
    Invoke-KelivelaRequest -Client $Client -Method POST -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/close" -IdempotencyKey $IdempotencyKey
}

function Set-KelivelaFile {
    param($Client, [string]$SandboxId, [string]$Path, [byte[]]$Data, [string]$ExpectedVersion = '')
    $body = @{ contentBase64 = [Convert]::ToBase64String($Data) }
    if ($ExpectedVersion) { $body['expectedVersion'] = $ExpectedVersion }
    Invoke-KelivelaRequest -Client $Client -Method PUT -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/files?path=$([uri]::EscapeDataString($Path))" -Body $body
}

function Get-KelivelaFile {
    param($Client, [string]$SandboxId, [string]$Path)
    $value = Invoke-KelivelaRequest -Client $Client -Method GET -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/files?path=$([uri]::EscapeDataString($Path))"
    [pscustomobject]@{
        Data = [Convert]::FromBase64String($value.contentBase64)
        Entry = $value
    }
}

function Get-KelivelaEntries {
    param($Client, [string]$SandboxId, [string]$Path = '')
    $value = Invoke-KelivelaRequest -Client $Client -Method GET -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/entries?path=$([uri]::EscapeDataString($Path))"
    @($value.entries)
}

function Remove-KelivelaFile {
    param($Client, [string]$SandboxId, [string]$Path, [switch]$Recursive)
    $suffix = if ($Recursive) { '&recursive=true' } else { '' }
    Invoke-KelivelaRequest -Client $Client -Method DELETE -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/files?path=$([uri]::EscapeDataString($Path))$suffix" | Out-Null
}

function New-KelivelaOperation {
    param($Client, [string]$SandboxId, [string]$IdempotencyKey, $Request)
    if ([string]::IsNullOrWhiteSpace($IdempotencyKey)) { throw 'idempotencyKey is required' }
    Invoke-KelivelaRequest -Client $Client -Method POST -Path "/sandboxes/$([uri]::EscapeDataString($SandboxId))/operations" -Body $Request -IdempotencyKey $IdempotencyKey
}

function Wait-KelivelaOperation {
    param($Client, [string]$OperationId, [double]$TimeoutSeconds = 30)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        $value = Invoke-KelivelaRequest -Client $Client -Method GET -Path "/operations/$([uri]::EscapeDataString($OperationId))"
        if (@('succeeded', 'failed', 'canceled', 'outcome_unknown') -contains $value.state) { return $value }
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "kelivela: DEADLINE_EXCEEDED: operation $OperationId remained $($value.state)"
        }
        Start-Sleep -Milliseconds 50
    }
}

Export-ModuleMember -Function *
