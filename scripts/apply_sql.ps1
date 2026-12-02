# Применяет SQL-миграции из каталога sql в алфавитном порядке.
# По умолчанию используется DATABASE_URL из .env, можно передать -Url явно.
#
#   powershell -File scripts\apply_sql.ps1
#   powershell -File scripts\apply_sql.ps1 -Url "postgresql://postgres@localhost/secondhand_lab"

param(
    [string]$Url = ''
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$psql = 'F:\PostgreSQL\18\bin\psql.exe'
$env:PGCLIENTENCODING = 'UTF8'

if (-not $Url) {
    $Url = (Get-Content (Join-Path $root '.env') |
            Where-Object { $_ -like 'DATABASE_URL=*' } |
            Select-Object -First 1) -split '=', 2 | Select-Object -Last 1
}

if (-not $Url) {
    throw 'Не найдена строка DATABASE_URL'
}

Get-ChildItem (Join-Path $root 'sql') -Filter '*.sql' |
    Sort-Object Name |
    ForEach-Object {
        Write-Host "=== $($_.Name) ==="
        & $psql $Url -v ON_ERROR_STOP=1 -f $_.FullName
        if ($LASTEXITCODE -ne 0) {
            throw "Ошибка при применении $($_.Name)"
        }
    }

Write-Host 'Миграции применены.'
