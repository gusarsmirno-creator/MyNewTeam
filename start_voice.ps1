# Запуск голосового моста voice_bridge.py
# Предварительно должен работать mindcraft с QwenBro (start_and_test.ps1):
#   MindServer на http://localhost:8080
#
# Использование:
#   .\start_voice.ps1                 - запуск моста (клавиша записи: V)
#   .\start_voice.ps1 -Hotkey b       - другая клавиша записи
#   .\start_voice.ps1 -Tts            - включить озвучку (по умолчанию только текст)
#
# Выход: Ctrl+C в окне моста.

param(
    [string]$Hotkey = "v",
    [string]$Agent = "QwenBro",
    [string]$Server = "http://localhost:8080",
    [string]$Model = "small",
    [switch]$Tts,
    [switch]$Setup   # сначала установить зависимости в venv
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$Root = $PSScriptRoot
Set-Location $Root

# Кеш моделей Whisper (faster-whisper) держим на диске X:, чтобы не заполнять C:
$env:HF_HOME = "X:\Set\cache\huggingface"

$VenvPython = Join-Path $Root "venv\Scripts\python.exe"

# --- создание venv при первом запуске (или с ключом -Setup) ---
if (-not (Test-Path $VenvPython) -or $Setup) {
    Write-Host "Создаю виртуальное окружение venv (Python 3.11)..." -ForegroundColor Cyan

    # ищем подходящий Python: 3.11 -> 3.13 -> 3.14 (на старых версиях колёса надёжнее)
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Python\Python311\python.exe",
        "$env:LOCALAPPDATA\Programs\Python\Python313\python.exe",
        "C:\Program Files\Python314\python.exe"
    )
    $pyExe = $null
    foreach ($c in $candidates) {
        if (Test-Path $c) { $pyExe = $c; break }
    }
    if (-not $pyExe) {
        $pyExe = (Get-Command python -ErrorAction SilentlyContinue).Source
    }
    if (-not $pyExe) {
        Write-Host "ОШИБКА: Python не найден. Установи Python 3.11 или 3.12." -ForegroundColor Red
        exit 1
    }

    & $pyExe -m venv "$Root\venv"
    if (-not $?) { Write-Host "ОШИБКА создания venv." -ForegroundColor Red; exit 1 }

    Write-Host "Устанавливаю зависимости из requirements_voice.txt..." -ForegroundColor Cyan
    & $VenvPython -m pip install --upgrade pip
    & $VenvPython -m pip install -r "$Root\requirements_voice.txt"
    if (-not $?) {
        Write-Host "ОШИБКА установки зависимостей." -ForegroundColor Red
        exit 1
    }
    Write-Host "Готово." -ForegroundColor Green
}

# --- проверка доступности MindServer ---
Write-Host "Проверяю MindServer на $Server ..." -ForegroundColor Cyan
try {
    $resp = Invoke-WebRequest -Uri "$Server/" -UseBasicParsing -TimeoutSec 5
    if ($resp.StatusCode -ne 200) { throw "HTTP $($resp.StatusCode)" }
    Write-Host "MindServer доступен." -ForegroundColor Green
} catch {
    Write-Host "ПРЕДУПРЕЖДЕНИЕ: MindServer не отвечает ($($_.Exception.Message))." -ForegroundColor Yellow
    Write-Host "Сначала запусти mindcraft (start_and_test.ps1), потомVoice Bridge." -ForegroundColor Yellow
    Write-Host "Продолжаю — мост будет ждать подключения." -ForegroundColor Yellow
}

# --- запуск моста ---
Write-Host ""
Write-Host "Голосовой мост запускается..." -ForegroundColor Green
Write-Host "  Держи [$($Hotkey.ToUpper())] — говори, отпусти — отправлю."
Write-Host "  Выход: Ctrl+C"
Write-Host ""

$argList = @(
    "$Root\voice_bridge.py",
    "--server", $Server,
    "--agent", $Agent,
    "--hotkey", $Hotkey,
    "--model", $Model
)
if ($Tts) { $argList += "--tts" }

& $VenvPython @argList