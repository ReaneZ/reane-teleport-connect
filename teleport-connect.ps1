#Requires -Version 5.1
<#
    Teleport Auto Connect
    ---------------------
    Подключение к серверам через Teleport (tsh):
      - проверка окружения, установка / обновление клиента tsh (без прав администратора);
      - вход с выбором времени действия ключа (TTL) и способа авторизации;
      - перевыпуск ключа, если он скоро истекает;
      - меню серверов с возвратом после выхода из SSH.

    Запуск: start-teleport.bat (рядом должны лежать teleport-connect.ps1 и ИНСТРУКЦИЯ.txt)
#>

# ======================= Настройки =======================
$Clusters       = @("auth.pu.reane.com.ua:443")                  # адреса Teleport proxy
$InstallDir     = Join-Path $env:LOCALAPPDATA "Programs\Teleport"  # куда ставить tsh (права администратора не нужны)
$TtlWarnMinutes = 60                                               # предлагать перевыпуск, если до конца ключа меньше N минут
# =========================================================

$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$HelpFile  = Join-Path $ScriptDir "ИНСТРУКЦИЯ.txt"
$script:Tsh = $null

# Снимаем пометку «файл из Интернета» с файлов скрипта (после пересылки через мессенджер / почту)
Get-ChildItem -Path $ScriptDir -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue

# ---------------------- Вспомогательные функции ----------------------
function Write-Ok([string]$t)   { Write-Host "  ✅ $t" -ForegroundColor Green }
function Write-Warn([string]$t) { Write-Host "  ⚠️  $t" -ForegroundColor Yellow }
function Write-Err([string]$t)  { Write-Host "  ❌ $t" -ForegroundColor Red }
function Write-Info([string]$t) { Write-Host "     $t" -ForegroundColor DarkGray }

function Exit-Script([int]$Code = 0) {
    Read-Host "`nНажмите Enter для выхода"
    exit $Code
}

# Да/Нет: Y, Д, Yes, Да. Пустой ввод = значение по умолчанию.
function Test-Yes([string]$Answer, [bool]$Default = $true) {
    if ([string]::IsNullOrWhiteSpace($Answer)) { return $Default }
    return ($Answer.Trim() -match '^(y|yes|д|да)')
}

function Test-HelpKey([string]$Answer) {
    return ($Answer -and $Answer.Trim() -match '^(h|р|help|\?)$')
}

