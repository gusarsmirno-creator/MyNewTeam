# start_and_test.ps1 — подготовка и запуск бота QwenBro (mindcraft)
# 1. Проверяет доступность локального API модели на 127.0.0.1:8085
# 2. Запускает бота: node main.js --profiles ./profiles/qwen_teammate.json
# 3. Пишет весь вывод (stdout+stderr) в bot_test.log

$ErrorActionPreference = 'Stop'

# Всегда работаем из папки скрипта (она же папка проекта mindcraft)
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

$ApiHost  = '127.0.0.1'
$ApiPort  = 8085
$LogFile  = Join-Path $ScriptDir 'bot_test.log'
$Profile  = './profiles/qwen_teammate.json'

Write-Host '=== Mindcraft: запуск ИИ-напарника QwenBro ===' -ForegroundColor Cyan

# --- 0. Проверка обязательных файлов ---
foreach ($f in @('main.js', 'keys.json', $Profile.TrimStart('./'))) {
    if (-not (Test-Path $f)) {
        Write-Error "Не найден файл: $f"
        exit 1
    }
}

# --- 1. Проверка доступности локального API на порту 8085 ---
function Test-PortOpen {
    param(
        [string]$ComputerName,
        [int]$Port,
        [int]$TimeoutMs = 2000
    )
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

Write-Host "Проверяю доступность API на ${ApiHost}:${ApiPort} ..."
if (-not (Test-PortOpen -ComputerName $ApiHost -Port $ApiPort)) {
    Write-Host "ПОРТ ЗАКРЫТ: локальный API на ${ApiHost}:${ApiPort} не отвечает." -ForegroundColor Red
    Write-Host 'Запусти сервер локальной модели (например, llama.cpp / vLLM / LM Studio) и повтори.' -ForegroundColor Yellow
    exit 1
}
Write-Host 'Порт открыт, сервер отвечает на TCP-уровне.' -ForegroundColor Green

# Дополнительная HTTP-проба (best effort): некоторые серверы могут не иметь маршрута /v1/models
try {
    $resp = Invoke-WebRequest -Uri "http://${ApiHost}:${ApiPort}/v1/models" -TimeoutSec 5 -UseBasicParsing
    Write-Host "HTTP $($resp.StatusCode) на /v1/models — OpenAI-совместимый эндпоинт жив." -ForegroundColor Green
} catch {
    Write-Host "HTTP-проба /v1/models без ответа (порт открыт — вероятно, нет такого маршрута): $($_.Exception.Message)" -ForegroundColor Yellow
}

# --- 2. Запуск бота с логированием в bot_test.log ---
# ВАЖНО: нельзя писать "node ... *>&1" напрямую. В Windows PowerShell 5.1 каждая строка stderr
# от native-команды становится ErrorRecord, и при $ErrorActionPreference='Stop' первая же строка
# (например "Error pinging server ... ECONNREFUSED" без запущенного MC-сервера) убивает пайплайн
# завершающей ошибкой. Весь вывод (stdout+stderr) объединяет cmd /c "... 2>&1" — в PowerShell
# он приходит как обычный stdout и не вызывает ошибок.
# UTF8-декодирование нужно, чтобы кириллица из UTF-8 вывода node (чат бота, логи) не портилась.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "Запускаю бота. Лог: $LogFile" -ForegroundColor Cyan
cmd /c "node main.js --profiles $Profile 2>&1" | Tee-Object -FilePath $LogFile -Append
$exitCode = $LASTEXITCODE

Write-Host "Бот завершился (код $exitCode). Полный лог: $LogFile"
