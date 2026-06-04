# SQL Server Statistics Collector and Analyzer

A lightweight, high-performance PowerShell toolset designed to periodically collect, compute chronological deltas for, and format both `sys.dm_os_spinlock_stats` and `sys.dm_os_wait_stats` from SQL Server instances. The final output is formatted to be fully compatible with Windows Performance Monitor (**Perfmon**), allowing you to visualize and graph spinlock and wait activity over time.

---

## Workflow Overview

The toolset operates in a three-stage pipeline supporting both Spinlocks and Wait Statistics:

```
+--------------------------+
|  1. COLLECT STATS        |  Collect-SqlStats.ps1 (Queries sys.dm_os_spinlock_stats & sys.dm_os_wait_stats)
+------------+-------------+
             |
             +---> Saves to: spinlock_stats.csv AND/OR wait_stats.csv
             |
             v
+--------------------------+
|  2. COMPUTE DELTAS       |  Generate-SqlStatsDeltas.ps1 (Groups samples, computes chronological deltas, rates/sec, averages)
+------------+-------------+
             |
             +---> Saves to: spinlock_deltas.csv AND/OR wait_deltas.csv
             |
             v
+--------------------------+
|  3. CONVERT FOR PERFMON  |  Convert-SqlStatsDeltasToPerfmon.ps1 (Pivots/transposes stats to PDH-CSV 4.0 format)
+------------+-------------+
             |
             +---> Saves to: spinlock_perfmon.csv AND/OR wait_perfmon.csv
             |
             v
+--------------------------+
|  4. VISUALIZE IN PERFMON |  Loaded into Windows Performance Monitor (perfmon) as a Log File Source
+--------------------------+
```

---

## Prerequisites

- **PowerShell 5.1+** (compatible with both Windows PowerShell and PowerShell Core).
- **Network Connectivity** to your target SQL Server instance.
- **Access Permissions**: Your SQL connection credentials require the `VIEW SERVER STATE` (or `VIEW SERVER PERFORMANCE STATE` in SQL Server 2022+) permission to query `sys.dm_os_spinlock_stats` and `sys.dm_os_wait_stats`.
- **PowerShell Execution Policy** must allow script execution (e.g., `Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope Process`).

---

## Detailed Script Usage

### 1. Collect-SqlStats.ps1

Connects to a SQL Server instance, retrieves cumulative statistics from `sys.dm_os_spinlock_stats` and `sys.dm_os_wait_stats`, and appends them with a unified timestamp to respective CSV files.

#### Parameters:
- `-ServerInstance`: The target SQL Server name/instance (e.g. `localhost`, `MyServer\SQLEXPRESS`). Default is `localhost`.
- `-Database`: Optional database to connect to. Default is `master`.
- `-Credential`: Optional `PSCredential` object for SQL Authentication.
- `-Username` & `-Password`: Optional separate strings for SQL Authentication.
- `-ConnectionString`: A custom connection string override.
- `-CollectSpinlocks`: Switch to collect spinlocks. (Default is `true` if neither switch is provided).
- `-CollectWaits`: Switch to collect wait stats. (Default is `true` if neither switch is provided).
- `-IntervalSeconds`: The frequency at which to query the DMVs. Default is `60` seconds.
- `-SpinlockOutputPath`: The file path for the collected spinlock statistics. Default is `.\spinlock_stats.csv`.
- `-WaitOutputPath`: The file path for the collected wait statistics. Default is `.\wait_stats.csv`.
- `-OutputPath`: Legacy output path override for backward compatibility.
- `-MaxSamples`: Maximum number of samples to take before stopping. Runs indefinitely if omitted.
- `-QueryTimeout`: Query timeout in seconds. Default is `15`.

#### Examples:
```powershell
# Sample both spinlocks and wait stats from localhost master database every 10 seconds using Windows Authentication
.\Collect-SqlStats.ps1 -IntervalSeconds 10

# Sample only wait stats every 60 seconds and save to a custom path
.\Collect-SqlStats.ps1 -CollectWaits -WaitOutputPath "C:\Temp\waits.csv" -IntervalSeconds 60
```

---

### 2. Generate-SqlStatsDeltas.ps1

Reads raw statistics CSV files, automatically detects the statistics schema (Spinlocks or Wait Stats), groups rows into cohesive samples by timestamp, and computes chronological deltas, rates per second, and averages.

- **Auto-Detects Schema**: Automatically inspects CSV columns to apply either Spinlock or Wait Stats delta logic.
- **Service Restarts**: Automatically handles SQL Server restarts or counter resets by treating the previous baseline as `0` if the current counter value is less than the previous.
- **Wait Stats Derived Metrics**: Computes resource wait times (`WaitTimeMs - SignalWaitTimeMs`), average wait times per task, average signal wait times, and average resource wait times.

#### Parameters:
- `-InputPath`: The path to the collected raw statistics CSV. Default is `.\spinlock_stats.csv`.
- `-OutputPath`: The path to write computed delta metrics. If not specified, defaults to `.\spinlock_deltas.csv` or `.\wait_deltas.csv` depending on the input schema.
- `-DisplayLimit`: Number of top active objects to output to the console during execution. Default is `15`.

