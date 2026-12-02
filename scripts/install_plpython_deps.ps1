# Установка зависимостей PL/Python (Python 3.13, под который собран PostgreSQL 18).
# Пакеты кладутся в общий каталог проекта и доступны службе NetworkService.

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$python = 'C:\Program Files\Python313\python.exe'
$libs = Join-Path $root 'py313_libs'
$requirements = Join-Path $root 'requirements-plpython.txt'

if (-not (Test-Path $python)) {
    throw "Не найден Python 3.13: $python. Он нужен PL/Python в PostgreSQL 18."
}

& $python -m pip install --disable-pip-version-check --upgrade --target $libs -r $requirements
if ($LASTEXITCODE -ne 0) {
    throw "pip завершился с ошибкой: $LASTEXITCODE"
}

# Служба PostgreSQL работает под NetworkService — даём только чтение
icacls $libs /grant 'NETWORK SERVICE:(OI)(CI)RX' | Out-Null

Write-Host "Зависимости PL/Python установлены в $libs"