function Show-Help {
    if (Test-Path $HelpFile) {
        Start-Process notepad.exe -ArgumentList "`"$HelpFile`""
        Write-Info "Инструкция открыта в Блокноте: $HelpFile"
    } else {
        Write-Host ""
        Write-Host "  Краткая инструкция" -ForegroundColor Cyan
        Write-Host "  1. Выберите сеть (Enter = первая)."
        Write-Host "  2. Введите логин Teleport, выберите время ключа и способ входа."
        Write-Host "  3. Подтвердите вход в окне Windows Hello / ключом безопасности."
        Write-Host "  4. Выберите сервер и введите SSH-логин (например, root)."
        Write-Host "  [0] в меню серверов — только получить ключ и выйти (для VS Code / Cursor)."
        Write-Host "  Полная инструкция — файл ИНСТРУКЦИЯ.txt рядом со скриптом."
    }
}

function Format-Minutes([int]$Minutes) {
    if ($Minutes -lt 0) { return "0м" }
    $h = [int][Math]::Floor($Minutes / 60)
    $m = $Minutes % 60
    if ($h -gt 0 -and $m -gt 0) { return "${h}ч ${m}м" }
    if ($h -gt 0) { return "${h}ч" }
    return "${m}м"
}

# Перевод введённого времени в минуты.
# Число без единиц = часы (24 → 24 часа). Поддерживаются: 90m, 30мин, 1.5h, 24 часа, 2д.
function ConvertTo-TtlMinutes([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim().ToLower().Replace(',', '.')
    if ($t -notmatch '^(\d+(?:\.\d+)?)\s*([a-zа-яё]*)\.?$') { return $null }
    $num  = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    $unit = $Matches[2]
    $min  = $null
    switch -Regex ($unit) {
        '^(|h|hr|hrs|hour|hours|ч|час|часа|часов)$'                  { $min = $num * 60;   break }
        '^(m|min|mins|minute|minutes|м|мин|минута|минуты|минут)$'    { $min = $num;        break }
        '^(d|day|days|д|дн|день|дня|дней)$'                          { $min = $num * 1440; break }
    }
    if ($null -eq $min) { return $null }
    $min = [int][Math]::Round($min)
    if ($min -lt 1) { return $null }
    return $min
}

function Get-ClusterPing([string]$Proxy) {
    try {
        $raw = (curl.exe -s --max-time 7 "https://$Proxy/webapi/ping") -join ""
        if ($LASTEXITCODE -eq 0 -and $raw) { return ($raw | ConvertFrom-Json) }
    } catch { }
    return $null
}

function Get-TshVersion([string]$Path) {
    try {
        $vi = (Get-Item $Path -ErrorAction Stop).VersionInfo
        $s = "$($vi.FileMajorPart).$($vi.FileMinorPart).$($vi.FileBuildPart)"
        if ($s -ne "0.0.0") { return [version]$s }
    } catch { }
    try {
        $out = (& $Path version 2>$null | Select-Object -First 1)
        if ($out -match 'v(\d+\.\d+\.\d+)') { return [version]$Matches[1] }
    } catch { }
    return $null
}

# Ищем все установленные tsh.exe и берём самую свежую версию
function Find-Tsh {
    $list = @()
    Get-Command tsh.exe -All -ErrorAction SilentlyContinue | ForEach-Object { $list += $_.Source }
    $list += @(
        (Join-Path $InstallDir "tsh.exe"),
        "C:\Teleport\tsh.exe",
        (Join-Path $env:ProgramFiles "Teleport\tsh.exe"),
        (Join-Path $env:ProgramFiles "Teleport Connect\resources\bin\tsh.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Teleport Connect\resources\bin\tsh.exe")
    )
    $found = @($list | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
    if ($found.Count -eq 0) { return $null }
    return ($found | Sort-Object { Get-TshVersion $_ } -Descending | Select-Object -First 1)
}

function Test-DirWritable([string]$Dir) {
    try {
        if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir -Force -ErrorAction Stop | Out-Null }
        $probe = Join-Path $Dir (".write_test_" + [guid]::NewGuid().ToString("N"))
        [IO.File]::WriteAllText($probe, "x")
        Remove-Item $probe -Force
        return $true
    } catch { return $false }
}

function Add-ToUserPath([string]$Dir) {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $parts = @()
    if ($userPath) { $parts = @($userPath -split ';' | Where-Object { $_ }) }
    if ($parts -notcontains $Dir) {
        [Environment]::SetEnvironmentVariable("Path", (($parts + $Dir) -join ';'), "User")
    }
    if (($env:Path -split ';') -notcontains $Dir) { $env:Path = "$Dir;$env:Path" }
}

# Скачивание официального архива Teleport, проверка SHA256 и установка в папку
function Install-Tsh([string]$Version, [string]$TargetDir) {
    $zipName = "teleport-v$Version-windows-amd64-bin.zip"
    $url     = "https://cdn.teleport.dev/$zipName"
    $zip     = Join-Path $env:TEMP $zipName
    $tmp     = Join-Path $env:TEMP ("teleport-" + [guid]::NewGuid().ToString("N"))

    Write-Host "`n  ⏳ Скачивание Teleport v$Version (~100 МБ)..." -ForegroundColor Cyan
    curl.exe -L --fail --progress-bar -o "$zip" "$url"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $zip)) {
        Write-Err "Не удалось скачать $url"
        return $false
    }

    $expected = $null
    try { $expected = (((curl.exe -s --fail --max-time 15 "$url.sha256") -join "") -split '\s+')[0] } catch { }
    $actual = (Get-FileHash $zip -Algorithm SHA256).Hash
    if ($expected -and $expected -match '^[0-9a-fA-F]{64}$') {
        if ($expected -ne $actual) {
            Write-Err "Контрольная сумма SHA256 не совпала — файл повреждён. Установка отменена."
            Remove-Item $zip -Force -ErrorAction SilentlyContinue
            return $false
        }
        Write-Ok "Контрольная сумма SHA256 совпадает"
    } else {
        Write-Warn "Не удалось проверить контрольную сумму (файл .sha256 недоступен)"
    }

    try {
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        tar.exe -xf "$zip" -C "$tmp"
        if ($LASTEXITCODE -ne 0) { throw "ошибка распаковки архива" }
        if (-not (Test-Path $TargetDir)) { New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null }

        # Всегда ставим tsh.exe; tctl/tbot обновляем, только если они уже лежат в этой папке
        Get-ChildItem $tmp -Recurse -Filter *.exe | ForEach-Object {
            $dest = Join-Path $TargetDir $_.Name
            if ($_.Name -eq "tsh.exe" -or (Test-Path $dest)) {
                Copy-Item $_.FullName -Destination $dest -Force -ErrorAction Stop
            }
        }
        return $true
    } catch {
        Write-Err "Ошибка установки: $($_.Exception.Message)"
        Write-Info "Если файл занят — закройте VS Code / Cursor / Teleport Connect и запустите скрипт снова."
        return $false
    } finally {
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Текущая сессия Teleport для кластера (или $null)
function Get-TshSession([string]$ClusterHost) {
    try {
        $j = ((& $script:Tsh status --format=json 2>$null) -join "`n") | ConvertFrom-Json
        if ($j -and $j.active -and $j.active.cluster -eq $ClusterHost) {
            $raw = $j.active.valid_until
            if ($raw -is [datetime]) { $until = $raw.ToLocalTime() }
            else { $until = [datetimeoffset]::Parse($raw, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime }
            return [pscustomobject]@{
                Username   = $j.active.username
                ValidUntil = $until
                Remaining  = $until - (Get-Date)
            }
        }
    } catch { }
    return $null
}

# Останавливаем фоновые "tsh proxy ssh" (VS Code / Cursor / Codex), которые
# блокируют окно Windows Hello (ошибка webauthn 2147944191 / 0x800706FF)
function Stop-StuckTshProxies([bool]$Silent = $true) {
    $stuck = Get-CimInstance Win32_Process -Filter "Name = 'tsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match "proxy\s+ssh" }
    if ($stuck) {
        foreach ($p in $stuck) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 400
        if (-not $Silent) {
            Write-Info "🧹 Завершены фоновые процессы tsh proxy (канал Windows Hello свободен)"
        }
    }
}

# ============================== Старт ==============================
Clear-Host
Write-Host ""
Write-Host "  ┌─────────────────────────────────────────────────────────┐" -ForegroundColor Cyan
Write-Host "  │                 TELEPORT AUTO CONNECT                   │" -ForegroundColor Cyan
Write-Host "  │        Безопасный доступ к инфраструктуре REANE         │" -ForegroundColor DarkCyan
Write-Host "  └─────────────────────────────────────────────────────────┘" -ForegroundColor Cyan

Stop-StuckTshProxies -Silent $true

# ---------------------- Выбор сети ----------------------
Write-Host "`n=== 🌐 Сеть подключения ===" -ForegroundColor Cyan
for ($i = 0; $i -lt $Clusters.Count; $i++) {
    $cName = $Clusters[$i]
    $cHost = ($cName -split ':')[0]
    $cPort = ($cName -split ':')[1]
    $portDesc = if ($cPort) { "порт $cPort" } else { "порт 443" }
    $mainNote = if ($i -eq 0) { " · основной кластер" } else { "" }
    Write-Host "  [$($i + 1)] 🟢 $cHost" -NoNewline -ForegroundColor Green
    Write-Host " ($portDesc$mainNote)" -ForegroundColor DarkGray
}
Write-Host "  ─────────────────────────────────────────────────────────" -ForegroundColor DarkGray
Write-Host "  💡 Нажмите H в любой момент для вызова справки" -ForegroundColor DarkGray

while ($true) {
    $ans = Read-Host "`nВыберите номер сети (Enter = 1, H = инструкция)"
    if (Test-HelpKey $ans) { Show-Help; continue }
    $idx = 1
    if (-not [string]::IsNullOrWhiteSpace($ans) -and (-not [int]::TryParse($ans, [ref]$idx) -or $idx -lt 1 -or $idx -gt $Clusters.Count)) {
        Write-Err "Неверный номер сети"
        continue
    }
    break
}
$selectedCluster = $Clusters[$idx - 1]
$clusterHost = ($selectedCluster -split ':')[0]

# ---------------------- Проверка окружения ----------------------
Write-Host "`n=== 🧰 Проверка окружения ===" -ForegroundColor Cyan

$os = [Environment]::OSVersion.Version
if ($os.Build -lt 17063) {
    Write-Err "Нужна Windows 10 версии 1803 или новее (сейчас сборка $($os.Build))"
    Exit-Script 1
}
Write-Ok "Windows $($os.Major).$($os.Minor) (сборка $($os.Build)), PowerShell $($PSVersionTable.PSVersion)"

foreach ($tool in @("curl.exe", "tar.exe")) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Write-Err "Не найдена системная утилита $tool (входит в Windows 10 1803+)"
        Exit-Script 1
    }
}
Write-Ok "Системные утилиты curl и tar на месте"

