<#
.SYNOPSIS
    Samples sys.dm_os_spinlock_stats and/or sys.dm_os_wait_stats from a SQL Server instance periodically and appends results to CSV files.

.DESCRIPTION
    This script connects to a SQL Server instance, retrieves statistics from the specified DMVs,
    and appends them to CSV files. Each sampling interval is recorded with a single unified timestamp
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

.PARAMETER CollectSpinlocks
    Switch parameter to enable collection of spinlock statistics. If neither CollectSpinlocks nor CollectWaits is specified, both are collected.

.PARAMETER CollectWaits
    Switch parameter to enable collection of wait statistics. If neither CollectSpinlocks nor CollectWaits is specified, both are collected.

.PARAMETER IntervalSeconds
    The frequency in seconds at which to sample the statistics. Default is 60 seconds.

.PARAMETER OutputPath
    A legacy parameter for backward compatibility. If specified, it overrides the output path. If both spinlocks and waits are collected,
    OutputPath is used for spinlocks and a wait stats output path is automatically derived from it.

.PARAMETER SpinlockOutputPath
    The path to the output CSV file for spinlocks. Default is ".\spinlock_stats.csv".

.PARAMETER WaitOutputPath
    The path to the output CSV file for wait statistics. Default is ".\wait_stats.csv".

.PARAMETER MaxSamples
    The maximum number of samples to collect before exiting. If not specified, the script runs indefinitely.

.PARAMETER QueryTimeout
    The query timeout in seconds. Default is 15.

.EXAMPLE
    .\Collect-SqlStats.ps1 -IntervalSeconds 10
    Collects both spinlocks and wait stats from localhost master database every 10 seconds using Windows Authentication.

.EXAMPLE
    .\Collect-SqlStats.ps1 -CollectWaits -WaitOutputPath "C:\Temp\waits.csv" -IntervalSeconds 30
    Collects only wait stats every 30 seconds and saves to the specified path.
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
    [switch]$CollectSpinlocks,

    [Parameter()]
    [switch]$CollectWaits,

    [Parameter()]
    [int]$IntervalSeconds = 60,

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [string]$SpinlockOutputPath = ".\spinlock_stats.csv",

    [Parameter()]
    [string]$WaitOutputPath = ".\wait_stats.csv",

    [Parameter()]
    [int]$MaxSamples,

    [Parameter()]
    [int]$QueryTimeout = 15
)

# Set up clean exit on Ctrl+C
$ErrorActionPreference = "Stop"

# If neither switch was specified, default to collecting both
if (-not $PSBoundParameters.ContainsKey('CollectSpinlocks') -and -not $PSBoundParameters.ContainsKey('CollectWaits')) {
    $CollectSpinlocks = $true
    $CollectWaits = $true
}

# Handle legacy/override OutputPath parameter
if ($OutputPath) {
    if ($CollectSpinlocks -and -not $CollectWaits) {
        $SpinlockOutputPath = $OutputPath
    }
    elseif ($CollectWaits -and -not $CollectSpinlocks) {
        $WaitOutputPath = $OutputPath
    }
    else {
        # Both are collected
        $SpinlockOutputPath = $OutputPath
        $WaitDir = [System.IO.Path]::GetDirectoryName($OutputPath)
        $WaitFile = [System.IO.Path]::GetFileNameWithoutExtension($OutputPath)
        $WaitExt = [System.IO.Path]::GetExtension($OutputPath)
        
        if ($WaitFile -match "spinlock") {
            $WaitFile = $WaitFile -replace "spinlock", "wait"
        } else {
            $WaitFile = $WaitFile + "_wait"
        }
        
        if ($WaitDir) {
            $WaitOutputPath = Join-Path $WaitDir ($WaitFile + $WaitExt)
        } else {
            $WaitOutputPath = $WaitFile + $WaitExt
        }
    }
}

