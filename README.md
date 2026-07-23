# Schema Compare Export Scripts

A PowerShell utility that compares a **source** SQL Server database against a
**target** database and exports the T-SQL definitions of changed objects
(views, stored procedures, and functions) as individual `.sql` script files.

It uses **SqlPackage.exe** to perform the schema comparison and **SQL Server
Management Objects (SMO)** to script the affected objects from the target
database.

## How it works

1. **Load configuration** from `Config.psd1` (connection details,
   paths, and tool locations).
2. **Extract** the source database to a `.dacpac` snapshot.
3. **DeployReport** compares the source dacpac against the live target database
   and produces an XML report (`reports/SchemaCompareReport.xml`).
4. **Parse** the report for `Alter`, `Create`, and `Refresh` operations on
   views, procedures, and functions (with some name-based exclusions).
5. **Script** each affected object from the target database via SMO and save it
   as `<ObjectName>.sql` in the configured `BackupFolder`.

## Prerequisites

- Windows with PowerShell 5.1 or later.
- [`SqlServer` PowerShell module](https://learn.microsoft.com/sql/powershell/download-sql-server-ps-module)
  (the script will attempt to install it for the current user if missing).
- **SqlPackage.exe** (ships with Visual Studio SSDT / the DacFx tools).

## Setup

1. Copy the example config and fill in your environment values:

   ```powershell
   Copy-Item .\Config.example.psd1 .\Config.psd1
   ```

2. Edit `Config.psd1`:

   | Setting           | Description                                             |
   | ----------------- | ------------------------------------------------------- |
   | `SourceServer`    | Source SQL Server instance (e.g. `SERVER\INSTANCE,PORT`) |
   | `SourceDatabase`  | Source database name                                    |
   | `SourceUser`      | Source SQL login                                        |
   | `SourcePassword`  | Source SQL password                                     |
   | `TargetServer`    | Target SQL Server instance                              |
   | `TargetDatabase`  | Target database name                                    |
   | `TargetUser`      | Target SQL login                                        |
   | `TargetPassword`  | Target SQL password                                     |
   | `BackupFolder`    | Where generated `.sql` scripts are written              |
   | `ApplicationPath` | Working folder for reports, logs, and the dacpac        |
   | `SqlPackagePath`  | Full path to `SqlPackage.exe`                           |

> **Tip:** You can keep multiple environment configs (e.g. `Config-Test.psd1`)
> and copy the one you need to `Config.psd1` before running.

## Usage

Follow these steps to run the export:

1. **Open PowerShell** and change to the workspace folder:

   ```powershell
   cd "C:\Schema Compare"
   ```

2. **Allow script execution** for the current session if scripts are blocked
   on your machine (this only affects the current window):

   ```powershell
   Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
   ```

3. **Make sure `Config.psd1` exists** and points at the correct source/target
   databases (see [Setup](#setup)). To run against a different environment,
   copy the matching config over first, e.g.:

   ```powershell
   Copy-Item .\Config-Test.psd1 .\Config.psd1 -Force
   ```

4. **Run the script:**

   ```powershell
   .\SchemaCompareExportScripts.ps1
   ```

On success you'll see:

```
Script executed successfully. Details logged to: <ApplicationPath>\logs\SchemaCompareExport_<timestamp>.log
```

5. **Review the results:**
   - Generated `.sql` scripts are in the configured `BackupFolder`.
   - The full run log is in `<ApplicationPath>\logs\`.
   - The raw compare report is in `<ApplicationPath>\reports\`.

## Output layout

Relative to `ApplicationPath`:

```
ApplicationPath\
  reports\SchemaCompareReport.xml   # schema compare report
  reports\Source.dacpac             # source database snapshot
  logs\SchemaCompareExport_*.log    # timestamped run logs (7-day retention)

BackupFolder\
  <ObjectName>.sql                  # scripted target objects
```

## Security

⚠️ `Config.psd1` and any `*.psd1` variants store credentials in
**plain text** and are excluded from source control via `.gitignore`. Only the
`Config.example.psd1` template is tracked. For production use,
prefer a secret store such as Windows Credential Manager or Azure Key Vault.