$reaneRoot = Get-ChildItem Cert:\CurrentUser\Root, Cert:\LocalMachine\Root -ErrorAction SilentlyContinue |
    Where-Object { $_.Thumbprint -eq "11E7E4087D771BE3FF4582C8E8045680A966ABDB" } | Select-Object -First 1

if ($reaneRoot) {
    Write-Ok "Корневой сертификат REANE Root CA доверен (статус: Valid)"
} else {
    Write-Warn "Корневой сертификат REANE Root CA не установлен в Доверенные центры"
    if (Get-Command reane-trust -ErrorAction SilentlyContinue) {
        Write-Info "Запуск мастера доверия: reane-trust ca-install-root..."
        reane-trust ca-install-root
    }
}

$ping = Get-ClusterPing $selectedCluster
$serverVer = $null
if ($ping -and $ping.server_version) {
    try { $serverVer = [version]$ping.server_version } catch { }
    Write-Ok "Сервер $clusterHost доступен (Teleport v$($ping.server_version))"
} else {
    Write-Warn "Сервер $clusterHost не отвечает — проверьте интернет / VPN"
}

$script:Tsh = Find-Tsh
if (-not $script:Tsh) {
    Write-Warn "Клиент Teleport (tsh) не установлен"
    if (-not $serverVer) {
        Write-Err "Нельзя определить нужную версию tsh — сервер недоступен. Проверьте сеть и запустите снова."
        Exit-Script 1
    }
    $ans = Read-Host "  Установить Teleport tsh v$serverVer в `"$InstallDir`"? (Enter/Y = Да, N = Нет)"
    if (-not (Test-Yes $ans)) {
        Write-Info "Без tsh скрипт работать не может. Подробности — в ИНСТРУКЦИЯ.txt"
        Exit-Script 1
    }
    if (-not (Install-Tsh "$serverVer" $InstallDir)) { Exit-Script 1 }
    Add-ToUserPath $InstallDir
    $script:Tsh = Join-Path $InstallDir "tsh.exe"
    Write-Ok "tsh v$(Get-TshVersion $script:Tsh) установлен и добавлен в PATH пользователя"
} else {
    $localVer = Get-TshVersion $script:Tsh
    Write-Ok "tsh найден: $($script:Tsh) (v$localVer)"

    if ($serverVer -and $localVer -and $localVer -lt $serverVer) {
        if ($localVer.Major -lt $serverVer.Major) {
            Write-Warn "Клиент v$localVer сильно отстаёт от сервера v$serverVer — возможны ошибки входа"
        } else {
            Write-Warn "Доступно обновление tsh: v$localVer → v$serverVer"
        }
        $ans = Read-Host "  Обновить tsh до v$serverVer? (Enter/Y = Да, N = Пропустить)"
        if (Test-Yes $ans) {
            $targetDir = Split-Path -Parent $script:Tsh
            if ($targetDir -like "*Teleport Connect*") {
                Write-Info "Этот tsh входит в Teleport Connect и обновляется вместе с ним — ставлю отдельную копию."
                $targetDir = $InstallDir
            } elseif (-not (Test-DirWritable $targetDir)) {
                Write-Info "Нет прав на запись в $targetDir — ставлю отдельную копию."
                $targetDir = $InstallDir
            }
            if (Install-Tsh "$serverVer" $targetDir) {
                if ($targetDir -eq $InstallDir) { Add-ToUserPath $InstallDir }
                $script:Tsh = Join-Path $targetDir "tsh.exe"
                Write-Ok "tsh обновлён до v$(Get-TshVersion $script:Tsh)"
            }
        }
    }

    if (-not (Get-Command tsh.exe -ErrorAction SilentlyContinue)) {
        $tshDir = Split-Path -Parent $script:Tsh
        $ans = Read-Host "  tsh нет в PATH. Добавить `"$tshDir`" в PATH пользователя? (Enter/Y = Да, N = Нет)"
        if (Test-Yes $ans) { Add-ToUserPath $tshDir; Write-Ok "Папка добавлена в PATH (для новых окон терминала)" }
    }
}

if (Get-Command ssh.exe -ErrorAction SilentlyContinue) {
    Write-Ok "Клиент OpenSSH установлен (нужен для VS Code / Cursor Remote-SSH)"
} else {
    Write-Info "Клиент OpenSSH не найден — нужен только для VS Code / Cursor Remote-SSH."
    Write-Info "Установка: Параметры → Система → Дополнительные компоненты → «Клиент OpenSSH»."
}

# Возможности установленной версии tsh
$loginHelp = (& $script:Tsh login --help 2>&1) -join "`n"
$supportsForce      = $loginHelp -match '\[no-\]force'
$supportsBrowserMfa = $loginHelp -match 'sso, browser'

# ---------------------- Текущая сессия ----------------------
$needLogin = $true
$session = Get-TshSession $clusterHost
if ($session -and $session.Remaining.TotalMinutes -gt 1) {
    $remMin = [int][Math]::Floor($session.Remaining.TotalMinutes)
    $untilStr = $session.ValidUntil.ToString("dd.MM HH:mm")
    $expiringSoon = $remMin -lt $TtlWarnMinutes

    Write-Host "`n=== 🔑 Текущий ключ ===" -ForegroundColor Cyan
    if ($expiringSoon) {
        Write-Warn "Ключ пользователя $($session.Username) скоро истечёт: осталось $(Format-Minutes $remMin) (до $untilStr)"
    } else {
        Write-Ok "Активный ключ пользователя $($session.Username): осталось $(Format-Minutes $remMin) (до $untilStr)"
    }
    Write-Host "  [1] Продолжить с текущим ключом" -ForegroundColor Green
    Write-Host "  [2] Перевыпустить ключ (новое время / другой логин)" -ForegroundColor Yellow
    Write-Host "  [3] Выйти из учётной записи (logout) и закрыть скрипт" -ForegroundColor DarkGray

    $defaultChoice = "1"
    if ($expiringSoon) { $defaultChoice = "2" }
    $ans = Read-Host "`nВаш выбор (Enter = $defaultChoice)"
    if ([string]::IsNullOrWhiteSpace($ans)) { $ans = $defaultChoice }

    switch ($ans.Trim()) {
        "1" { $needLogin = $false }
        "3" {
            & $script:Tsh logout
            Write-Ok "Вы вышли из Teleport. Ключи удалены с компьютера."
            Exit-Script 0
        }
        default { $needLogin = $true }
    }
}

