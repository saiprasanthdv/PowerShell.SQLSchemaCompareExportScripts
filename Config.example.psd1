# --------------------------------------------------------------------
# EXAMPLE configuration for SchemaCompareExportScripts.ps1
#
# Copy this file to "SchemaCompareConfig.psd1" and replace the sample
# values with your own environment-specific settings.
#
# SECURITY NOTE: The real SchemaCompareConfig.psd1 contains credentials
# in plain text and is excluded from source control via .gitignore.
# Consider using a secret store (Windows Credential Manager, Azure Key
# Vault, etc.) for production use.
# --------------------------------------------------------------------
@{
    # 1. Connection details
    SourceServer   = 'SOURCE_SERVER\INSTANCE,PORT'
    SourceDatabase = 'SourceDbName'
    SourceUser     = 'source_user'
    SourcePassword = 'source_password'

    TargetServer   = 'TARGET_SERVER\INSTANCE,PORT'
    TargetDatabase = 'TargetDbName'
    TargetUser     = 'target_user'
    TargetPassword = 'target_password'

    # 2. Output paths.
    # NOTE: .psd1 files are data-only and CANNOT evaluate expressions
    # (e.g. string concatenation). ReportPath and SourceDacpac are derived
    # from ApplicationPath inside the main script.
    BackupFolder    = '\\server\share\Backup\Database Scripts'
    ApplicationPath = 'C:\Path\To\Schema Compare'

    # 3. SqlPackage.exe location (adjust for your Visual Studio version)
    SqlPackagePath = 'C:\Program Files\Microsoft Visual Studio\2022\Professional\Common7\IDE\Extensions\Microsoft\SQLDB\DAC\SqlPackage.exe'
}
