# Собирает программу жестов и ставит её в автозапуск: install.ps1 -Mac <адрес Mac в Tailscale>; -Remove убирает
param([string]$Mac, [switch]$Remove)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'RdGestures'
$exe = Join-Path $dir 'RdGestures.exe'
$task = 'RdGestures'

# Останавливаем прошлую версию
Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
Get-Process RdGestures -ErrorAction SilentlyContinue | Stop-Process -Force
if ($Remove) { Unregister-ScheduledTask -TaskName $task -Confirm:$false; 'removed'; return }

New-Item -ItemType Directory -Force $dir | Out-Null
if ($Mac) { [IO.File]::WriteAllText((Join-Path $dir 'mac.txt'), $Mac) }
Start-Sleep -Milliseconds 500
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /optimize /target:winexe "/out:$exe" "/lib:$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\WPF" /r:UIAutomationClient.dll /r:UIAutomationTypes.dll /r:WindowsBase.dll /r:System.Windows.Forms.dll (Join-Path $PSScriptRoot 'RdGestures.cs')
if ($LASTEXITCODE -ne 0) { throw 'build failed' }

# Запуск в сеансе пользователя с обычными правами: касания видны только там
# Имя берём из текущего входа: по SSH переменная USERDOMAIN содержит рабочую группу, а не компьютер
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 0 -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $task -Force -Action (New-ScheduledTaskAction -Execute $exe) -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) -Settings $set | Out-Null
Start-ScheduledTask -TaskName $task
Start-Sleep 2
Get-Process RdGestures | Select-Object Id, SessionId | Format-Table -HideTableHeaders