# ---------------------- Вход ----------------------
if ($needLogin) {
    # Логин по умолчанию — из текущего / прошлого профиля этого компьютера
    $defaultUser = $null
    if ($session) {
        $defaultUser = $session.Username
    } else {
        $profileFile = Join-Path $env:USERPROFILE ".tsh\$clusterHost.yaml"
        if (Test-Path $profileFile) {
            $m = Select-String -Path $profileFile -Pattern '^user:\s*(\S+)' | Select-Object -First 1
            if ($m) { $defaultUser = $m.Matches[0].Groups[1].Value }
        }
    }

    Write-Host "`n=== 👤 Учётная запись Teleport ===" -ForegroundColor Cyan
    while ($true) {
        if ($defaultUser) { $teleportUser = Read-Host "Введите ваш логин Teleport (Enter = $defaultUser)" }
        else              { $teleportUser = Read-Host "Введите ваш логин Teleport" }
        if ([string]::IsNullOrWhiteSpace($teleportUser)) { $teleportUser = $defaultUser }
        if (-not [string]::IsNullOrWhiteSpace($teleportUser)) { $teleportUser = $teleportUser.Trim(); break }
        Write-Err "Логин не может быть пустым"
    }

    # --- Время действия ключа (tsh принимает --ttl в минутах) ---
    Write-Host "`n=== ⏳ Время действия ключа ===" -ForegroundColor Cyan
    Write-Host "  [1] 12 часов (по умолчанию)" -ForegroundColor Green
    Write-Host "  [2] 8 часов  (рабочий день)"
    Write-Host "  [3] 4 часа"
    Write-Host "  [4] 1 час"
    Write-Host "  [5] 24 часа  (сутки)"
    Write-Host "  [6] Своё значение (например: 30m, 2h, 36h)"
    $ans = Read-Host "`nВыберите время ключа (Enter = 12 часов)"
    switch ($ans) {
        "2"     { $ttlMinutes = 480 }
        "3"     { $ttlMinutes = 240 }
        "4"     { $ttlMinutes = 60 }
        "5"     { $ttlMinutes = 1440 }
        "6"     {
            while ($true) {
                $custom = Read-Host "Введите время: число = часы (24), или с единицей: 90m, 30 мин, 1.5h, 2д"
                $ttlMinutes = ConvertTo-TtlMinutes $custom
                if ($ttlMinutes) { break }
                Write-Err "Не удалось распознать «$custom». Примеры: 24, 24 часа, 36h, 90m, 2д"
            }
        }
        default { $ttlMinutes = 720 }
    }

    # --- Способ авторизации ---
    Write-Host "`n=== 🔐 Способ авторизации ===" -ForegroundColor Cyan
    Write-Host "  [1] Пароль + Windows Hello / ключ безопасности (по умолчанию)" -ForegroundColor Green
    Write-Host "  [2] Passwordless — вход без пароля по Passkey"
    Write-Host "  [3] Пароль + одноразовый код (OTP) из приложения"
    if ($supportsBrowserMfa) { Write-Host "  [4] Подтверждение через браузер (если окно Windows Hello не видит ключ)" }
    $authChoice = Read-Host "`nВыберите способ входа (Enter = 1)"

    while ($true) {
        $loginArgs = @("login", "--proxy=$selectedCluster", "--user=$teleportUser", "--ttl=$ttlMinutes")
        switch ($authChoice) {
            "2" { $loginArgs += "--auth=passwordless" }
            "3" { $loginArgs += @("--auth=local", "--mfa-mode=otp") }
            "4" { if ($supportsBrowserMfa) { $loginArgs += @("--auth=local", "--mfa-mode=browser") } else { $loginArgs += "--auth=local" } }
            default { $loginArgs += @("--auth=local", "--mfa-mode=auto") }
        }

        # Принудительный перевыпуск: иначе tsh вернёт старый ещё действующий ключ
        if ($supportsForce) {
            $loginArgs += "--force"
        } elseif ($session) {
            & $script:Tsh logout --proxy=$selectedCluster --user=$($session.Username) 2>$null | Out-Null
        }

        Stop-StuckTshProxies
        Write-Host "`nВход в $clusterHost (пользователь: $teleportUser, ключ на $(Format-Minutes $ttlMinutes))..." -ForegroundColor Yellow
        Write-Info "💡 Если окно Windows Hello не появилось поверх терминала — проверьте панель задач."
        & $script:Tsh @loginArgs

        if ($LASTEXITCODE -eq 0) { break }

        Write-Err "Ошибка авторизации (подробности — в ИНСТРУКЦИЯ.txt, раздел «Частые проблемы»)"
        do {
            $ans = Read-Host "Попробовать снова? (Enter/Y = Да, N = Выход, H = инструкция)"
            $isHelp = Test-HelpKey $ans
            if ($isHelp) { Show-Help }
        } while ($isHelp)
        if (-not (Test-Yes $ans)) { Exit-Script 1 }
    }

    # --- Проверка, на сколько сервер реально выдал ключ ---
    $newSession = Get-TshSession $clusterHost
    if ($newSession) {
        $actualMin = [int][Math]::Round($newSession.Remaining.TotalMinutes)
        Write-Ok "Ключ получен: $($newSession.Username), действует до $($newSession.ValidUntil.ToString('dd.MM HH:mm')) ($(Format-Minutes $actualMin))"
        if ($actualMin -lt ($ttlMinutes - 5)) {
            Write-Warn "Запрошено $(Format-Minutes $ttlMinutes), но сервер выдал только $(Format-Minutes $actualMin)."
            Write-Info "Максимальное время ключа ограничено на сервере (max_session_ttl в роли пользователя)."
            Write-Info "Чтобы получать ключ на дольше — попросите администратора Teleport увеличить max_session_ttl."
        }
    } else {
        Write-Ok "Вход выполнен"
    }
}

