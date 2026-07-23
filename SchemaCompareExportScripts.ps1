# --------------------------------------------------------------------
# 0. Load configuration from external config file
# All connection details, output paths and tool locations live in
# Config.psd1 so nothing sensitive is hardcoded here.
# --------------------------------------------------------------------
$ConfigPath = Join-Path -Path $PSScriptRoot -ChildPath "Config.psd1"
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found: $ConfigPath"
    return
}
$Config = Import-PowerShellDataFile -Path $ConfigPath

# 1. Connection details (from config)
$SourceServer   = $Config.SourceServer
$SourceDatabase = $Config.SourceDatabase
$SourceUser     = $Config.SourceUser
$SourcePassword = $Config.SourcePassword
$TargetServer   = $Config.TargetServer
$TargetDatabase = $Config.TargetDatabase
$TargetUser     = $Config.TargetUser
$TargetPassword = $Config.TargetPassword

# 2. Output paths (from config; expand any environment variables such as $env:USERPROFILE)
$BackupFolder    = $ExecutionContext.InvokeCommand.ExpandString($Config.BackupFolder)
$ApplicationPath = $ExecutionContext.InvokeCommand.ExpandString($Config.ApplicationPath)

# Derive report/dacpac paths from ApplicationPath (.psd1 cannot do this itself).
# The schema compare report is placed in a "reports" subfolder.
$ReportFolder = Join-Path $ApplicationPath "reports"
$ReportPath   = Join-Path $ReportFolder "SchemaCompareReport.xml"
$SourceDacpac = Join-Path $ReportFolder "Source.dacpac"

# Ensure the reports folder exists so SqlPackage can write into it.
if (-not (Test-Path $ReportFolder)) {
    New-Item -ItemType Directory -Path $ReportFolder -Force | Out-Null
}

# 3. Locate SqlPackage.exe (from config)
$SqlPackagePath = $Config.SqlPackagePath

# --------------------------------------------------------------------
# 3a. Logging setup
# All progress/diagnostic messages are written to a log file to keep the
# console clean. Only a final success message is shown on the console.
# The log path can be set in the config (LogPath); otherwise it defaults
# to a timestamped file inside a "logs" subfolder of the application path.
# --------------------------------------------------------------------

$LogFolder = Join-Path $ApplicationPath "logs"
$LogPath   = Join-Path $LogFolder ("SchemaCompareExport_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))

# Ensure the log's parent directory exists so we can write to it.
$logDir = Split-Path -Path $LogPath -Parent
if ($logDir -and -not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $line = "{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}" -f (Get-Date), $Level, $Message
    Add-Content -Path $LogPath -Value $line -Encoding utf8
}

# Purge old log files (older than 7 days) from the log directory so they
# don't accumulate over time. Only our SchemaCompareExport_*.log files
# are considered.
$logRetentionDays = 7
$cutoff = (Get-Date).AddDays(-$logRetentionDays)
Get-ChildItem -Path $logDir -Filter "SchemaCompareExport_*.log" -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt $cutoff } |
    ForEach-Object {
        try {
            Remove-Item -Path $_.FullName -Force -ErrorAction Stop
        }
        catch {
            # Logging isn't fully "live" yet, but Write-Log is defined so it's safe.
            Write-Log "Could not remove old log '$($_.FullName)': $($_.Exception.Message)" WARN
        }
    }

Write-Log "===== Schema Compare export started ====="
# 3b. Load SQL Server Management Objects (SMO)
# The Microsoft.SqlServer.Management.Smo.* types are provided by the
# "SqlServer" PowerShell module. Install it (current user) if missing,
# then import it so the SMO types are available later in the script.
# --------------------------------------------------------------------
if (-not (Get-Module -ListAvailable -Name SqlServer)) {
    Write-Log "SqlServer module not found. Installing for current user..." WARN
    try {
        # Ensure the NuGet provider / PSGallery are available, then install.
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop | Out-Null
        Install-Module -Name SqlServer -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
    }
    catch {
        Write-Log "Failed to install the 'SqlServer' module automatically: $($_.Exception.Message)" ERROR
        Write-Log "Install it manually with:  Install-Module -Name SqlServer -Scope CurrentUser" ERROR
        Write-Error "Failed to install the 'SqlServer' module. See log: $LogPath"
        return
    }
}

Import-Module SqlServer -ErrorAction Stop

# Verify the SMO Server type is now available before proceeding.
if (-not ('Microsoft.SqlServer.Management.Smo.Server' -as [type])) {
    Write-Log "SMO types could not be loaded. Ensure the 'SqlServer' module is installed correctly." ERROR
    Write-Error "SMO types could not be loaded. See log: $LogPath"
    return
}

