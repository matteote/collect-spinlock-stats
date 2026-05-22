<#
.SYNOPSIS
    Converts a spinlock deltas CSV file into a Windows Performance Monitor (PDH-CSV 4.0) compatible CSV log.

.DESCRIPTION
    This script reads a pivoted/chronological list of spinlock deltas, transposes (pivots) the data so that
    there is exactly one row per unique Timestamp, and reformats the columns to follow the Windows Performance Monitor
    PDH-CSV 4.0 log file specification:
    
    Header format:
    "(PDH-CSV 4.0)","\\<ComputerName>\<ObjectName>(<InstanceName>)\<CounterName>"...
    
    Data format:
    "MM/dd/yyyy HH:mm:ss.fff","<CounterValue1>","<CounterValue2>"...

    This allows the output file to be loaded directly into Windows Performance Monitor (perfmon) for graphical visualization.

.PARAMETER InputPath
    The path to the input CSV file containing spinlock deltas. Default is ".\spinlock_deltas.csv".

.PARAMETER OutputPath
    The path to the output Perfmon-compatible CSV file. Default is ".\spinlock_perfmon.csv".

.PARAMETER ComputerName
    The computer name to use in the Perfmon counter paths. Default is the local $env:COMPUTERNAME.

.EXAMPLE
    .\Convert-SpinlockDeltasToPerfmon.ps1 -InputPath ".\spinlock_deltas.csv" -OutputPath ".\spinlock_perfmon.csv"
#>
[CmdletBinding()]
param (
    [Parameter()]
    [string]$InputPath = ".\spinlock_deltas.csv",

    [Parameter()]
    [string]$OutputPath = ".\spinlock_perfmon.csv",

    [Parameter()]
    [string]$ComputerName = $env:COMPUTERNAME
)

# Set up clean exit on errors
$ErrorActionPreference = "Stop"

$AbsoluteInputPath = [System.IO.Path]::GetFullPath($InputPath)
$AbsoluteOutputPath = [System.IO.Path]::GetFullPath($OutputPath)

if (-not (Test-Path $AbsoluteInputPath)) {
    Write-Error "Input file not found: $AbsoluteInputPath"
    return
}

# Display a premium startup banner
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "         Perfmon CSV Format Converter                     " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Input File:    $AbsoluteInputPath" -ForegroundColor White
Write-Host "  Output File:   $AbsoluteOutputPath" -ForegroundColor White
Write-Host "  Computer:      $ComputerName" -ForegroundColor White
Write-Host "==========================================================" -ForegroundColor Cyan

# Read deltas CSV
Write-Host "Reading delta stats from CSV..." -ForegroundColor Gray
$RawDeltas = Import-Csv -Path $AbsoluteInputPath

# Get unique sorted timestamps and spinlock names
$UniqueTimestamps = $RawDeltas | Select-Object -ExpandProperty Timestamp -Unique | Sort-Object
$UniqueSpinlocks = $RawDeltas | Select-Object -ExpandProperty Name -Unique | Sort-Object

Write-Host "Found $($UniqueTimestamps.Count) samples and $($UniqueSpinlocks.Count) unique spinlocks." -ForegroundColor Gray

# Define the counters to include (matching the CSV property names)
$CounterNames = @(
    "Collisions",
    "CollisionsPerSec",
    "Spins",
    "SpinsPerSec",
    "SpinsPerCollision",
    "Backoffs",
    "BackoffsPerSec",
    "SleepTime",
    "SleepTimePerSec"
)

# Build the Perfmon CSV Header
# Column 1 header is: "(PDH-CSV 4.0)"
$HeaderLine = [System.Collections.Generic.List[string]]::new()
$HeaderLine.Add('"(PDH-CSV 4.0)"')

# For each unique spinlock and counter, create the header path:
# "\\ComputerName\Spinlock(InstanceName)\CounterName"
foreach ($Spinlock in $UniqueSpinlocks) {
    foreach ($Counter in $CounterNames) {
        $Path = "\\$ComputerName\Spinlock($Spinlock)\$Counter"
        $HeaderLine.Add("""$Path""")
    }
}

$OutputLines = [System.Collections.Generic.List[string]]::new()
$HeaderRowString = $HeaderLine -join ","
$OutputLines.Add($HeaderRowString)

# Index the rows by "Timestamp_SpinlockName" to get O(1) lookups during pivoting
Write-Host "Indexing data for high-performance pivot..." -ForegroundColor Gray
$Lookup = @{}
foreach ($Row in $RawDeltas) {
    $Key = "$($Row.Timestamp)_$($Row.Name)"
    $Lookup[$Key] = $Row
}

Write-Host "Pivoting data to Perfmon format..." -ForegroundColor Gray
$TotalRowsWritten = 0

foreach ($Timestamp in $UniqueTimestamps) {
    # The timestamp in spinlock_deltas is in "yyyy-MM-dd HH:mm:ss.fff" format.
    # Convert it to the standard Perfmon "MM/dd/yyyy HH:mm:ss.fff" format and wrap in double quotes.
    $Dt = [DateTime]::ParseExact($Timestamp, "yyyy-MM-dd HH:mm:ss.fff", $null)
    $PerfmonTimestamp = $Dt.ToString("MM/dd/yyyy HH:mm:ss.fff")
    $DataLine = [System.Collections.Generic.List[string]]::new()
    $DataLine.Add("""$PerfmonTimestamp""")

    foreach ($Spinlock in $UniqueSpinlocks) {
        $Key = "${Timestamp}_$Spinlock"
        if ($Lookup.ContainsKey($Key)) {
            $Row = $Lookup[$Key]
            foreach ($Counter in $CounterNames) {
                # Add counter value wrapped in quotes
                $Val = $Row.$Counter
                if ($null -eq $Val -or $Val -eq "") {
                    $Val = "0"
                }
                $DataLine.Add("""$Val""")
            }
        } else {
            # Spinlock was not present in this sample, default all its counters to "0"
            foreach ($Counter in $CounterNames) {
                $DataLine.Add("""0""")
            }
        }
    }

    $DataRowString = $DataLine -join ","
    $OutputLines.Add($DataRowString)
    $TotalRowsWritten++
}

# Write all lines to the output file at once to avoid Windows file lock race conditions
Set-Content -Path $AbsoluteOutputPath -Value $OutputLines -Encoding ASCII

Write-Host "`nConversion completed successfully!" -ForegroundColor Green
Write-Host "Wrote $TotalRowsWritten pivoted samples to $OutputPath" -ForegroundColor Green
Write-Host "You can now load this file in Perfmon -> Source -> Log Files." -ForegroundColor Gray
