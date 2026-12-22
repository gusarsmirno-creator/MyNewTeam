# start_and_test.ps1 — подготовка и запуск бота QwenBro (mindcraft)
# 1. Проверяет доступность локального API модели на 127.0.0.1:8085
# 2. Ищет порт LAN-мира у процесса javaw.exe, пишет его в settings.js
# 3. Запускает бота: node main.js --profiles ./profiles/qwen_teammate.json
# 4. Пишет весь вывод (stdout+stderr) в bot_test.log

$ErrorActionPreference = 'Stop'

# Всегда работаем из папки скрипта (она же папка проекта mindcraft)
$ScriptDir = $PSScriptRoot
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

# --- 1.5. Порт LAN-мира: авто-поиск у java/javaw и запись в settings.js ---
# Ищет слушающий локальный порт процессов java/javaw через netstat -ano,
# исключая 8080 и 8085.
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

while ($true) {
    $foundPort = Find-MinecraftPort
    if ($foundPort -and (Test-PortOpen -ComputerName '127.0.0.1' -Port $foundPort)) {
        Set-SettingsPort -Port $foundPort
        Write-Host "Порт LAN-мира найден: $foundPort — записан в settings.js." -ForegroundColor Green
        break
    }
    Write-Host 'LAN-МИР НЕ НАЙДЕН: процесс java/javaw не слушает локальный порт.' -ForegroundColor Red
    Write-Host 'Открой мир для сети в Minecraft (Esc -> Открыть для сети).' -ForegroundColor Yellow
    Read-Host 'Когда мир открыт, нажми Enter для повторной проверки'
}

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
