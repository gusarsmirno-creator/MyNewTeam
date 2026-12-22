# play.ps1 — запуск QwenBro в один клик
#
# Что делает:
#   1. Проверяет, что открыты сервер локальной модели (127.0.0.1:8085)
#      и LAN-мир Minecraft (127.0.0.1:55916). Если что-то закрыто —
#      понятная подсказка на русском и ожидание Enter для перепроверки.
#   2. Запускает бота в отдельном окне (start_and_test.ps1).
#   3. Ждёт поднятия MindServer на порту 8080 и запускает голосовой мост
#      (start_voice.ps1; ответы бота — только текстом, без озвучки).
#
# Запуск: ярлык на Рабочем столе или
#   powershell -ExecutionPolicy Bypass -File .\play.ps1

param(
    [int]$ModelPort = 8085,          # порт сервера локальной модели
    [int]$GamePort = 55916,          # порт LAN-мира Minecraft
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

Write-Host '=== QwenBro: запуск в один клик ===' -ForegroundColor Cyan

# --- Шаг 1. Сервер модели и LAN-мир должны быть открыты ---
while ($true) {
    $modelOk = Test-PortOpen -ComputerName '127.0.0.1' -Port $ModelPort
    $gameOk  = Test-PortOpen -ComputerName '127.0.0.1' -Port $GamePort

    if ($modelOk -and $gameOk) {
        Write-Host "Сервер модели (порт $ModelPort) и LAN-мир (порт $GamePort) доступны." -ForegroundColor Green
        break
    }

    if (-not $modelOk) {
        Write-Host "СЕРВЕР МОДЕЛИ НЕ ОТВЕЧАЕТ: 127.0.0.1:$ModelPort закрыт." -ForegroundColor Red
        Write-Host 'Запусти локальный сервер модели (llama.cpp / LM Studio / vLLM) на порту 8085.' -ForegroundColor Yellow
    }
    if (-not $gameOk) {
        Write-Host "LAN-МИР НЕ ОТКРЫТ: 127.0.0.1:$GamePort закрыт." -ForegroundColor Red
        Write-Host "Открой Minecraft: одиночный мир -> ESC -> 'Открыть для сети' (порт должен быть $GamePort)." -ForegroundColor Yellow
    }
    Read-Host 'Когда всё готово, нажми Enter для повторной проверки'
}

# --- Шаг 2. Бот в отдельном окне ---
Write-Host 'Запускаю бота QwenBro в отдельном окне...' -ForegroundColor Cyan
$botScript = Join-Path $ScriptDir 'start_and_test.ps1'
Start-Process powershell -ArgumentList @('-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $botScript)) -WorkingDirectory $ScriptDir

# --- Шаг 3. Ожидание MindServer на порту 8080 ---
Write-Host "Жду MindServer на порту $MindServerPort (максимум $MindServerTimeoutSec сек)..." -ForegroundColor Cyan
$deadline = (Get-Date).AddSeconds($MindServerTimeoutSec)
$mindOk = $false
while ((Get-Date) -lt $deadline) {
    if (Test-PortOpen -ComputerName '127.0.0.1' -Port $MindServerPort -TimeoutMs 1000) {
        $mindOk = $true
        break
    }
    Start-Sleep -Seconds 2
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