#### Examples:
```powershell
# Compute deltas on collected spinlocks
.\Generate-SqlStatsDeltas.ps1 -InputPath ".\spinlock_stats.csv"

# Compute deltas on collected wait stats
.\Generate-SqlStatsDeltas.ps1 -InputPath ".\wait_stats.csv"
```

---

### 3. Convert-SqlStatsDeltasToPerfmon.ps1

Pivots the chronological rows from the delta CSV file into a wide table format, mapping instance names and counters to standard counter paths, and exports the data in strict BOM-free **ASCII PDH-CSV 4.0** format for Perfmon integration.

- **Auto-Detects Schema**: Resolves columns and maps to either `Spinlock` or `SQLWaitStats` Perfmon objects.

#### Parameters:
- `-InputPath`: The path to the computed deltas CSV. Default is `.\spinlock_deltas.csv`.
- `-OutputPath`: The path to save the Perfmon-compatible CSV. If not specified, defaults to `.\spinlock_perfmon.csv` or `.\wait_perfmon.csv` depending on the input schema.
- `-ComputerName`: The computer name to include in the Perfmon counter paths. Defaults to the local `$env:COMPUTERNAME`.

#### Examples:
```powershell
# Convert spinlock deltas to Perfmon PDH format
.\Convert-SqlStatsDeltasToPerfmon.ps1 -InputPath ".\spinlock_deltas.csv"

# Convert wait stats deltas to Perfmon PDH format
.\Convert-SqlStatsDeltasToPerfmon.ps1 -InputPath ".\wait_deltas.csv"
```

---

### 4. Export-SqlQueryStore.ps1

Connects to a SQL Server database, verifies that Query Store is active, and performs a one-shot export of Query Store runtime statistics, query texts, execution plans, and wait statistics (if supported and enabled) to separate CSV files.

To prevent overwriting previous exports, the script automatically generates a unified timestamp at startup (e.g., `_20260604200936`) and inserts it right before the file extension for all output CSV files.

#### Parameters:
- `-Database`: **(Mandatory)** The target database name.
- `-ServerInstance`: The target SQL Server instance name. Default is `localhost`.
- `-Credential`: Optional `PSCredential` object for SQL Authentication.
- `-Username` & `-Password`: Optional credentials for SQL Authentication.
- `-ConnectionString`: A custom connection string override.
- `-MainOutputPath`: Base file path for the query runtime statistics. Default is `.\query_store_main.csv`.
- `-TextOutputPath`: Base file path for the query text. Default is `.\query_store_text.csv`.
- `-PlanOutputPath`: Base file path for the execution plans. Default is `.\query_store_plan.csv`.
- `-WaitOutputPath`: Base file path for wait statistics. Default is `.\query_store_wait.csv`.
- `-QueryTimeout`: Query execution timeout in seconds. Default is `30`.

#### Examples:
```powershell
# Export Query Store data from "MyDatabase" using Windows Authentication
.\Export-SqlQueryStore.ps1 -Database "MyDatabase"

# Export from "AdventureWorks" on a remote production instance using SQL Server Authentication
.\Export-SqlQueryStore.ps1 -Database "AdventureWorks" -ServerInstance "SQLPROD" -Username "sa" -Password $SecurePass
```

---

## Visualizing Logs in Windows Performance Monitor (Perfmon)

Once you have generated your `spinlock_perfmon.csv` or `wait_perfmon.csv` file, follow these steps to graph and visualize your metrics:

1. Open **Performance Monitor** (Press `Win + R` $\rightarrow$ type `perfmon` $\rightarrow$ Press `Enter`).
2. In the left navigation pane, expand **Monitoring Tools** and click on **Performance Monitor**.
3. Right-click anywhere in the graph area (or click the **Properties** blue cylinder icon, or press `Ctrl + Q`).
4. Go to the **Source** tab:
   - Select the **Log files** radio button.
   - Click the **Add...** button.
   - Browse to and select your generated `spinlock_perfmon.csv` or `wait_perfmon.csv` file, then click **Open**.
   - Click **Apply**.
5. Go to the **Data** tab:
   - Click **Add...**.
   - You will now see **Spinlock** or **SQLWaitStats** listed in the Performance Objects dropdown!
   - Expand the object to view the available counters:
     - **Spinlock**: `Collisions`, `CollisionsPerSec`, `Spins`, `SpinsPerSec`, `Backoffs`, etc.
     - **SQLWaitStats**: `WaitingTasksCount`, `WaitingTasksPerSec`, `WaitTimeMs`, `WaitTimeMsPerSec`, `AvgWaitMs`, `MaxWaitTimeMs`, etc.
   - Under **Instances of selected object**, select the specific items you wish to examine (e.g. `LOCK_HASH` spinlock, or `PAGEIOLATCH_SH` wait type).
   - Click **Add >>** for each selection, then click **OK**.
6. The graph will now render the chronological activity of your SQL Server statistics over your sampled intervals!
