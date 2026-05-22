# SQL Server Spinlock Statistics Collector and Analyzer

A lightweight, high-performance PowerShell toolset designed to periodically collect, compute chronological deltas for, and format `sys.dm_os_spinlock_stats` from SQL Server instances. The final output is formatted to be fully compatible with Windows Performance Monitor (**Perfmon**), allowing you to visualize and graph spinlock activity over time.

---

## Workflow Overview

The toolset operates in a three-stage pipeline:

```
+--------------------------+
|  1. COLLECT STATS        |  Collect-SpinlockStats.ps1 (Queries sys.dm_os_spinlock_stats)
+------------+-------------+
             |
             v Saves to: spinlock_stats.csv
+--------------------------+
|  2. COMPUTE DELTAS       |  Compute-SpinlockDeltas.ps1 (Groups samples, computes chronological deltas and rates/sec)
+------------+-------------+
             |
             v Saves to: spinlock_deltas.csv
+--------------------------+
|  3. CONVERT FOR PERFMON  |  Convert-SpinlockDeltasToPerfmon.ps1 (Pivots/transposes stats to PDH-CSV 4.0 format)
+------------+-------------+
             |
             v Saves to: spinlock_perfmon.csv
+--------------------------+
|  4. VISUALIZE IN PERFMON |  Loaded into Windows Performance Monitor (perfmon) as a Log File Source
+--------------------------+
```

---

## Prerequisites

- **PowerShell 5.1+** (compatible with both Windows PowerShell and PowerShell Core).
- **Network Connectivity** to your target SQL Server instance.
- **Access Permissions**: Your SQL connection credentials require the `VIEW SERVER STATE` (or `VIEW SERVER PERFORMANCE STATE` in SQL Server 2022+) permission to query `sys.dm_os_spinlock_stats`.
- **PowerShell Execution Policy** must allow script execution (e.g., `Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope Process`).

---

## Detailed Script Usage

### 1. Collect-SpinlockStats.ps1

Connects to a SQL Server instance, retrieves cumulative statistics from `sys.dm_os_spinlock_stats` for all active spinlocks, and appends them with a unified timestamp to a CSV file.

#### Parameters:
- `-ServerInstance`: The target SQL Server name/instance (e.g. `localhost`, `MyServer\SQLEXPRESS`). Default is `localhost`.
- `-Database`: Optional database to connect to. Default is `master`.
- `-Credential`: Optional `PSCredential` object for SQL Authentication.
- `-Username` & `-Password`: Optional separate strings for SQL Authentication. **Note**: The `-Password` parameter is handled securely as a `SecureString`.
- `-ConnectionString`: A custom connection string override.
- `-IntervalSeconds`: The frequency at which to query the DMV. Default is `60` seconds.
- `-OutputPath`: The file path for the collected statistics. Default is `.\spinlock_stats.csv`.
- `-MaxSamples`: Maximum number of samples to take before stopping. Runs indefinitely if omitted.
- `-QueryTimeout`: Query timeout in seconds. Default is `15`.

#### Examples:
```powershell
# Sample from localhost master database every 10 seconds using Windows Authentication
.\Collect-SpinlockStats.ps1 -IntervalSeconds 10 -OutputPath "C:\Temp\spinlocks.csv"

# Sample using SQL Server Authentication (Password will prompt securely if omitted, or can be passed as a SecureString)
$SecurePassword = Read-Host -AsSecureString "Enter SQL Password"
.\Collect-SpinlockStats.ps1 -ServerInstance "PRODSQL01" -Username "sa" -Password $SecurePassword -IntervalSeconds 60
```

---

### 2. Compute-SpinlockDeltas.ps1

Reads the raw statistics CSV, groups rows into cohesive samples by timestamp, and computes chronological deltas and rates per second between each sample and its predecessor.

- Accounts for new spinlocks dynamically appearing in subsequent samples by assuming predecessor counters were `0`.
- Automatically handles SQL Server restarts or counter resets by treating the previous baseline as `0` if the current counter value is less than the previous.

#### Parameters:
- `-InputPath`: The path to the collected raw statistics CSV. Default is `.\spinlock_stats.csv`.
- `-OutputPath`: The path to write computed delta metrics. Default is `.\spinlock_deltas.csv`.
- `-DisplayLimit`: Number of top active spinlocks to output to the console during execution. Default is `15`.

#### Example:
```powershell
# Compute deltas on collected statistics
.\Compute-SpinlockDeltas.ps1 -InputPath ".\spinlock_stats.csv" -OutputPath ".\spinlock_deltas.csv"
```

---

### 3. Convert-SpinlockDeltasToPerfmon.ps1

Pivots the chronological rows from `spinlock_deltas.csv` into a wide table format, mapping instance names and counters to standard counter paths, and exports the data in strict BOM-free **ASCII PDH-CSV 4.0** format for Perfmon integration.

#### Parameters:
- `-InputPath`: The path to the computed deltas CSV. Default is `.\spinlock_deltas.csv`.
- `-OutputPath`: The path to save the Perfmon-compatible CSV. Default is `.\spinlock_perfmon.csv`.
- `-ComputerName`: The computer name to include in the Perfmon counter paths. Defaults to the local `$env:COMPUTERNAME`.

#### Example:
```powershell
# Convert computed deltas to Perfmon PDH format using the local computer name
.\Convert-SpinlockDeltasToPerfmon.ps1 -InputPath ".\spinlock_deltas.csv" -OutputPath ".\spinlock_perfmon.csv"
```

---

## Visualizing Logs in Windows Performance Monitor (Perfmon)

Once you have generated your `spinlock_perfmon.csv` file, follow these steps to graph and visualize your spinlock metrics:

1. Open **Performance Monitor** (Press `Win + R` $\rightarrow$ type `perfmon` $\rightarrow$ Press `Enter`).
2. In the left navigation pane, expand **Monitoring Tools** and click on **Performance Monitor**.
3. Right-click anywhere in the graph area (or click the **Properties** blue cylinder icon, or press `Ctrl + Q`).
4. Go to the **Source** tab:
   - Select the **Log files** radio button.
   - Click the **Add...** button.
   - Browse to and select your generated `spinlock_perfmon.csv` file, then click **Open**.
   - Click **Apply**.
5. Go to the **Data** tab:
   - Click **Add...**.
   - You will now see **Spinlock** listed in the Performance Objects dropdown!
   - Expand the **Spinlock** object to view the available counters (e.g., `Collisions`, `CollisionsPerSec`, `Spins`, `SpinsPerSec`, `Backoffs`, etc.).
   - Under **Instances of selected object**, select the specific spinlocks you wish to examine (e.g. `LOCK_HASH`, `RESQUEUE`).
   - Click **Add >>** for each selection, then click **OK**.
6. The graph will now render the chronological activity of your spinlock metrics over your sampled intervals!
