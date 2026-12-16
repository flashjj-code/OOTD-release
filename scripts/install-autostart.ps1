param([string]$TsHost = $env:OOTD_TS_HOST)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (!(Test-Path -LiteralPath "$repo\dist\src\index.js")) { throw 'Run pnpm build first' }
$node = (Get-Command node.exe).Source
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited
if ($TsHost -and ($TsHost.Length -gt 253 -or $TsHost -cnotmatch '^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net\z')) {
    throw 'Expected a lowercase Tailscale hostname without port or path'
}
$arguments = '--eval "process.env.PORT=''13210'';process.env.OOTD_TS_HOST=process.argv[1]||'''';import(''./dist/src/index.js'')"'
if ($TsHost) { $arguments += " $TsHost" }
$action = New-ScheduledTaskAction -Execute $node -Argument $arguments -WorkingDirectory $repo
$settings = New-ScheduledTaskSettingsSet -Hidden -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName 'OOTD-Local' -Description "OOTD $repo" -Principal $principal -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) -Settings $settings
Start-ScheduledTask -TaskName 'OOTD-Local'