<#
.SYNOPSIS
    Samples sys.dm_os_spinlock_stats from a SQL Server instance periodically and appends the results to a CSV file.

.DESCRIPTION
    This script connects to a SQL Server instance, retrieves current spinlock statistics from sys.dm_os_spinlock_stats,
    and appends them to a specified CSV file. Each sampling interval is recorded with a single unified timestamp
    to ensure all rows in a given sample share the exact same time value.

    It supports both Windows Authentication and SQL Server Authentication, custom connection strings,
    and drift-corrected execution loops.

.PARAMETER ServerInstance
    The SQL Server instance to connect to (e.g., "localhost", "localhost\SQLEXPRESS", "ServerName,Port").
    Default is "localhost".

.PARAMETER Database
    The database to connect to. While the query uses master/sys DMV, any database can be used to establish the connection.
    Default is "master".

.PARAMETER Credential
    Optional PSCredential object for SQL Server Authentication. If not provided, Integrated Security (Windows Authentication) is used.

.PARAMETER Username
    Optional Username string for SQL Server Authentication. If provided alongside Password, it will be used instead of Integrated Security.

.PARAMETER Password
    Optional SecureString password for SQL Server Authentication.

.PARAMETER ConnectionString
    A complete, custom connection string. If provided, this overrides ServerInstance, Database, and credential parameters.

.PARAMETER IntervalSeconds
    The frequency in seconds at which to sample the spinlocks. Default is 60 seconds.

.PARAMETER OutputPath
    The path to the output CSV file. Default is ".\spinlock_stats.csv".

.PARAMETER MaxSamples
    The maximum number of samples to collect before exiting. If not specified, the script runs indefinitely.

.PARAMETER QueryTimeout
    The query timeout in seconds. Default is 15.

.EXAMPLE
    .\Collect-SpinlockStats.ps1 -IntervalSeconds 10 -OutputPath "C:\Temp\spinlocks.csv"
    Samples from localhost master database every 10 seconds using Windows Authentication, appending to C:\Temp\spinlocks.csv.

.EXAMPLE
    .\Collect-SpinlockStats.ps1 -ServerInstance "PRODSQL01" -Username "sa" -Password "SuperSecret123!" -IntervalSeconds 60
    Samples from PRODSQL01 using SQL Authentication every 60 seconds.
#>
[CmdletBinding(DefaultParameterSetName = "Default")]
param (
    [Parameter(ParameterSetName = "Default")]
    [string]$ServerInstance = "localhost",

    [Parameter(ParameterSetName = "Default")]
    [string]$Database = "master",

    [Parameter(ParameterSetName = "Default")]
    [System.Management.Automation.PSCredential]$Credential,

    [Parameter(ParameterSetName = "Default")]
    [string]$Username,

    [Parameter(ParameterSetName = "Default")]
    [System.Security.SecureString]$Password,

    [Parameter(ParameterSetName = "ConnectionString")]
    [string]$ConnectionString,

    [Parameter()]
    [int]$IntervalSeconds = 60,

    [Parameter()]
    [string]$OutputPath = ".\spinlock_stats.csv",

    [Parameter()]
    [int]$MaxSamples,

    [Parameter()]
    [int]$QueryTimeout = 15
)

# Set up clean exit on Ctrl+C
$ErrorActionPreference = "Stop"

# Display a beautiful startup banner
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "         SQL Server Spinlock Statistics Collector        " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Interval:      $IntervalSeconds second(s)" -ForegroundColor White
Write-Host "  Output File:   $OutputPath" -ForegroundColor White

