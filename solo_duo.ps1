# solo_duo.ps1 — запуск пары QwenBro + QwenSis в один клик
#
# Что делает:
#   1. Проверяет, что открыт сервер локальной модели (127.0.0.1:8085).
#   2. Ищет через netstat -ano открытый LAN-порт мира Minecraft у процесса
#      java/javaw и записывает его в settings.js (UTF-8 без BOM).
#   3. Запускает сразу обоих ботов:
#      node main.js --profiles ./profiles/qwen_teammate.json ./profiles/qwen_sis.json
#
# Запуск:
#   powershell -ExecutionPolicy Bypass -File .\solo_duo.ps1

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ScriptDir = $PSScriptRoot
Set-Location $ScriptDir

$ApiHost = '127.0.0.1'
$ApiPort = 8085
$Files   = @('main.js', 'keys.json', './profiles/qwen_teammate.json', './profiles/qwen_sis.json')

Write-Host '=== Mindcraft: запуск пары QwenBro + QwenSis ===' -ForegroundColor Cyan

# --- 0. Проверка обязательных файлов ---
foreach ($f in $Files) {
    if (-not (Test-Path $f)) {
        Write-Error "Не найден файл: $f"
        exit 1
    }
}

# --- 1. Сервер локальной модели (TCP-проба) ---
function Test-PortOpen {
    param([string]$ComputerName, [int]$Port, [int]$TimeoutMs = 2000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($ComputerName, $Port, $null, $null)
        $ok = $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($ok -and $client.Connected) { return $true }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

while (-not (Test-PortOpen -ComputerName $ApiHost -Port $ApiPort)) {
    Write-Host "СЕРВЕР МОДЕЛИ НЕ ОТВЕЧАЕТ: ${ApiHost}:${ApiPort} закрыт." -ForegroundColor Red
    Write-Host 'Запусти локальный сервер модели (llama.cpp / LM Studio / vLLM) на порту 8085.' -ForegroundColor Yellow
    Read-Host 'Когда всё готово, нажми Enter для повторной проверки'
}
Write-Host "Сервер модели доступен (порт $ApiPort)." -ForegroundColor Green

# --- 2. LAN-порт мира: поиск у java/javaw через netstat -ano ---
# Исключаются служебные порты 8080 (MindServer) и 8085 (модель).
function Find-MinecraftPort {
    try {
        $javaPids = @(Get-Process -Name java, javaw -ErrorAction SilentlyContinue).Id
        if ($javaPids.Count -eq 0) { return $null }
        foreach ($line in (& netstat -ano 2>$null)) {
            $f = $line -split '\s+' | Where-Object { $_ }
            if ($f.Count -lt 5 -or $f[3] -ne 'LISTENING') { continue }
            $ownerPid = 0
            if (-not [int]::TryParse($f[4], [ref]$ownerPid)) { continue }
            if ($javaPids -notcontains $ownerPid) { continue }
            # порт — всё после последнего двоеточия: работает для 0.0.0.0:PORT, [::]:PORT и 127.0.0.1:PORT
            $addr = $f[1]
            $idx = $addr.LastIndexOf(':')
            if ($idx -lt 0) { continue }
            $port = 0
            if (-not [int]::TryParse($addr.Substring($idx + 1), [ref]$port)) { continue }
            if ($port -gt 1024 -and $port -ne 8080 -and $port -ne $ApiPort) { return $port }
        }
    } catch { }
    return $null
}

# Обновляет значение "port" в settings.js, сохраняя UTF-8 без BOM
function Set-SettingsPort {
    param([int]$Port)
    $settingsPath = Join-Path $ScriptDir 'settings.js'
    $text = [System.IO.File]::ReadAllText($settingsPath)
    $text = [regex]::Replace($text, '("port"\s*:\s*)-?\d+', ('${1}' + $Port), 1)
    [System.IO.File]::WriteAllText($settingsPath, $text, (New-Object System.Text.UTF8Encoding($false)))
}

while ($true) {
    $foundPort = Find-MinecraftPort
    if ($foundPort -and (Test-PortOpen -ComputerName '127.0.0.1' -Port $foundPort)) {
        Set-SettingsPort -Port $foundPort
        Write-Host "LAN-порт мира найден: $foundPort — записан в settings.js." -ForegroundColor Green
        break
    }
    Write-Host 'LAN-МИР НЕ НАЙДЕН: процесс java/javaw не слушает локальный порт.' -ForegroundColor Red
    Write-Host 'Открой мир для сети в Minecraft (Esc -> Открыть для сети).' -ForegroundColor Yellow
    Read-Host 'Когда мир открыт, нажми Enter для повторной проверки'
}

# --- 3. Запуск обоих ботов ---
# node запускается напрямую, без пайплайпов: в Windows PowerShell 5.1 каждая
# строка stderr от native-команды в пайпе становится ErrorRecord и при
# $ErrorActionPreference='Stop' роняет скрипт на первом же предупреждении.
Write-Host 'Запускаю QwenBro и QwenSis...' -ForegroundColor Cyan
node main.js --profiles ./profiles/qwen_teammate.json ./profiles/qwen_sis.json
$exitCode = $LASTEXITCODE

Write-Host "Боты завершились (код $exitCode)."