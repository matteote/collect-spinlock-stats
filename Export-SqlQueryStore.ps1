<#
.SYNOPSIS
    Collects SQL Server Query Store statistics, query texts, execution plans, and wait statistics from a specified database.

.DESCRIPTION
    This script connects once to a specified SQL Server database, verifies that Query Store is active,
    determines if Query Store Wait Statistics are supported/enabled, retrieves the relevant metrics/plans,
    and exports them to four separate CSV files with synchronized timestamp suffixes.

.PARAMETER Database
    The database from which to collect Query Store statistics. This is a mandatory parameter unless
    a custom ConnectionString is supplied.

.PARAMETER ServerInstance
    The SQL Server instance to connect to (e.g., "localhost", "localhost\SQLEXPRESS", "ServerName,Port").
    Default is "localhost".

.PARAMETER Credential
    Optional PSCredential object for SQL Server Authentication. If not provided, Integrated Security (Windows Authentication) is used.

.PARAMETER Username
    Optional Username string for SQL Server Authentication. If provided alongside Password, it will be used instead of Integrated Security.

.PARAMETER Password
    Optional SecureString password for SQL Server Authentication.

.PARAMETER ConnectionString
    A complete, custom connection string. If provided, this overrides ServerInstance, Database, and credential parameters.

.PARAMETER MainOutputPath
    The base path for the main Query Store runtime statistics. Default is ".\query_store_main.csv".
    The actual file path will append the synchronized timestamp suffix, e.g. "query_store_main_YYYYMMDDHHMMSS.csv".

.PARAMETER TextOutputPath
    The base path for the Query Store query texts. Default is ".\query_store_text.csv".
    The actual file path will append the synchronized timestamp suffix.

.PARAMETER PlanOutputPath
    The base path for the Query Store execution plans. Default is ".\query_store_plan.csv".
    The actual file path will append the synchronized timestamp suffix.

.PARAMETER WaitOutputPath
    The base path for the Query Store wait statistics. Default is ".\query_store_wait.csv".
    The actual file path will append the synchronized timestamp suffix (only collected/written if wait stats are enabled).

.PARAMETER QueryTimeout
    The query execution timeout in seconds. Default is 30.

.EXAMPLE
    .\Export-SqlQueryStore.ps1 -Database "MyDatabase"
    Collects Query Store statistics from MyDatabase on localhost using Windows Authentication.

.EXAMPLE
    .\Export-SqlQueryStore.ps1 -Database "AdventureWorks" -ServerInstance "SQLPROD" -Username "sa" -Password $SecurePass
    Collects Query Store statistics using SQL Server Authentication from the SQLPROD instance.
#>
[CmdletBinding(DefaultParameterSetName = "Default")]
param (
    [Parameter(ParameterSetName = "Default", Mandatory = $true)]
    [string]$Database,

    [Parameter(ParameterSetName = "Default")]
    [string]$ServerInstance = "localhost",

    [Parameter(ParameterSetName = "Default")]
    [System.Management.Automation.PSCredential]$Credential,

    [Parameter(ParameterSetName = "Default")]
    [string]$Username,

    [Parameter(ParameterSetName = "Default")]
    [System.Security.SecureString]$Password,

    [Parameter(ParameterSetName = "ConnectionString", Mandatory = $true)]
    [string]$ConnectionString,

    [Parameter()]
    [string]$MainOutputPath = ".\query_store_main.csv",

    [Parameter()]
    [string]$TextOutputPath = ".\query_store_text.csv",

    [Parameter()]
    [string]$PlanOutputPath = ".\query_store_plan.csv",

    [Parameter()]
    [string]$WaitOutputPath = ".\query_store_wait.csv",

    [Parameter()]
    [int]$QueryTimeout = 30
)

# Set up clean exit on errors
$ErrorActionPreference = "Stop"

# Synchronized Timestamp at Startup
$TimestampSuffix = (Get-Date -Format 'yyyyMMddHHmmss')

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
} else {
    # Extract Database and ServerInstance for display from ConnectionString
    try {
        $Builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder($ConnectionString)
        if ($Builder['Initial Catalog']) { $Database = $Builder['Initial Catalog'] }
        if ($Builder['Data Source']) { $ServerInstance = $Builder['Data Source'] }
    }
    catch {
        # Keep defaults if connection string is custom/unparseable by SqlConnectionStringBuilder
    }
}

# Sanitize database name for valid filenames
$SanitizedDatabase = "default_db"
if ($Database) {
    $SanitizedDatabase = $Database -replace '[\\/:*?"<>|]', '_'
}