# Ensure the backup folder exists
if (-not (Test-Path $BackupFolder)) {
    New-Item -ItemType Directory -Path $BackupFolder -Force | Out-Null
}
else {
    # Clear any existing contents so each run starts with a clean folder
    # and stale scripts from previous runs are not left behind.
    Write-Log "Clearing existing contents of target folder: $BackupFolder"
    Get-ChildItem -Path $BackupFolder -Force | ForEach-Object {
        try {
            Remove-Item -Path $_.FullName -Recurse -Force -ErrorAction Stop
        }
        catch {
            Write-Log "Could not remove '$($_.FullName)': $($_.Exception.Message)" WARN
        }
    }
}

# ==========================================
# 2. Run Schema Compare to Find ALTERs
# ==========================================
Write-Log "Running Schema Compare to find ALTER actions using SQL Authentication..."

# --------------------------------------------------------------------
# Step A: Extract the SOURCE database to a .dacpac
# DeployReport cannot use a live database as its source, so we snapshot
# the source into a dacpac first, then compare that dacpac to the target.
# --------------------------------------------------------------------
Write-Log "Extracting source database to a dacpac..."

& $SqlPackagePath /Action:Extract `
    /SourceServerName:$SourceServer `
    /SourceDatabaseName:$SourceDatabase `
    /SourceUser:$SourceUser `
    /SourcePassword:$SourcePassword `
    /SourceTrustServerCertificate:True `
    /TargetFile:$SourceDacpac `
    /p:ExtractAllTableData=False `
    /p:VerifyExtraction=False *>> $LogPath

if ($LASTEXITCODE -ne 0 -or -not (Test-Path $SourceDacpac)) {
    Write-Log "Failed to extract the source database to a dacpac." ERROR
    Write-Error "Failed to extract the source database to a dacpac. See log: $LogPath"
    return
}

# --------------------------------------------------------------------
# Step B: DeployReport comparing the source dacpac against the target DB
# --------------------------------------------------------------------
& $SqlPackagePath /Action:DeployReport `
    /SourceFile:$SourceDacpac `
    /TargetServerName:$TargetServer `
    /TargetDatabaseName:$TargetDatabase `
    /TargetUser:$TargetUser `
    /TargetPassword:$TargetPassword `
    /TargetTrustServerCertificate:True `
    /OutputPath:$ReportPath `
    /p:ExcludeObjectTypes="Aggregates;ApplicationRoles;Assemblies;AsymmetricKeys;BrokerPriorities;Certificates;ColumnEncryptionKeys;ColumnMasterKeys;Contracts;DatabaseOptions;DatabaseRoles;DatabaseTriggers;Defaults;DatabaseScopedCredentials;EventNotifications;ExtendedProperties;Filegroups;Files;FileTables;FullTextCatalogs;FullTextStoplists;Logins;MessageTypes;PartitionFunctions;PartitionSchemes;Permissions;Queues;RemoteServiceBindings;RoleMembership;Rules;SearchPropertyLists;SecurityPolicies;Sequences;Services;Signatures;SymmetricKeys;Synonyms;Tables;UserDefinedDataTypes;UserDefinedTableTypes;ClrUserDefinedTypes;Users;XmlSchemaCollections" *>> $LogPath