# ---------------------- Меню серверов ----------------------
$lastSshUser = ""
while ($true) {
    Write-Host "`n=== 🖥️ Доступные серверы ===" -ForegroundColor Cyan
    $cur = Get-TshSession $clusterHost
    if ($cur) {
        $remMin = [int][Math]::Floor($cur.Remaining.TotalMinutes)
        $untilStr = $cur.ValidUntil.ToString("dd.MM HH:mm")
        if ($remMin -le 0) {
            Write-Warn "Ключ истёк — запустите скрипт заново и выберите «Перевыпустить ключ»"
        } else {
            $userLine = " 🔑 Ключ активен: $($cur.Username)"
            $timeLine = " ⏳ Осталось: $(Format-Minutes $remMin) (до $untilStr)"
            $maxLen = [Math]::Max($userLine.Length, $timeLine.Length) + 2
            $border = "─" * $maxLen
            Write-Host "  ┌$border┐" -ForegroundColor DarkGray
            Write-Host "  │$($userLine.PadRight($maxLen))│" -ForegroundColor Cyan
            Write-Host "  │$($timeLine.PadRight($maxLen))│" -ForegroundColor DarkGray
            Write-Host "  └$border┘" -ForegroundColor DarkGray
        }
    }
    Write-Host ""
    Write-Host "  [0] 🔑 Выйти (оставить ключ активным для VS Code / Cursor / Codex)" -ForegroundColor Yellow
    Write-Host ""

    $nodeNames = @()
    $rawJson = (& $script:Tsh ls --format=json 2>$null) -join "`n"
    $parsed = $null
    try { $parsed = $rawJson | ConvertFrom-Json } catch { }

    $nodes = @()
    if ($parsed -is [System.Collections.IEnumerable] -and $parsed -isnot [string]) {
        foreach ($item in $parsed) { $nodes += $item }
    } elseif ($parsed) {
        $nodes += $parsed
    }

    if ($nodes.Count -gt 0) {
        for ($i = 0; $i -lt $nodes.Count; $i++) {
            $node = $nodes[$i]
            $hName = $node.spec.hostname
            if ([string]::IsNullOrWhiteSpace($hName)) { $hName = $node.metadata.name }
            $nodeNames += $hName

            $tags = @()
            if ($node.metadata.labels.env) { $tags += "env: " + $node.metadata.labels.env }
            if ($node.metadata.labels.type) { $tags += $node.metadata.labels.type }
            $tagStr = if ($tags.Count -gt 0) { " [" + ($tags -join " · ") + "]" } else { "" }

            $uptime = $node.spec.cmd_labels.uptime.result

            Write-Host "  [$($i + 1)] 🟢 $hName" -NoNewline -ForegroundColor Green
            if ($tagStr) { Write-Host $tagStr -ForegroundColor DarkCyan } else { Write-Host "" }
            if ($uptime) { Write-Host "      └─ Uptime: $uptime" -ForegroundColor DarkGray }
        }
    } else {
        $tshNodes = & $script:Tsh ls 2>$null | Select-Object -Skip 2 | Where-Object { $_.Trim() -ne "" }
        foreach ($line in @($tshNodes)) {
            $nodeName = ($line -split '\s+')[0]
            if ($nodeName) {
                $nodeNames += $nodeName
                Write-Host "  [$($nodeNames.Count)] 🟢 $nodeName" -ForegroundColor Green
            }
        }
    }

    Write-Host "  ─────────────────────────────────────────────────────────" -ForegroundColor DarkGray

    if ($nodeNames.Count -eq 0) {
        Write-Err "Нет доступных серверов (или ключ недействителен)."
        Exit-Script 1
    }

    $ans = Read-Host "`nВыберите номер сервера (Enter = 1, 0 = выход, H = инструкция)"
    if (Test-HelpKey $ans) { Show-Help; continue }
    if ([string]::IsNullOrWhiteSpace($ans)) { $ans = "1" }
    if ($ans.Trim() -eq "0") {
        Write-Ok "Ключ активен — можно работать в VS Code / Cursor / Codex. До встречи!"
        break
    }

    $n = 0
    if (-not [int]::TryParse($ans, [ref]$n) -or $n -lt 1 -or $n -gt $nodeNames.Count) {
        Write-Err "Неверный номер сервера"
        continue
    }
    $selectedNode = $nodeNames[$n - 1]

    # SSH-логин вводится вручную (в скрипте нет зашитых имён)
    if ($lastSshUser) {
        $sshUser = Read-Host "`nЛогин SSH (Enter = $lastSshUser)"
        if ([string]::IsNullOrWhiteSpace($sshUser)) { $sshUser = $lastSshUser }
    } else {
        do {
            $sshUser = Read-Host "`nЛогин SSH на сервере (например, root или ваш логин)"
            if ([string]::IsNullOrWhiteSpace($sshUser)) { Write-Err "Логин не может быть пустым" }
        } while ([string]::IsNullOrWhiteSpace($sshUser))
    }
    $lastSshUser = $sshUser.Trim()

    Write-Host "`n🚀 Подключение к $selectedNode под пользователем $lastSshUser..." -ForegroundColor Green
    & $script:Tsh ssh "$lastSshUser@$selectedNode"
    Write-Host "`n🔌 Сессия с $selectedNode завершена. Возврат в меню серверов..." -ForegroundColor DarkGray
}

Start-Sleep -Seconds 2

