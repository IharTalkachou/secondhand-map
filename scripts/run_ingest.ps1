# Запуск полного сбора данных внутри PostgreSQL.
# Локально — вручную; на облачной VM будет вызываться из cron.

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$psql = 'F:\PostgreSQL\18\bin\psql.exe'
$logDir = Join-Path $root 'logs'

$env:PGCLIENTENCODING = 'UTF8'

$url = (Get-Content (Join-Path $root '.env') |
        Where-Object { $_ -like 'DATABASE_URL=*' } |
        Select-Object -First 1) -split '=', 2 | Select-Object -Last 1

if (-not $url) {
    throw 'Не найдена строка DATABASE_URL в .env'
}

New-Item -ItemType Directory -Force $logDir | Out-Null
$logFile = Join-Path $logDir ('ingest_{0:yyyy-MM-dd_HH-mm-ss}.log' -f (Get-Date))
$outFile = "$logFile.stdout.tmp"
$errFile = "$logFile.stderr.tmp"

# psql пишет NOTICE в stderr; Start-Process отдаёт потоки как есть,
# без превращения stderr в ошибку PowerShell.
$argLine = '"{0}" -v ON_ERROR_STOP=1 -c "CALL ingest.run_all(''cron''::text);"' -f $url

$proc = Start-Process -FilePath $psql -ArgumentList $argLine `
    -NoNewWindow -Wait -PassThru `
    -RedirectStandardOutput $outFile -RedirectStandardError $errFile

$stdout = if (Test-Path $outFile) { Get-Content $outFile -Raw -Encoding UTF8 } else { '' }
$stderr = if (Test-Path $errFile) { Get-Content $errFile -Raw -Encoding UTF8 } else { '' }

$text = (($stderr, $stdout) -join "`n").Trim()
if ($text) {
    $text | Out-File -FilePath $logFile -Encoding utf8
    Write-Host $text
}

Remove-Item $outFile, $errFile -ErrorAction SilentlyContinue

if ($proc.ExitCode -ne 0) {
    throw "psql завершился с кодом $($proc.ExitCode). Лог: $logFile"
}

exit 0
