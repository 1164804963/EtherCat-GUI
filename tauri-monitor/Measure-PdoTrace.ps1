param([Parameter(Mandatory=$true)][string]$Path)

$ErrorActionPreference = 'Stop'
$invariant = [Globalization.CultureInfo]::InvariantCulture
$intervals = [Collections.Generic.List[double]]::new()
$exchanges = [Collections.Generic.List[double]]::new()
$phases = [ordered]@{
    timer_return_offset_us = [Collections.Generic.List[double]]::new()
    dispatch_late_us = [Collections.Generic.List[double]]::new()
    al_before_exchange_us = [Collections.Generic.List[double]]::new()
    send_us = [Collections.Generic.List[double]]::new()
    receive_us = [Collections.Generic.List[double]]::new()
}
$count = 0
$bad = 0
$skipped = 0L
$schedulerLeads = [Collections.Generic.SortedSet[int]]::new()
$previous = $null
$elapsed = 0.0
$captureWall = $null
$processCpu = $null
$alCodes = [Collections.Generic.SortedSet[string]]::new()
$firstAlError = $null

$resolved = (Resolve-Path -LiteralPath $Path).Path
$reader = [System.IO.StreamReader]::new($resolved, [System.Text.Encoding]::UTF8, $true, 65536)
try {
    $headerLine = $reader.ReadLine()
    if ([string]::IsNullOrWhiteSpace($headerLine)) {
        throw 'The PDO timing trace CSV is empty.'
    }
    $headers = $headerLine.Split(',')
    $col = @{}
    for ($i = 0; $i -lt $headers.Length; $i++) {
        $col[$headers[$i].Trim().Trim('"')] = $i
    }

    $iElapsed   = $col['elapsed_us']
    $iInterval  = $col['interval_us']
    $iExchange  = $col['exchange_us']
    $iWkc       = $col['wkc']
    $iExpected  = $col['expected_wkc']
    $iSkipped   = $col['skipped_slots']
    $iLead      = if ($col.ContainsKey('scheduler_spin_lead_us')) { $col['scheduler_spin_lead_us'] } else { -1 }
    $iWall      = if ($col.ContainsKey('capture_wall_seconds')) { $col['capture_wall_seconds'] } else { -1 }
    $iCpu       = if ($col.ContainsKey('process_cpu_percent')) { $col['process_cpu_percent'] } else { -1 }
    $iAlCode    = if ($col.ContainsKey('al_status_code')) { $col['al_status_code'] } else { -1 }

    $phaseIndices = @()
    foreach ($key in $phases.Keys) {
        if ($col.ContainsKey($key)) {
            $phaseIndices += ,@($key, $col[$key], $phases[$key], ($key -eq 'al_before_exchange_us'))
        }
    }

    while ($null -ne ($line = $reader.ReadLine())) {
        if ($line.Length -eq 0) { continue }
        $fields = $line.Split(',')
        $len = $fields.Length
        $count++

        if ($iInterval -lt $len -and $fields[$iInterval].Length -gt 0) {
            $intervals.Add([double]::Parse($fields[$iInterval], $invariant))
        }
        $exchanges.Add([double]::Parse($fields[$iExchange], $invariant))

        if ($count -eq 1) {
            if ($iWall -ge 0 -and $iWall -lt $len -and $fields[$iWall].Length -gt 0) {
                $captureWall = [double]::Parse($fields[$iWall], $invariant)
            }
            if ($iCpu -ge 0 -and $iCpu -lt $len -and $fields[$iCpu].Length -gt 0) {
                $processCpu = [double]::Parse($fields[$iCpu], $invariant)
            }
        }

        if ($iLead -ge 0 -and $iLead -lt $len -and $fields[$iLead].Length -gt 0) {
            [void]$schedulerLeads.Add([int]$fields[$iLead])
        }

        foreach ($entry in $phaseIndices) {
            $idx = $entry[1]
            if ($idx -lt $len -and $fields[$idx].Length -gt 0) {
                $value = [double]::Parse($fields[$idx], $invariant)
                if (-not $entry[3] -or $value -gt 0) { $entry[2].Add($value) }
            }
        }

        if ([int]$fields[$iWkc] -ne [int]$fields[$iExpected]) { $bad++ }
        $total = [long]$fields[$iSkipped]
        if ($null -ne $previous -and $total -ge $previous) { $skipped += $total - $previous }
        $previous = $total
        $elapsed = [double]::Parse($fields[$iElapsed], $invariant)

        if ($iAlCode -ge 0 -and $iAlCode -lt $len -and $fields[$iAlCode].Length -eq 6) {
            $code = $fields[$iAlCode]
            if ($code -match '^0x[0-9a-fA-F]{4}$' -and $code -ne '0x0000') {
                [void]$alCodes.Add($code.ToUpperInvariant().Replace('0X', '0x'))
                if ($null -eq $firstAlError) { $firstAlError = [Math]::Round($elapsed / 1000000, 6) }
            }
        }
    }
} finally {
    $reader.Dispose()
}

if ($count -lt 2 -or $intervals.Count -eq 0) { throw 'The PDO timing trace needs at least two samples with a measured interval.' }
$intervals.Sort()
$exchanges.Sort()

function Get-Percentile($Values, [double]$Fraction) {
    $rank = [Math]::Max(0, [int][Math]::Ceiling($Values.Count * $Fraction) - 1)
    [Math]::Round($Values[$rank], 3)
}

$summary = [ordered]@{
    Samples = $count
    DurationSeconds = [Math]::Round($elapsed / 1000000, 3)
    PdoRateHz = if ($elapsed -gt 0) { [Math]::Round(($count - 1) * 1000000.0 / $elapsed, 2) } else { $null }
    IntervalP50Us = Get-Percentile $intervals 0.5
    IntervalP99Us = Get-Percentile $intervals 0.99
    IntervalP999Us = Get-Percentile $intervals 0.999
    IntervalMaxUs = Get-Percentile $intervals 1
    ExchangeP99Us = Get-Percentile $exchanges 0.99
    ExchangeMaxUs = Get-Percentile $exchanges 1
    WkcMismatches = $bad
    SkippedSlots = $skipped
    SkippedSlotPercent = [Math]::Round(100.0 * $skipped / ($count - 1 + $skipped), 2)
}

if ($schedulerLeads.Count -gt 0) { $summary['SchedulerSpinLeadUs'] = @($schedulerLeads) -join ',' }
if ($null -ne $captureWall) { $summary['CaptureWallSeconds'] = $captureWall }
if ($null -ne $processCpu) { $summary['ProcessCpuPercent'] = $processCpu }
if ($alCodes.Count -gt 0) {
    $summary['NonZeroAlStatusCodes'] = @($alCodes) -join ','
    $summary['FirstNonZeroAlStatusSeconds'] = $firstAlError
}

foreach ($key in $phases.Keys) {
    $values = $phases[$key]
    if ($values.Count -eq 0) { continue }
    $values.Sort()
    $summary["$($key)_samples"] = $values.Count
    $summary["$($key)_p50"] = Get-Percentile $values 0.5
    $summary["$($key)_p99"] = Get-Percentile $values 0.99
    $summary["$($key)_max"] = Get-Percentile $values 1
}
[pscustomobject]$summary