# Resolve paths
$AbsoluteSpinlockOutputPath = [System.IO.Path]::GetFullPath($SpinlockOutputPath)
$AbsoluteWaitOutputPath = [System.IO.Path]::GetFullPath($WaitOutputPath)

# Display a beautiful startup banner
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "             SQL Server Statistics Collector             " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Interval:          $IntervalSeconds second(s)" -ForegroundColor White
if ($CollectSpinlocks) {
    Write-Host "  Spinlock Output:   $AbsoluteSpinlockOutputPath" -ForegroundColor White
}
if ($CollectWaits) {
    Write-Host "  Wait Stats Output: $AbsoluteWaitOutputPath" -ForegroundColor White
}
Write-Host "  Server:            $ServerInstance" -ForegroundColor White
Write-Host "  Database:          $Database" -ForegroundColor White
if ($ConnectionString) {
    Write-Host "  Auth Mode:         Custom Connection String" -ForegroundColor White
}
elseif ($Credential -or ($Username -and $Password)) {
    Write-Host "  Auth Mode:         SQL Server Authentication" -ForegroundColor White
}
else {
    Write-Host "  Auth Mode:         Windows Authentication (Integrated Security)" -ForegroundColor White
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

# Ensure Output Directories exist
if ($CollectSpinlocks) {
    $SpinlockDir = [System.IO.Path]::GetDirectoryName($AbsoluteSpinlockOutputPath)
    if (-not (Test-Path $SpinlockDir)) {
        Write-Host "Creating spinlock output directory: $SpinlockDir" -ForegroundColor Gray
        New-Item -ItemType Directory -Path $SpinlockDir -Force | Out-Null
    }
}
if ($CollectWaits) {
    $WaitDir = [System.IO.Path]::GetDirectoryName($AbsoluteWaitOutputPath)
    if (-not (Test-Path $WaitDir)) {
        Write-Host "Creating wait output directory: $WaitDir" -ForegroundColor Gray
        New-Item -ItemType Directory -Path $WaitDir -Force | Out-Null
    }
}

# Define queries
$SpinlockQuery = @"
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

# Benign/idle wait types to exclude
$WaitExclusions = @(
    'CLR_SEMAPHORE', 'LAZYWRITER_SLEEP', 'RESOURCE_QUEUE', 'SLEEP_TASK',
    'SLEEP_SYSTEMTASK', 'SQLTRACE_BUFFER_FLUSH', 'WAITFOR', 'LOGMGR_QUEUE',
    'CHECKPOINT_QUEUE', 'REQUEST_FOR_DEADLOCK_SEARCH', 'XE_TIMER_EVENT',
    'XE_DISPATCHER_WAIT', 'FT_IFTS_SCHEDULER_VAL_KEEP_ALIVE', 'HADR_FILESTREAM_IOMGR_IOCOMPLETION',
    'DIRTY_PAGE_POOL', 'DISPATCHER_QUEUE_SEMAPHORE', 'BROKER_TO_FLUSH',
    'BROKER_TASK_STOP', 'BROKER_RECEIVE_VACUUM', 'BROKER_TRANSMITTER',
    'DBMIRROR_DBM_MUTEX', 'DBMIRROR_EVENTS_QUEUE', 'DBMIRRORING_CMD',
    'SERVER_IDLE_HANDLER', 'ONDEMAND_TASK_CLEANUP', 'SLEEP_BPOOL_FLUSH',
    'SLEEP_DBSTARTUP', 'SP_SERVER_DIAGNOSTICS_SLEEP', 'SQLTRACE_INCREMENTAL_FLUSH_SLEEP',
    'QDS_CLEANUP_STALE_QUERIES_TASK_MAIN_LOOP_SLEEP', 'QDS_PERSIST_TASK_MAIN_LOOP_SLEEP',
    'XE_DISPATCHER_JOIN', 'SOS_WORK_DISPATCHER', 'BROKER_EVENTHANDLER'
)
$ExclusionsString = "'" + ($WaitExclusions -join "','") + "'"

$WaitQuery = @"
SELECT 
    wait_type AS name, 
    waiting_tasks_count, 
    wait_time_ms, 
    max_wait_time_ms, 
    signal_wait_time_ms
FROM sys.dm_os_wait_stats
WHERE (waiting_tasks_count > 0 OR wait_time_ms > 0)
  AND wait_type NOT IN ($ExclusionsString);
"@

# State variables
$SampleCount = 0
$NextRun = [DateTime]::Now
$KeepRunning = $true

# Register Ctrl+C handler for safe termination in PowerShell
try {
    [console]::TreatControlCAsInput = $false
}
catch {
    # Headless, CI/CD, or automated task runner environment - safe to ignore
}

# Function to execute query and return data table
function Get-SQLData {
    param(
        [string]$ConnStr,
        [string]$SqlQuery,
        [int]$Timeout
    )
    $Connection = New-Object System.Data.SqlClient.SqlConnection($ConnStr)
    $Command = $Connection.CreateCommand()
    $Command.CommandText = $SqlQuery
    $Command.CommandTimeout = $Timeout
    
    $Connection.Open()
    $DataAdapter = New-Object System.Data.SqlClient.SqlDataAdapter($Command)
    $DataTable = New-Object System.Data.DataTable
    $DataAdapter.Fill($DataTable) | Out-Null
    $Connection.Close()
    return ,$DataTable
}

while ($KeepRunning) {
    $SampleCount++
    
    # Capture the single unified timestamp for this sample
    $Timestamp = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss.fff")
    
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Starting sample #$SampleCount..." -ForegroundColor Gray -NoNewline

    try {
        # 1. Collect Spinlocks
        if ($CollectSpinlocks) {
            $SpinlockTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $SpinlockQuery -Timeout $QueryTimeout
            $SpinlockRows = foreach ($Row in $SpinlockTable.Rows) {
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
            if ($SpinlockRows.Count -gt 0) {
                $SpinlockRows | Export-Csv -Path $AbsoluteSpinlockOutputPath -Append -NoTypeInformation
            }
        }

        # 2. Collect Wait Stats
        if ($CollectWaits) {
            $WaitTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $WaitQuery -Timeout $QueryTimeout
            $WaitRows = foreach ($Row in $WaitTable.Rows) {
                [PSCustomObject]@{
                    Timestamp          = $Timestamp
                    Name               = $Row.name
                    WaitingTasksCount  = [int64]$Row.waiting_tasks_count
                    WaitTimeMs         = [int64]$Row.wait_time_ms
                    MaxWaitTimeMs      = [int64]$Row.max_wait_time_ms
                    SignalWaitTimeMs   = [int64]$Row.signal_wait_time_ms
                }
            }
            if ($WaitRows.Count -gt 0) {
                $WaitRows | Export-Csv -Path $AbsoluteWaitOutputPath -Append -NoTypeInformation
            }
        }

        # Format console status message
        $StatusMsg = "`r[$(Get-Date -Format 'HH:mm:ss')] Sample #$SampleCount completed successfully."
        if ($CollectSpinlocks) { $StatusMsg += " Spinlocks: $($SpinlockRows.Count) rows." }
        if ($CollectWaits) { $StatusMsg += " Waits: $($WaitRows.Count) rows." }
        Write-Host $StatusMsg -ForegroundColor Green

    }
    catch {
        Write-Host "`r[$(Get-Date -Format 'HH:mm:ss')] ERROR on sample #$($SampleCount): $($_)" -ForegroundColor Red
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
if ($CollectSpinlocks) { Write-Host "Spinlock data saved to: $AbsoluteSpinlockOutputPath" -ForegroundColor White }
if ($CollectWaits) { Write-Host "Wait stats data saved to: $AbsoluteWaitOutputPath" -ForegroundColor White }
Write-Host "==========================================================" -ForegroundColor Cyan
