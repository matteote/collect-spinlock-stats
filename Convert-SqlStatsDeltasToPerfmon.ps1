<#
.SYNOPSIS
    Converts SQL statistics deltas CSV files into Windows Performance Monitor (PDH-CSV 4.0) compatible CSV logs.

.DESCRIPTION
    This script reads one or more pivoted/chronological lists of deltas (spinlocks or wait stats), transposes (pivots) each
    dataset so that there is exactly one row per unique Timestamp, and reformats the columns to follow the Windows
    Performance Monitor PDH-CSV 4.0 log file specification.

    This allows the output files to be loaded directly into Windows Performance Monitor (perfmon) for graphical visualization.

.PARAMETER InputPath
    An array of paths to the input CSV files containing deltas. Default is @(".\spinlock_deltas.csv", ".\wait_deltas.csv").
    If called without arguments, it will process whichever default files exist in the current directory.

.PARAMETER OutputPath
    The path to the output Perfmon-compatible CSV file. If multiple input files are processed, or if not specified,
    it automatically derives the output path by replacing "deltas" with "perfmon" in each input filename.

.PARAMETER ComputerName
    The computer name to use in the Perfmon counter paths. Default is the local $env:COMPUTERNAME.

.EXAMPLE
    .\Convert-SqlStatsDeltasToPerfmon.ps1
    Automatically detects and converts both .\spinlock_deltas.csv and .\wait_deltas.csv if they exist.

.EXAMPLE
    .\Convert-SqlStatsDeltasToPerfmon.ps1 -InputPath ".\custom_deltas.csv" -OutputPath ".\custom_perfmon.csv"
#>
[CmdletBinding()]
param (
    [Parameter()]
    [string[]]$InputPath = @(".\spinlock_deltas.csv", ".\wait_deltas.csv"),

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [string]$ComputerName = $env:COMPUTERNAME
)

# Set up clean exit on errors
$ErrorActionPreference = "Stop"

$DefaultInputs = @(".\spinlock_deltas.csv", ".\wait_deltas.csv")
$ExplicitlyProvided = $PSBoundParameters.ContainsKey('InputPath')

# Resolve files to process
$FilesToProcess = @()
if ($ExplicitlyProvided) {
    foreach ($Path in $InputPath) {
        $FullPath = [System.IO.Path]::GetFullPath($Path)
        if (-not (Test-Path $FullPath)) {
            Write-Error "Input file not found: $FullPath"
            return
        }
        $FilesToProcess += $FullPath
    }
} else {
    foreach ($Path in $DefaultInputs) {
        $FullPath = [System.IO.Path]::GetFullPath($Path)
        if (Test-Path $FullPath) {
            $FilesToProcess += $FullPath
        }
    }
}

if ($FilesToProcess.Count -eq 0) {
    if ($ExplicitlyProvided) {
        Write-Error "None of the specified input files were found."
    } else {
        Write-Warning "Neither default deltas file was found: $( ($DefaultInputs | ForEach-Object { [System.IO.Path]::GetFullPath($_) }) -join ', ' )"
    }
    return
}

# Display a premium startup banner
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "         Perfmon CSV Format Converter                     " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Computer:      $ComputerName" -ForegroundColor White