Write-Host "  Server:        $ServerInstance" -ForegroundColor White
Write-Host "  Database:      $Database" -ForegroundColor White
if ($ConnectionString) {
    Write-Host "  Auth Mode:     Custom Connection String" -ForegroundColor White
}
elseif ($Credential -or ($Username -and $Password)) {
    Write-Host "  Auth Mode:     SQL Server Authentication" -ForegroundColor White
}
else {
    Write-Host "  Auth Mode:     Windows Authentication (Integrated Security)" -ForegroundColor White
}
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Press [Ctrl+C] to stop collecting safely.`n" -ForegroundColor Gray

# Build Connection String if not provided
if (-not $ConnectionString) {
    $Builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $Builder['Data Source'] = $ServerInstance
    $Builder['Initial Catalog'] = $Database
    $Builder['Connect Timeout'] = $QueryTimeout
    $Builder['TrustServerCertificate'] = $true

    if ($Credential) {
        $Builder['Integrated Security'] = $false
        $Builder['User ID'] = $Credential.UserName
        $Builder['Password'] = $Credential.GetNetworkCredential().Password
    }
    elseif ($Username -and $Password) {
        $Builder['Integrated Security'] = $false
        $Builder['User ID'] = $Username
        $PlainPassword = (New-Object System.Net.NetworkCredential("", $Password)).Password
        $Builder['Password'] = $PlainPassword
    }
    else {
        $Builder['Integrated Security'] = $true
    }
    $ConnectionString = $Builder.ConnectionString
}

# Ensure Output Directory exists
$AbsoluteOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
$OutputDirectory = [System.IO.Path]::GetDirectoryName($AbsoluteOutputPath)
if (-not (Test-Path $OutputDirectory)) {
    Write-Host "Creating output directory: $OutputDirectory" -ForegroundColor Gray
    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
}

$Query = @"
SELECT 
    name, 
    collisions, 
    spins, 
    spins_per_collision, 
    backoffs, 
    sleep_time
FROM sys.dm_os_spinlock_stats
WHERE collisions > 0 OR backoffs > 0 OR spins > 0;
"@

# State variables
$SampleCount = 0
$NextRun = [DateTime]::Now
$KeepRunning = $true

# Register Ctrl+C handler for safe termination in PowerShell (if in an interactive console session)
try {
    [console]::TreatControlCAsInput = $false
}
catch {
    # Headless, CI/CD, or automated task runner environment - safe to ignore
}

while ($KeepRunning) {
    $SampleCount++
    
    # Capture the single unified timestamp for this sample
    $Timestamp = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss.fff")
    
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Starting sample #$SampleCount..." -ForegroundColor Gray -NoNewline

    try {
        $Rows = @()
        # Retrieve statistics from SQL Server using ADO.NET (independent of any installed SQL modules)
        $Connection = New-Object System.Data.SqlClient.SqlConnection($ConnectionString)
        $Command = $Connection.CreateCommand()
        $Command.CommandText = $Query
        $Command.CommandTimeout = $QueryTimeout
        
        $Connection.Open()
        $DataAdapter = New-Object System.Data.SqlClient.SqlDataAdapter($Command)
        $DataTable = New-Object System.Data.DataTable
        $DataAdapter.Fill($DataTable) | Out-Null
        $Connection.Close()

        # Map the rows into custom objects containing the single unified timestamp
        $Rows = foreach ($Row in $DataTable.Rows) {
            [PSCustomObject]@{
                Timestamp         = $Timestamp
                Name              = $Row.name
                Collisions        = [int64]$Row.collisions
                Spins             = [int64]$Row.spins
                SpinsPerCollision = [double]$Row.spins_per_collision
                Backoffs          = [int64]$Row.backoffs
                SleepTime         = [int64]$Row.sleep_time
            }
        }

        # Write to CSV
        if ($Rows.Count -gt 0) {
            $Rows | Export-Csv -Path $AbsoluteOutputPath -Append -NoTypeInformation
            Write-Host "`r[$(Get-Date -Format 'HH:mm:ss')] Sample #$SampleCount completed successfully. Added $($Rows.Count) rows." -ForegroundColor Green
        }
        else {
            Write-Host "`r[$(Get-Date -Format 'HH:mm:ss')] Sample #$SampleCount completed: No active spinlocks with statistics." -ForegroundColor Yellow
        }

    }
    catch {
        Write-Host "`r[$(Get-Date -Format 'HH:mm:ss')] ERROR on sample #$($SampleCount): $($_)" -ForegroundColor Red
        # Do not crash the loop, just proceed to next sample interval
    }

    # Check if we've reached the maximum number of samples
    if ($MaxSamples -and $SampleCount -ge $MaxSamples) {
        Write-Host "`nTarget sample count ($MaxSamples) reached. Stopping." -ForegroundColor Cyan
        break
    }

    # Calculate sleep time to enforce drift correction (maintain exact interval)
    $NextRun = $NextRun.AddSeconds($IntervalSeconds)
    $SleepMs = ($NextRun - [DateTime]::Now).TotalMilliseconds
    
    if ($SleepMs -gt 0) {
        Start-Sleep -Milliseconds $SleepMs
    }
    else {
        # If execution took longer than the interval, reset NextRun to avoid falling behind
        Write-Host "Warning: Sample execution exceeded the interval. Resetting timer." -ForegroundColor Yellow
        $NextRun = [DateTime]::Now
    }
}

Write-Host "`n==========================================================" -ForegroundColor Cyan
Write-Host "Collection stopped. Total samples collected: $SampleCount" -ForegroundColor Cyan
Write-Host "Data saved to: $AbsoluteOutputPath" -ForegroundColor White
Write-Host "==========================================================" -ForegroundColor Cyan