# Function to format output paths to query_store_<database name>_<timestamp>_<type>.csv
function Get-FormattedPath {
    param (
        [string]$Path,
        [string]$DatabaseName,
        [string]$Timestamp,
        [string]$Type
    )
    $FullPath = [System.IO.Path]::GetFullPath($Path)
    $Dir = [System.IO.Path]::GetDirectoryName($FullPath)
    $NewFileName = "query_store_${DatabaseName}_${Timestamp}_${Type}.csv"
    return Join-Path $Dir $NewFileName
}

# Resolve paths
$AbsoluteMainOutputPath = Get-FormattedPath -Path $MainOutputPath -DatabaseName $SanitizedDatabase -Timestamp $TimestampSuffix -Type "main"
$AbsoluteTextOutputPath = Get-FormattedPath -Path $TextOutputPath -DatabaseName $SanitizedDatabase -Timestamp $TimestampSuffix -Type "text"
$AbsolutePlanOutputPath = Get-FormattedPath -Path $PlanOutputPath -DatabaseName $SanitizedDatabase -Timestamp $TimestampSuffix -Type "plan"
$AbsoluteWaitOutputPath = Get-FormattedPath -Path $WaitOutputPath -DatabaseName $SanitizedDatabase -Timestamp $TimestampSuffix -Type "wait"

# Display a beautiful startup banner
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "         SQL Server Query Store Info Collector           " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Server:            $ServerInstance" -ForegroundColor White
Write-Host "  Database:          $Database" -ForegroundColor White
Write-Host "  Timestamp Suffix:  _$TimestampSuffix" -ForegroundColor White
Write-Host "  Main Output:       $AbsoluteMainOutputPath" -ForegroundColor White
Write-Host "  Text Output:       $AbsoluteTextOutputPath" -ForegroundColor White
Write-Host "  Plan Output:       $AbsolutePlanOutputPath" -ForegroundColor White
Write-Host "  Wait Stats Output: $AbsoluteWaitOutputPath (Conditional)" -ForegroundColor White
if ($Credential -or ($Username -and $Password)) {
    Write-Host "  Auth Mode:         SQL Server Authentication" -ForegroundColor White
} elseif ($PSBoundParameters.ContainsKey('ConnectionString')) {
    Write-Host "  Auth Mode:         Custom Connection String" -ForegroundColor White
} else {
    Write-Host "  Auth Mode:         Windows Authentication (Integrated Security)" -ForegroundColor White
}
Write-Host "==========================================================" -ForegroundColor Cyan