# ==========================================
# 3. Parse XML & Extract Scripts from Target
# ==========================================
if (Test-Path $ReportPath) {    [xml]$xml = Get-Content $ReportPath
      # Target internal SSDT object types.
    # NOTE: This SqlPackage version reports procedures as "SqlProcedure"
    # and functions with SPECIFIC subtypes (SqlScalarFunction,
    # SqlInlineTableValuedFunction, SqlMultiStatementTableValuedFunction)
    # rather than a generic "SqlFunction".
    $targetTypes = @(
        "SqlView",
        "SqlProcedure",
        "SqlFunction",
        "SqlScalarFunction",
        "SqlInlineTableValuedFunction",
        "SqlMultiStatementTableValuedFunction"
    )

    # Operations to capture. We include Create/Refresh in addition to Alter
    # because SqlPackage often reports an object that must be dropped and
    # recreated (e.g. scalar functions) as Drop + Create rather than Alter.
    $targetOperations = @("Alter", "Create", "Refresh")    # Filter XML for the operations affecting our types.
    # Also exclude any object whose name contains "visibility", "InvetoryDiscrepancy",
    # or "gha" (case-insensitive).
    $alteredElements = $xml.DeploymentReport.Operations.Operation | 
                       Where-Object { $targetOperations -contains $_.Name } | 
                       Select-Object -ExpandProperty Item | 
                       Where-Object { $targetTypes -contains $_.Type } |
                       Where-Object { $_.Value -notmatch '(?i)visibility' } |
                       Where-Object { $_.Value -notmatch '(?i)InvetoryDiscrepancy' } |
                       Where-Object { $_.Value -notmatch '(?i)gha' } |
                       Sort-Object -Property Value -Unique

    if ($alteredElements) {
        Write-Log ("Found " + $alteredElements.Count + " modified objects. Connecting to Target Server using SQL Auth...")

        # Connect to Target via SMO using explicit SQL credentials
        $srv = New-Object Microsoft.SqlServer.Management.Smo.Server $TargetServer
        $srv.ConnectionContext.LoginSecure = $false  # Set to false to disable Windows Auth
        $srv.ConnectionContext.Login = $TargetUser
        $srv.ConnectionContext.Password = $TargetPassword

        try {
            $db = $srv.Databases[$TargetDatabase]

            if (-not $db) {
                Write-Log "Target database '$TargetDatabase' was not found on server '$TargetServer'. Check the name and permissions." ERROR
                Write-Error "Target database '$TargetDatabase' was not found. See log: $LogPath"
                return
            }

            # Configure SMO scripter options
            $scripter = New-Object Microsoft.SqlServer.Management.Smo.Scripter $srv
            $scripter.Options.ScriptDrops = $false
            $scripter.Options.IncludeIfNotExists = $false
            $scripter.Options.FileName = ""

            foreach ($item in $alteredElements) {
                # Parse out the clean schema and object name from the SSDT format: [schema].[object]
                if ($item.Value -match '\[(.*?)\]\.\[(.*?)\]') {
                    $schema     = $matches[1]
                    $objectName = $matches[2]
                } else {
                    $schema     = "dbo"
                    $objectName = $item.Value -replace '\[|\]', ''
                }            # Locate the exact corresponding object inside the Target Database
                $smoObject = $null
                switch ($item.Type) {
                    "SqlView" { 
                        $smoObject = $db.Views | Where-Object { $_.Schema -eq $schema -and $_.Name -eq $objectName }
                    }
                    "SqlProcedure" { 
                        $smoObject = $db.StoredProcedures | Where-Object { $_.Schema -eq $schema -and $_.Name -eq $objectName }
                    }
                    { $_ -in @("SqlFunction", "SqlScalarFunction", "SqlInlineTableValuedFunction", "SqlMultiStatementTableValuedFunction") } {
                        $smoObject = $db.UserDefinedFunctions | Where-Object { $_.Schema -eq $schema -and $_.Name -eq $objectName }
                    }
                }

                if ($smoObject) {                
                    Write-Log "Extracting script from Target: $schema.$objectName"
                
                    # Generate T-SQL script using SMO.
                    # Scripter.Script() returns a StringCollection, so cast it to a
                    # string array before joining, otherwise .ToString() on the
                    # collection yields the literal type name instead of the script.
                    $scriptLines = [string[]]$scripter.Script($smoObject)
                    $combinedScript = $scriptLines -join "`r`nGO`r`n"
                
                    # Define file output path
                    $fileName = "$objectName.sql"
                    $fullOutputPath = Join-Path $BackupFolder $fileName
                
                    # Save script file
                    $combinedScript | Out-File -FilePath $fullOutputPath -Encoding utf8 -Force
                } else {
                    Write-Log "Could not locate $schema.$objectName directly on Target database." WARN
                }
            }
            Write-Log "All target scripts successfully stored in: $BackupFolder"
        }        finally {
            # Always close the SMO/SQL connection, even if an error occurred above.
            if ($srv -and $srv.ConnectionContext -and $srv.ConnectionContext.IsOpen) {
                $srv.ConnectionContext.Disconnect()
                Write-Log "Target SQL connection closed."
            }
        }
    } else {
        Write-Log "No modified (Alter/Create/Refresh) Views, Procs, or Functions were detected in the compare." WARN
    }
} else {
    Write-Log "Failed to generate the schema comparison report." ERROR
    Write-Error "Failed to generate the schema comparison report. See log: $LogPath"
    return
}

# --------------------------------------------------------------------
# 4. Cleanup: clear sensitive credential variables from memory
# These held plain-text passwords, so remove them once we're done.
# --------------------------------------------------------------------
$SourcePassword = $null
$TargetPassword = $null
$Config         = $null
[System.GC]::Collect()

# --------------------------------------------------------------------
# 5. Cleanup: remove intermediate artifacts (dacpac + compare report)
# These are temporary files produced during the compare and are not
# needed once the individual .sql scripts have been generated.
# --------------------------------------------------------------------
foreach ($artifact in @($SourceDacpac, $ReportPath)) {
    if ($artifact -and (Test-Path $artifact)) {
        try {
            #Commented the Cleanup - SAI
            #Remove-Item -Path $artifact -Force -ErrorAction Stop
            Write-Log "Removed artifact: $artifact"
        }
        catch {
            Write-Log "Could not remove artifact '$artifact': $($_.Exception.Message)" WARN
        }
    }
}

Write-Log "===== Schema Compare export completed ====="

# Keep the console clean: only report overall success here.
Write-Host "Script executed successfully. Details logged to: $LogPath" -ForegroundColor Green