foreach ($CurrentInputPath in $FilesToProcess) {
    Write-Host "Processing: $CurrentInputPath" -ForegroundColor Cyan

    # Read deltas CSV
    $RawDeltas = Import-Csv -Path $CurrentInputPath

    if ($RawDeltas.Count -eq 0) {
        Write-Host "  The input CSV file is empty. Skipping." -ForegroundColor Yellow
        Write-Host "----------------------------------------------------------" -ForegroundColor Gray
        continue
    }

    # Auto-detect schema based on columns
    $FirstRow = $RawDeltas[0]
    $IsWaitStats = $null -ne $FirstRow.WaitingTasksCount
    $IsSpinlock = $null -ne $FirstRow.Collisions

    if (-not $IsWaitStats -and -not $IsSpinlock) {
        Write-Warning "  Could not detect CSV schema. Ensure the CSV contains either 'Collisions' (spinlocks) or 'WaitingTasksCount' (wait stats)."
        Write-Host "----------------------------------------------------------" -ForegroundColor Gray
        continue
    }

    $ObjectName = if ($IsWaitStats) { "SQLWaitStats" } else { "Spinlock" }
    Write-Host "  Schema Type:   $ObjectName" -ForegroundColor Green

    # Resolve output path
    $CurrentOutputPath = $null
    if ($ExplicitlyProvided -and $FilesToProcess.Count -eq 1 -and $OutputPath) {
        $CurrentOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    } else {
        $InputDir = [System.IO.Path]::GetDirectoryName($CurrentInputPath)
        $InputFileName = [System.IO.Path]::GetFileNameWithoutExtension($CurrentInputPath)
        $InputExt = [System.IO.Path]::GetExtension($CurrentInputPath)

        if ($InputFileName -match "deltas$") {
            $OutputFileName = $InputFileName -replace "deltas$", "perfmon"
        } elseif ($InputFileName -match "_deltas$") {
            $OutputFileName = $InputFileName -replace "_deltas$", "_perfmon"
        } else {
            $OutputFileName = $InputFileName + "_perfmon"
        }
        $CurrentOutputPath = Join-Path $InputDir ($OutputFileName + $InputExt)
    }
    Write-Host "  Output File:   $CurrentOutputPath" -ForegroundColor White

    # Get unique sorted timestamps and names
    $UniqueTimestamps = $RawDeltas | Select-Object -ExpandProperty Timestamp -Unique | Sort-Object
    $UniqueInstances = $RawDeltas | Select-Object -ExpandProperty Name -Unique | Sort-Object

    Write-Host "  Found $($UniqueTimestamps.Count) samples and $($UniqueInstances.Count) unique instances." -ForegroundColor Gray

    # Define the counters to include based on type
    if ($IsWaitStats) {
        $CounterNames = @(
            "WaitingTasksCount",
            "WaitingTasksPerSec",
            "WaitTimeMs",
            "WaitTimeMsPerSec",
            "SignalWaitTimeMs",
            "SignalWaitTimeMsPerSec",
            "ResourceWaitTimeMs",
            "ResourceWaitTimeMsPerSec",
            "MaxWaitTimeMs",
            "AvgWaitMs",
            "AvgSignalWaitMs",
            "AvgResourceWaitMs"
        )
    } else {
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
    }

    # Build the Perfmon CSV Header
    $HeaderLine = [System.Collections.Generic.List[string]]::new()
    $HeaderLine.Add('"(PDH-CSV 4.0)"')

    # For each unique instance and counter, create the header path:
    # "\\ComputerName\ObjectName(InstanceName)\CounterName"
    foreach ($Instance in $UniqueInstances) {
        foreach ($Counter in $CounterNames) {
            $Path = "\\$ComputerName\$ObjectName($Instance)\$Counter"
            $HeaderLine.Add("""$Path""")
        }
    }

    $OutputLines = [System.Collections.Generic.List[string]]::new()
    $HeaderRowString = $HeaderLine -join ","
    $OutputLines.Add($HeaderRowString)

    # Index the rows by "Timestamp_Name" to get O(1) lookups during pivoting
    $Lookup = @{}
    foreach ($Row in $RawDeltas) {
        $Key = "$($Row.Timestamp)_$($Row.Name)"
        $Lookup[$Key] = $Row
    }

    Write-Host "  Pivoting data to Perfmon format..." -ForegroundColor Gray
    $TotalRowsWritten = 0

    foreach ($Timestamp in $UniqueTimestamps) {
        $Dt = [DateTime]::ParseExact($Timestamp, "yyyy-MM-dd HH:mm:ss.fff", $null)
        $PerfmonTimestamp = $Dt.ToString("MM/dd/yyyy HH:mm:ss.fff")
        $DataLine = [System.Collections.Generic.List[string]]::new()
        $DataLine.Add("""$PerfmonTimestamp""")

        foreach ($Instance in $UniqueInstances) {
            $Key = "${Timestamp}_$Instance"
            if ($Lookup.ContainsKey($Key)) {
                $Row = $Lookup[$Key]
                foreach ($Counter in $CounterNames) {
                    $Val = $Row.$Counter
                    if ($null -eq $Val -or $Val -eq "") {
                        $Val = "0"
                    }
                    $DataLine.Add("""$Val""")
                }
            } else {
                foreach ($Counter in $CounterNames) {
                    $DataLine.Add("""0""")
                }
            }
        }

        $DataRowString = $DataLine -join ","
        $OutputLines.Add($DataRowString)
        $TotalRowsWritten++
    }

    # Ensure output directory exists
    $OutputDirectory = [System.IO.Path]::GetDirectoryName($CurrentOutputPath)
    if (-not (Test-Path $OutputDirectory)) {
        New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    }

    # Write all lines to the output file
    Set-Content -Path $CurrentOutputPath -Value $OutputLines -Encoding ASCII

    Write-Host "  Conversion completed successfully! Wrote $TotalRowsWritten pivoted samples." -ForegroundColor Green
    Write-Host "----------------------------------------------------------" -ForegroundColor Gray
}
Write-Host "==========================================================" -ForegroundColor Cyan