# SIG # Begin signature block
# MIIZ9AYJKoZIhvcNAQcCoIIZ5TCCGeECAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDTZVbhWdnZoMga
# hoqW66pMvTfiU3+S6NwayUmRjmZqfKCCClAwggSiMIICiqADAgECAhR0IShiXLNp
# 5sbLQLvKxXosNcAvfDANBgkqhkiG9w0BAQsFADBrMQswCQYDVQQGEwJVQTEWMBQG
# A1UECgwNUkVBTkUgTmV0d29yazEcMBoGA1UECwwTUkVBTkUgVHJ1c3QgTmV0d29y
# azEmMCQGA1UEAwwdUkVBTkUgRWNvc3lzdGVtIFRydXN0IFJvb3QgQ0EwHhcNMjYx
# MDI0MTE0OTE1WhcNMzExMDIzMTE1NDE1WjB0MQswCQYDVQQGEwJVQTEWMBQGA1UE
# CgwNUkVBTkUgTmV0d29yazElMCMGA1UECwwcUkVBTkUgQ29kZSBTaWduaW5nIEF1
# dGhvcml0eTEmMCQGA1UEAwwdUkVBTkUgT2ZmaWNpYWwgUmVsZWFzZSBTaWduZXIw
# ggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC8yenxQuDJaHepA/Vh2IQK
# 8c9H5/2xnevFMyWPZQUGvHzgs5tMSSXujgD/pLy5+8m2omTiRG9glcRZvrDJJ/28
# qr5TuBVwlagw4p6gdGaDM1GKR6c4nkn7FOLFbuHAc/2LTb7f0tDAH78hK6vBToRi
# FnnG6BiAp02MvhtfKw9fwlJOFyn9L62UcqeEhquHn0XPjx3HDgCJpifAAtfIZnZm
# 6bJTzof2/OzjDQ4Nbpfmdg6iCWkxvYB76zW3yVBbEBThH9KiS7xX1nlKLog+NnQH
# Mc1sf+4yKUAXE+TaceJqo872VtNv1yRR35Zi5S4FiI+BdQpKRVDcFlykMboJ/sAB
# AgMBAAGjNTAzMA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDAzAM
# BgNVHRMBAf8EAjAAMA0GCSqGSIb3DQEBCwUAA4ICAQDFh++dsEFHtQYCqf24gFOR
# lViP+uIsrGEbB/3Gi8lJI5qhH/dRJwfLbYiHkLeedaBXz7RvdLZCO2L6r5PY9lP4
# KNk8guEun7tNPvGTlWADQwyvkS4UxozQBixSVkFj6+tMpY3XH58nFJbqq0O/WvyQ
# DJfHuDqsdI0WlaH7hPX+iPn860DG55Gts9HmYS2XTcGXK/Q5OdqBKwrMG4bDcr+1
# xWz4/bU8AMPxo1E6WmxUBZ6/NQzBtbTaz0vy3INc5SQdzevL8MREHkqY1uBOb9i5
# r4iVRW9takJFUnxkw7GItKg4d2Zc5MFqXDsTXPH++/tPWcFvMhhNoscCiNxd05nx
# YbtfMK7OgG/DaBup3xqRBiHTKNS3gWRIsfo+8nELtXc7rLMynrNmATjVIRJPQOfn
# XsWK9EQKCl3pA9rx+m+V+PgcamgFD7my+cGGbH3zJpe60RNB2Y9wysVK+a5Ntybw
# oBwd8JBhRKO2Qg/dZYSnzY2wPpob8VH5wUX84AOv6DcqcEZyRloYb8ZK432oL+fh
# k7+0mzKEYMytl/Siji5CNNOdBNwUdtajUVd2khMAfTBeBfR5F0jqniMwk99N3eA1
# pPCJmz8sI7yPotEAPEAPt5Tw6yIQuoreZntG2Og8Sr9mNB39eZzqrncycIiPcQI1
# EXuv5xUpA6ceaapdn4FRwTCCBaYwggOOoAMCAQICFFRn8VLTHYxXFyCUXywW1a9H
# dEfEMA0GCSqGSIb3DQEBCwUAMGsxCzAJBgNVBAYTAlVBMRYwFAYDVQQKDA1SRUFO
# RSBOZXR3b3JrMRwwGgYDVQQLDBNSRUFORSBUcnVzdCBOZXR3b3JrMSYwJAYDVQQD
# DB1SRUFORSBFY29zeXN0ZW0gVHJ1c3QgUm9vdCBDQTAeFw0yNjEwMTcwODI5NTVa
# Fw0zNjEwMTQwODM0NTVaMGsxCzAJBgNVBAYTAlVBMRYwFAYDVQQKDA1SRUFORSBO
# ZXR3b3JrMRwwGgYDVQQLDBNSRUFORSBUcnVzdCBOZXR3b3JrMSYwJAYDVQQDDB1S
# RUFORSBFY29zeXN0ZW0gVHJ1c3QgUm9vdCBDQTCCAiIwDQYJKoZIhvcNAQEBBQAD
# ggIPADCCAgoCggIBAM/bhAzrB2wGPakPylox/ThfwQc0vY1Qg3QJxqe/yB2y7LLC
# VzXaEiMmrgtDyDqtS4qApMOW5GumNMDS/CvPQqGfKphN/jZX6XJuudkdacHOvXcd
# l95ie6gQCEH2UxYGlpANyc5AuLjb8FUHSewYMO4Nu28FENl8uh+l7838X1ZuIvyE
# y0Cyvi4NQ0FzYJq7dWO/1Txwiq2747cwLmikS+3iozU8xiSVd0Ob5KvWdbmd8vyL
# 1y3b/QhegpYYLl5V3XFIfJmoCiDO+oN2YgXH4vm0mSsVdHkm+r4Of+17aqBiznYn
# 0S7TujnI7n1zpkpJiw3C5teR9/qg/haiF7Vi+5Dl8Exp4TS+q7t1RKyOpF4ZF887
# uSkCJ3B7g6uey53sEiz8+VNznuF5PAe9+9jxdH9EPHuL1bFuaS8fxZqInod/mgdl
# UR6Iosb9QTKYgMpr8nYGCBSw4AMS86FXw05WIx4Vy6Av8Fwqj16QFvU0B1LHkLOX
# vAQU4vuYE0NaNKRTNbu5m0Fdbx5NQwmoo1eBy/c2ibPqDkc2pVWzw2hyeZQJtZ1K
# CZJAQy5K/l2n96kOK+mBpiPHDPvQLpyVwFS5Y9vIDDAQLFwGHckWiNzVC60EefFL
# QQ8hr97ufTrQZdDiwZ5qj9CSQuhINpMERiEwK/H2efcjw6jcstLcpFoSx6RvAgMB
# AAGjQjBAMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgGGMB0GA1UdDgQW
# BBQSAB7DLfubarbnEKhVNpZ/hoV+gjANBgkqhkiG9w0BAQsFAAOCAgEAGHvjGuwo
# j82n5vNvTtor3ZkYp5KNBcqR5N0mjgSzOWuNOvSoVbovvIru1YE754lyPXIVySD6
# ByJqEFg4EpEa/SdY9y5zAw7Cj8xRJ31qh7YORXvksqRF9UKTo2+WpApb0Q6QSKew
# GHHc1Em0Fy6sl9dvVefAlPUpJdH+Q6fkiwuRiIzjdqArsm1Djjd0cRpz1gN52DlI
# ZEBqnSeM+KYfC8hc4SRc9GdwdRq1COUs0lFuOXgYhi887u9XtCNs7f4qD5cZL+Pi
# mjHzdrpTdxL+YS9PQJwtMsJgtUk3A27d6tGVIFcZZGMefRPBq61DvdMIg/sd17lX
# jpjVc/DbkDR02j5KNHLzuJSpU2iHR1oWkG3Z1LDg15u0yAYlQABi3Is4WWOPrd7A
# PO1U1vl35a+T6n5jvLVNkt8gDm8cghxsFpbyZRUNNwYUQHiBGbPuyexCUE3lB4HC
# QhEFU3V/368hQ1mIjDJHdMcG+yOdC9VWQMZZp+OlGo0xJX3DOE72RBCPaZq+yw9J
# Q8yNrmBx93Cy4x71t1L/l2+oXc11VZC/XkdcEVTNats2y+P0qJAkm0b/sOJYnZ3b
# fs3fnNLAUE90CV0k5VgDxZQ6die4ROpf8p2zN3lPXm36tSCiiz91LwF7Kaz59TyN
# LfumAMw9cQvP0Oe6KSXYODpAghExRbd3qS0xgg76MIIO9gIBATCBgzBrMQswCQYD
# VQQGEwJVQTEWMBQGA1UECgwNUkVBTkUgTmV0d29yazEcMBoGA1UECwwTUkVBTkUg
# VHJ1c3QgTmV0d29yazEmMCQGA1UEAwwdUkVBTkUgRWNvc3lzdGVtIFRydXN0IFJv
# b3QgQ0ECFHQhKGJcs2nmxstAu8rFeiw1wC98MA0GCWCGSAFlAwQCAQUAoIIBHjAZ
# BgkqhkiG9w0BCQMxDAYKKwYBBAGCNwIBBDAcBgorBgEEAYI3AgELMQ4wDAYKKwYB
# BAGCNwIBFTAvBgkqhkiG9w0BCQQxIgQgFyqT5f/pw67Hk3XzNA+Q5Do32IDo33Da
# vvim2YSZIT8wgbEGCisGAQQBgjcCAQwxgaIwgZ+gXIBaAFIARQBBAE4ARQAgAFQA
# ZQBsAGUAcABvAHIAdAAgAFoAZQByAG8ALQBUAHIAdQBzAHQAIABBAHUAdABvACAA
# QwBvAG4AbgBlAGMAdAAgAHYAMQAuADgALgA1oT+APWh0dHBzOi8vdHJ1c3QucmVh
# bmUuY29tLnVhL3JlbGVhc2VzLmh0bWw/YXBwPXRlbGVwb3J0LWNvbm5lY3QwDQYJ
# KoZIhvcNAQEBBQAEggEArMXl/7YbEGoZB+zi42qUGUcpqM11zzyhLe3LRGDqNtXH
# THH2CO9xjLE0eMdfjQ8hAxv0u70vWpq7PA2LOWoN1hwmgKS+UEZ/IyYyCPDhZKB6
# S2+NSup340Lfh2o0/cVAk/u4iJp2FIJr3CbofbiGjb6dyrcuYVHtrfPsR/mcKqjb
# CDs3ZXSC2i31WgmkV2b4sJxbLybmmwAJwzlIRQj48Qp3/0TarNw6KJTAfxkuOIgE
# QAC9L4myDTnnfLWLJF/4csD2ks0yRWxhh3LNn/nOhfVA0j4pzEhmdokaCreHOR+u
# HW8HDkKPc3B5Ts+tCGt5A635u3/Nnk87/Ykt0l1gnKGCDCUwggwhBgorBgEEAYI3
# AwMBMYIMETCCDA0GCSqGSIb3DQEHAqCCC/4wggv6AgEDMQ8wDQYJYIZIAWUDBAIB
# BQAwcAYLKoZIhvcNAQkQAQSgYQRfMF0CAQEGCisGAQQBg9RfAQEwMTANBglghkgB
# ZQMEAgEFAAQg8u49/WZgFwhNPljJevYYoKThr2zvM4QujgWbvyqFQ/ECCChp8yPA
# 7c5xGA8yMDI2MTIzMTEwNTk0NlqgggnSMIIEJDCCAgygAwIBAgIUes+uc3COFWfb
# gKZmE/yeVVrG9pAwDQYJKoZIhvcNAQELBQAwazELMAkGA1UEBhMCVUExFjAUBgNV
# BAoMDVJFQU5FIE5ldHdvcmsxHDAaBgNVBAsME1JFQU5FIFRydXN0IE5ldHdvcmsx
# JjAkBgNVBAMMHVJFQU5FIEVjb3N5c3RlbSBUcnVzdCBSb290IENBMB4XDTI2MTIw
# NjE5MTQxOFoXDTMxMTIwNTE5MTkxOFowfjELMAkGA1UEBhMCVUExHDAaBgNVBAoM
# E1JFQU5FIFRydXN0IE5ldHdvcmsxKTAnBgNVBAsMIFJGQyAzMTYxIFRpbWUtU3Rh
# bXBpbmcgQXV0aG9yaXR5MSYwJAYDVQQDDB1SRUFORSBFY29zeXN0ZW0gUXVhbGlm
# aWVkIFRTQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABDZg0GbYJcjDpI6lPttN
# 4vVc1ZEKotAGxD/EPPRS0y7HlwDym25tJaIaKp97W8Qzq+IzzU5BiwU8GYfnbyk4
# pX6jeDB2MAwGA1UdEwEB/wQCMAAwDgYDVR0PAQH/BAQDAgbAMBYGA1UdJQEB/wQM
# MAoGCCsGAQUFBwMIMB0GA1UdDgQWBBT+gpL6QiC2sNcgBK6OakFd2WmXAzAfBgNV
# HSMEGDAWgBQSAB7DLfubarbnEKhVNpZ/hoV+gjANBgkqhkiG9w0BAQsFAAOCAgEA
# BMDrF2iV3pt2M04+04fJQWmfRaZsH3JgICkd2LP2zF/cR/kDlfZ7DB7Qjd6iSgqs
# PqLG/AlxmFgRmyCNT0EZtbSlFivadT2t6XzUXx1sCR3X0ku9QfDhYFp1uQq1aTS9
# UZ832RmfVh+epC1Xsy0N5OJZnVpMCz4tJzOei1jyGM+vZv374RxGn6Yt+T4Gp0iW
# jpSZioIAXvalSImEkQT11ITX3A9Kha+uZAMnmMsw1WvMbutHWTWvfLNq6yWdpoHM
# f+w1wvEfCT32d/Fm/GodZ/3AxtvE3RHqF/DyCf3odIRQZ8Y3TJjjK5kI3jO7j292
# jiLjyviY1fmPGdG0junkv+iBHSwEjpeZFpklMdPUolW7zAfA2X67vaMAUYTnrkTG
# fjOYUpCfwy0lAMQfu9vQe/5MOoavAg2TY/Nojb5qQwMixEYtYTKCeE4cDRkokhfG
# +4eSwYRMS+EZnX95Xq+yCjk2yRu+e16b0CYxV1eOowtyDIMvAqPFaamSi+JL5fDl
# 2cXtsIkXSOm9kHjGJuE67U/5HMgaPzWDdPIpEZEycZ7sbJUKOlmHjli/hmuvFjuX
# lpY0ISe92W2Xd5DV49Ys/Xmd72325A1p6HnAKCUAtlS5FNRBzACW4/H8uaUmmcPc
# 0WEzx4h8nDLPfLvFyGCF5Q0ZD6r9gU153GgARd6zgrkwggWmMIIDjqADAgECAhRU
# Z/FS0x2MVxcglF8sFtWvR3RHxDANBgkqhkiG9w0BAQsFADBrMQswCQYDVQQGEwJV
# QTEWMBQGA1UECgwNUkVBTkUgTmV0d29yazEcMBoGA1UECwwTUkVBTkUgVHJ1c3Qg
# TmV0d29yazEmMCQGA1UEAwwdUkVBTkUgRWNvc3lzdGVtIFRydXN0IFJvb3QgQ0Ew
# HhcNMjYxMDE3MDgyOTU1WhcNMzYxMDE0MDgzNDU1WjBrMQswCQYDVQQGEwJVQTEW
# MBQGA1UECgwNUkVBTkUgTmV0d29yazEcMBoGA1UECwwTUkVBTkUgVHJ1c3QgTmV0
# d29yazEmMCQGA1UEAwwdUkVBTkUgRWNvc3lzdGVtIFRydXN0IFJvb3QgQ0EwggIi
# MA0GCSqGSIb3DQEBAQUAA4ICDwAwggIKAoICAQDP24QM6wdsBj2pD8paMf04X8EH
# NL2NUIN0Ccanv8gdsuyywlc12hIjJq4LQ8g6rUuKgKTDluRrpjTA0vwrz0KhnyqY
# Tf42V+lybrnZHWnBzr13HZfeYnuoEAhB9lMWBpaQDcnOQLi42/BVB0nsGDDuDbtv
# BRDZfLofpe/N/F9WbiL8hMtAsr4uDUNBc2Cau3Vjv9U8cIqtu+O3MC5opEvt4qM1
# PMYklXdDm+Sr1nW5nfL8i9ct2/0IXoKWGC5eVd1xSHyZqAogzvqDdmIFx+L5tJkr
# FXR5Jvq+Dn/te2qgYs52J9Eu07o5yO59c6ZKSYsNwubXkff6oP4Wohe1YvuQ5fBM
# aeE0vqu7dUSsjqReGRfPO7kpAidwe4Ornsud7BIs/PlTc57heTwHvfvY8XR/RDx7
# i9WxbmkvH8WaiJ6Hf5oHZVEeiKLG/UEymIDKa/J2BggUsOADEvOhV8NOViMeFcug
# L/BcKo9ekBb1NAdSx5Czl7wEFOL7mBNDWjSkUzW7uZtBXW8eTUMJqKNXgcv3Nomz
# 6g5HNqVVs8NocnmUCbWdSgmSQEMuSv5dp/epDivpgaYjxwz70C6clcBUuWPbyAww
# ECxcBh3JFojc1QutBHnxS0EPIa/e7n060GXQ4sGeao/QkkLoSDaTBEYhMCvx9nn3
# I8Oo3LLS3KRaEsekbwIDAQABo0IwQDAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB
# /wQEAwIBhjAdBgNVHQ4EFgQUEgAewy37m2q25xCoVTaWf4aFfoIwDQYJKoZIhvcN
# AQELBQADggIBABh74xrsKI/Np+bzb07aK92ZGKeSjQXKkeTdJo4EszlrjTr0qFW6
# L7yK7tWBO+eJcj1yFckg+gciahBYOBKRGv0nWPcucwMOwo/MUSd9aoe2DkV75LKk
# RfVCk6NvlqQKW9EOkEinsBhx3NRJtBcurJfXb1XnwJT1KSXR/kOn5IsLkYiM43ag
# K7JtQ443dHEac9YDedg5SGRAap0njPimHwvIXOEkXPRncHUatQjlLNJRbjl4GIYv
# PO7vV7QjbO3+Kg+XGS/j4pox83a6U3cS/mEvT0CcLTLCYLVJNwNu3erRlSBXGWRj
# Hn0TwautQ73TCIP7Hde5V46Y1XPw25A0dNo+SjRy87iUqVNoh0daFpBt2dSw4Neb
# tMgGJUAAYtyLOFljj63ewDztVNb5d+Wvk+p+Y7y1TZLfIA5vHIIcbBaW8mUVDTcG
# FEB4gRmz7snsQlBN5QeBwkIRBVN1f9+vIUNZiIwyR3THBvsjnQvVVkDGWafjpRqN
# MSV9wzhO9kQQj2mavssPSUPMja5gcfdwsuMe9bdS/5dvqF3NdVWQv15HXBFUzWrb
# Nsvj9KiQJJtG/7DiWJ2d237N35zSwFBPdAldJOVYA8WUOnYnuETqX/Kdszd5T15t
# +rUgoos/dS8Beyms+fU8jS37pgDMPXELz9Dnuikl2Dg6QIIRMUW3d6ktMYIBmjCC
# AZYCAQEwgYMwazELMAkGA1UEBhMCVUExFjAUBgNVBAoMDVJFQU5FIE5ldHdvcmsx
# HDAaBgNVBAsME1JFQU5FIFRydXN0IE5ldHdvcmsxJjAkBgNVBAMMHVJFQU5FIEVj
# b3N5c3RlbSBUcnVzdCBSb290IENBAhR6z65zcI4VZ9uApmYT/J5VWsb2kDANBglg
# hkgBZQMEAgEFAKCBpjAaBgkqhkiG9w0BCQMxDQYLKoZIhvcNAQkQAQQwHgYJKoZI
# hvcNAQkFMREYDzIwMjYxMjMxMTA1OTQ2WjAvBgkqhkiG9w0BCQQxIgQgvm0XUhLt
# yssXx+b5ZuFqzY3hxBfxag2OvfYHpHFkt2AwNwYLKoZIhvcNAQkQAi8xKDAmMCQw
# IgQgno6sI8ROueoDnOhep+fvfH/qnTWciQgdAjb3F6bs7WcwCgYIKoZIzj0EAwIE
# RzBFAiAvAEIikq30jGWnpvrCH18IGKjKS1VHHCbq85GBkbOhCQIhANLApwLhWc55
# QKsTA2xbkh0mz9bs8eXbMuEmWM2GhthW
# SIG # End signature block