# Ensure Output Directories exist
$OutputPaths = @($AbsoluteMainOutputPath, $AbsoluteTextOutputPath, $AbsolutePlanOutputPath, $AbsoluteWaitOutputPath)
foreach ($Path in $OutputPaths) {
    $Dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($Dir -and -not (Test-Path $Dir)) {
        Write-Host "Creating output directory: $Dir" -ForegroundColor Gray
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    }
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

# Function to convert DataTable to PSCustomObject array safely handling DBNull
function Convert-DataTableToPSObject {
    param(
        [System.Data.DataTable]$DataTable
    )
    if ($null -eq $DataTable) { return @() }
    $Columns = $DataTable.Columns.ColumnName
    $Result = foreach ($Row in $DataTable.Rows) {
        $Properties = [ordered]@{}
        foreach ($Col in $Columns) {
            $Val = $Row.$Col
            if ($Val -eq [System.DBNull]::Value -or $null -eq $Val) {
                $Properties[$Col] = $null
            } elseif ($Val -is [System.Byte[]]) {
                $Properties[$Col] = '0x' + [System.BitConverter]::ToString($Val).Replace('-', '')
            } elseif ($Val -is [System.Data.SqlTypes.SqlBinary]) {
                if ($Val.IsNull) { $Properties[$Col] = $null }
                else { $Properties[$Col] = '0x' + [System.BitConverter]::ToString($Val.Value).Replace('-', '') }
            } elseif ($Val -is [System.Data.SqlTypes.SqlBytes]) {
                if ($Val.IsNull) { $Properties[$Col] = $null }
                else { $Properties[$Col] = '0x' + [System.BitConverter]::ToString($Val.Value).Replace('-', '') }
            } elseif ($Val.GetType().Name -eq "Byte[]" -or $Val.GetType().FullName -eq "System.Byte[]") {
                $Properties[$Col] = '0x' + [System.BitConverter]::ToString($Val).Replace('-', '')
            } elseif ($Val.GetType().Name -match "SqlBinary|SqlBytes" -or $Val.GetType().FullName -match "SqlBinary|SqlBytes") {
                if ($Val.IsNull) { $Properties[$Col] = $null }
                else { $Properties[$Col] = '0x' + [System.BitConverter]::ToString($Val.Value).Replace('-', '') }
            } else {
                $Properties[$Col] = $Val
            }
        }
        [PSCustomObject]$Properties
    }
    return ,$Result
}

try {
    # 1. Check Query Store availability and Wait Stats support using Dynamic SQL
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Checking Query Store status on database '$Database'..." -ForegroundColor Gray
    
    $CheckQuery = @"
DECLARE @IsQSEnabled BIT = 0;
DECLARE @IsWaitStatsEnabled BIT = 0;
DECLARE @QSStateDesc NVARCHAR(128) = 'OFF';

IF EXISTS (SELECT * FROM sys.all_objects WHERE name = 'database_query_store_options' AND type = 'V')
BEGIN
    SELECT @IsQSEnabled = CASE WHEN actual_state > 0 THEN 1 ELSE 0 END,
           @QSStateDesc = actual_state_desc
    FROM sys.database_query_store_options;

    IF @IsQSEnabled = 1 AND EXISTS (
        SELECT 1 
        FROM sys.system_columns c
        JOIN sys.system_objects o ON c.object_id = o.object_id
        WHERE o.name = 'database_query_store_options' AND c.name = 'wait_stats_capture_mode'
    )
    BEGIN
        DECLARE @ParmDefinition NVARCHAR(500) = N'@WaitEnabled BIT OUTPUT';
        DECLARE @SQL NVARCHAR(MAX) = N'
            SELECT @WaitEnabled = CASE WHEN wait_stats_capture_mode > 0 THEN 1 ELSE 0 END
            FROM sys.database_query_store_options;
        ';
        EXEC sp_executesql @SQL, @ParmDefinition, @WaitEnabled = @IsWaitStatsEnabled OUTPUT;
    END
END

SELECT @IsQSEnabled AS IsQSEnabled, @QSStateDesc AS QSStateDesc, @IsWaitStatsEnabled AS IsWaitStatsEnabled;
"@

    $CheckTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $CheckQuery -Timeout $QueryTimeout
    if ($CheckTable.Rows.Count -eq 0) {
        Write-Host "==========================================================" -ForegroundColor Red
        Write-Host "Error: Query Store is not supported or not available on database '$Database'." -ForegroundColor Red
        Write-Host "==========================================================" -ForegroundColor Red
        Write-Error "Query Store is not supported on database '$Database'."
    }

    $CheckResult = $CheckTable.Rows[0]
    $IsQSEnabled = [bool]$CheckResult.IsQSEnabled
    $QSStateDesc = [string]$CheckResult.QSStateDesc
    $IsWaitStatsEnabled = [bool]$CheckResult.IsWaitStatsEnabled

    if (-not $IsQSEnabled) {
        Write-Host "==========================================================" -ForegroundColor Red
        Write-Host "Error: Query Store is NOT active/enabled on database '$Database'." -ForegroundColor Red
        Write-Host "Current state: $QSStateDesc" -ForegroundColor Red
        Write-Host "==========================================================" -ForegroundColor Red
        Write-Error "Query Store is not active on database '$Database'."
    }

    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Query Store is ACTIVE (State: $QSStateDesc)." -ForegroundColor Green
    if ($IsWaitStatsEnabled) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Query Store Wait Statistics are SUPPORTED and ENABLED." -ForegroundColor Green
    } else {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Query Store Wait Statistics are NOT supported or NOT enabled on this database version/configuration." -ForegroundColor Yellow
    }

    # 2. Main Stats Collection
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Collecting Main Query Store statistics..." -ForegroundColor Gray
    $MainQuery = @"
SELECT 
    q.query_id,
    q.query_text_id,
    q.object_id,
    p.plan_id,
    p.query_plan_hash,
    p.is_forced_plan,
    p.is_parallel_plan,
    rsi.runtime_stats_interval_id,
    rsi.start_time AS interval_start_time,
    rsi.end_time AS interval_end_time,
    rs.execution_type_desc,
    rs.count_executions,
    rs.avg_duration,
    rs.min_duration,
    rs.max_duration,
    rs.avg_cpu_time,
    rs.min_cpu_time,
    rs.max_cpu_time,
    rs.avg_logical_io_reads,
    rs.avg_logical_io_writes,
    rs.avg_physical_io_reads,
    rs.avg_clr_time,
    rs.avg_dop,
    rs.avg_query_max_used_memory,
    rs.avg_rowcount
FROM sys.query_store_query q
INNER JOIN sys.query_store_plan p ON q.query_id = p.query_id
INNER JOIN sys.query_store_runtime_stats rs ON p.plan_id = rs.plan_id
INNER JOIN sys.query_store_runtime_stats_interval rsi ON rs.runtime_stats_interval_id = rsi.runtime_stats_interval_id;
"@
    $MainTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $MainQuery -Timeout $QueryTimeout
    $MainRows = Convert-DataTableToPSObject -DataTable $MainTable
    $MainRows | Export-Csv -Path $AbsoluteMainOutputPath -NoTypeInformation
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Main statistics exported successfully ($($MainRows.Count) rows)." -ForegroundColor Green

    # 3. Query Text Collection
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Collecting Query Texts..." -ForegroundColor Gray
    $TextQuery = @"
SELECT 
    qt.query_text_id,
    qt.query_sql_text,
    qt.statement_sql_handle,
    qt.is_part_of_encrypted_module,
    qt.has_restricted_text
FROM sys.query_store_query_text qt
WHERE EXISTS (
    SELECT 1 
    FROM sys.query_store_query q
    INNER JOIN sys.query_store_plan p ON q.query_id = p.query_id
    INNER JOIN sys.query_store_runtime_stats rs ON p.plan_id = rs.plan_id
    WHERE q.query_text_id = qt.query_text_id
);
"@
    $TextTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $TextQuery -Timeout $QueryTimeout
    $TextRows = Convert-DataTableToPSObject -DataTable $TextTable
    $TextRows | Export-Csv -Path $AbsoluteTextOutputPath -NoTypeInformation
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Query texts exported successfully ($($TextRows.Count) rows)." -ForegroundColor Green

    # 4. Execution Plan Collection
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Collecting Execution Plans..." -ForegroundColor Gray
    $PlanQuery = @"
SELECT 
    p.plan_id,
    p.query_id,
    p.query_plan,
    p.query_plan_hash,
    p.is_forced_plan,
    p.is_parallel_plan,
    p.engine_version,
    p.compatibility_level
FROM sys.query_store_plan p
WHERE EXISTS (
    SELECT 1 
    FROM sys.query_store_runtime_stats rs
    WHERE rs.plan_id = p.plan_id
);
"@
    $PlanTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $PlanQuery -Timeout $QueryTimeout
    $PlanRows = Convert-DataTableToPSObject -DataTable $PlanTable
    $PlanRows | Export-Csv -Path $AbsolutePlanOutputPath -NoTypeInformation
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Execution plans exported successfully ($($PlanRows.Count) rows)." -ForegroundColor Green

    # 5. Wait Stats Collection (Conditional)
    if ($IsWaitStatsEnabled) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Collecting Query Store Wait Statistics..." -ForegroundColor Gray
        $WaitStatsQuery = @"
SELECT 
    ws.wait_stats_id,
    ws.plan_id,
    ws.runtime_stats_interval_id,
    rsi.start_time AS interval_start_time,
    rsi.end_time AS interval_end_time,
    ws.wait_category,
    ws.wait_category_desc,
    ws.total_query_wait_time_ms,
    ws.avg_query_wait_time_ms,
    ws.min_query_wait_time_ms,
    ws.max_query_wait_time_ms
FROM sys.query_store_wait_stats ws
INNER JOIN sys.query_store_runtime_stats_interval rsi ON ws.runtime_stats_interval_id = rsi.runtime_stats_interval_id;
"@
        $WaitTable = Get-SQLData -ConnStr $ConnectionString -SqlQuery $WaitStatsQuery -Timeout $QueryTimeout
        $WaitRows = Convert-DataTableToPSObject -DataTable $WaitTable
        $WaitRows | Export-Csv -Path $AbsoluteWaitOutputPath -NoTypeInformation
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Wait statistics exported successfully ($($WaitRows.Count) rows)." -ForegroundColor Green
    } else {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Skipping Wait Statistics (not active/supported)." -ForegroundColor Yellow
    }

    Write-Host "`n==========================================================" -ForegroundColor Cyan
    Write-Host "Collection completed successfully." -ForegroundColor Cyan
    Write-Host "  Main Stats:   $AbsoluteMainOutputPath" -ForegroundColor White
    Write-Host "  Query Texts:  $AbsoluteTextOutputPath" -ForegroundColor White
    Write-Host "  Exec Plans:   $AbsolutePlanOutputPath" -ForegroundColor White
    if ($IsWaitStatsEnabled) {
        Write-Host "  Wait Stats:   $AbsoluteWaitOutputPath" -ForegroundColor White
    }
    Write-Host "==========================================================" -ForegroundColor Cyan

}
catch {
    Write-Host "`n==========================================================" -ForegroundColor Red
    Write-Host "FATAL ERROR during collection: $($_)" -ForegroundColor Red
    Write-Host "==========================================================" -ForegroundColor Red
    throw
}
