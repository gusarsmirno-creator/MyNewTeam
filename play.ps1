# play.ps1 — запуск QwenBro в один клик
#
# Что делает:
#   1. Проверяет, что открыты сервер локальной модели (127.0.0.1:8085)
#      и LAN-мир Minecraft. Порт LAN-мира ищется автоматически по процессу
#      javaw.exe и записывается в settings.js. Если что-то закрыто —
#      понятная подсказка на русском и ожидание Enter для перепроверки.
#   2. Запускает бота в отдельном окне (start_and_test.ps1).
#   3. Ждёт поднятия MindServer на порту 8080 и запускает голосовой мост
#      (start_voice.ps1; ответы бота — только текстом, без озвучки).
#
# Запуск: ярлык на Рабочем столе или
#   powershell -ExecutionPolicy Bypass -File .\play.ps1

param(
    [int]$ModelPort = 8085,          # порт сервера локальной модели
    [int]$GamePort = 0,              # 0 = авто-поиск порта LAN-мира у процесса javaw.exe
    [int]$MindServerPort = 8080,     # порт MindServer (mindcraft)
    [int]$MindServerTimeoutSec = 180 # сколько секунд ждать подъёма MindServer
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ScriptDir = $PSScriptRoot
Set-Location $ScriptDir

# Кеш моделей Whisper (faster-whisper) держим на диске X:, чтобы не заполнять C:
$env:HF_HOME = "X:\Set\cache\huggingface"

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

# Быстрая TCP-проверка MindServer: он биндится на 'localhost', что на Windows
# может оказаться IPv6-адресом ::1, поэтому проверяем оба лупбэка (127.0.0.1 и ::1).
# TcpClient(host, port) подключается синхронно; на закрытом лупбэк-порту
# отказ приходит за ~1-2 секунды, так что цикл опроса остаётся отзывчивым.
function Test-LoopbackPort {
    param([int]$Port)
    foreach ($addr in @('127.0.0.1', '::1')) {
        try {
            $client = New-Object System.Net.Sockets.TcpClient($addr, $Port)
            $client.Close()
            return $true
        } catch {
            # на этом адресе порт не слушают — пробуем следующий
        }
    }
    return $false
}

# Ищет слушающий локальный порт процессов java/javaw (LAN-мир Minecraft)
# через netstat -ano, исключая порты > 1024 служебные (8080 MindServer, 8085 модель).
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
            if ($port -gt 1024 -and $port -ne 8080 -and $port -ne 8085) { return $port }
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

Write-Host '=== QwenBro: запуск в один клик ===' -ForegroundColor Cyan

# --- Шаг 1. Сервер модели и LAN-мир (порт ищется автоматически) ---
while ($true) {
    $modelOk = Test-PortOpen -ComputerName '127.0.0.1' -Port $ModelPort

    $foundPort = if ($GamePort -gt 0) { $GamePort } else { Find-MinecraftPort }
    $gameOk = $foundPort -and (Test-PortOpen -ComputerName '127.0.0.1' -Port $foundPort)

    if ($modelOk -and $gameOk) {
        Write-Host "Сервер модели (порт $ModelPort) и LAN-мир (порт $foundPort) доступны." -ForegroundColor Green
        if ($GamePort -le 0) {
            Set-SettingsPort -Port $foundPort
            Write-Host "Порт LAN-мира записан в settings.js." -ForegroundColor Green
        }
        break
    }

    if (-not $modelOk) {
        Write-Host "СЕРВЕР МОДЕЛИ НЕ ОТВЕЧАЕТ: 127.0.0.1:$ModelPort закрыт." -ForegroundColor Red
        Write-Host 'Запусти локальный сервер модели (llama.cpp / LM Studio / vLLM) на порту 8085.' -ForegroundColor Yellow
    }
    if (-not $gameOk) {
        Write-Host 'LAN-МИР НЕ НАЙДЕН: процесс java/javaw не слушает локальный порт.' -ForegroundColor Red
        Write-Host 'Открой мир для сети в Minecraft (Esc -> Открыть для сети).' -ForegroundColor Yellow
    }
    Read-Host 'Когда всё готово, нажми Enter для повторной проверки'
}

# --- Шаг 2. Бот в отдельном окне ---
Write-Host 'Запускаю бота QwenBro в отдельном окне...' -ForegroundColor Cyan
$botScript = Join-Path $ScriptDir 'start_and_test.ps1'
Start-Process powershell -ArgumentList @('-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $botScript)) -WorkingDirectory $ScriptDir

# --- Шаг 3. Ожидание MindServer на порту 8080 ---
# Быстрая TCP-проверка через TcpClient (127.0.0.1 и ::1 — MindServer может
# слушать только IPv6-лупбэк), шаг цикла — 1 секунда.
Write-Host "Жду MindServer на порту $MindServerPort (максимум $MindServerTimeoutSec сек)..." -ForegroundColor Cyan
$deadline = (Get-Date).AddSeconds($MindServerTimeoutSec)
$mindOk = $false
while ((Get-Date) -lt $deadline) {
    if (Test-LoopbackPort -Port $MindServerPort) {
        $mindOk = $true
        break
    }
    Start-Sleep -Seconds 1
}
if ($mindOk) {
    Write-Host 'MindServer доступен.' -ForegroundColor Green
} else {
    Write-Host "MindServer не поднялся за $MindServerTimeoutSec сек — проверь окно бота и лог bot_test.log." -ForegroundColor Red
    Read-Host 'Нажми Enter, чтобы запустить голосовой мост всё равно, или закрой это окно'
}

# --- Шаг 4. Голосовой мост (по умолчанию только текст) ---
Write-Host 'Запускаю голосовой мост...' -ForegroundColor Cyan
$voiceScript = Join-Path $ScriptDir 'start_voice.ps1'
Start-Process powershell -ArgumentList @('-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $voiceScript)) -WorkingDirectory $ScriptDir

Write-Host ''
Write-Host 'Готово! Открыты два окна: бот и голосовой мост.' -ForegroundColor Green
Write-Host 'Держи V — говори, отпускай — QwenBro ответит текстом.' -ForegroundColor Green