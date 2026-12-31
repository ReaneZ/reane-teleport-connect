# REANE Teleport Zero-Trust Auto Connect `v1.8.5`

[![REANE Trust](https://img.shields.io/badge/REANE_Trust-Authenticode_Verified-10b981?style=for-the-badge)](https://trust.reane.com.ua/releases.html?app=teleport-connect)
[![ClamAV](https://img.shields.io/badge/ClamAV_Enterprise-CLEAN-34d399?style=for-the-badge)](https://trust.reane.com.ua/releases.html?app=teleport-connect)
[![VirusTotal](https://img.shields.io/badge/VirusTotal-0%2F72-brightgreen?style=for-the-badge)](https://www.virustotal.com/gui/file/eab6287a4cea53b92a9781075f623c83e19b72e1f6fb39cceb6f1462c7cdfcf7)
[![License: MIT](https://img.shields.io/badge/License-MIT-38bdf8?style=for-the-badge)](./LICENSE)

REANE Teleport Zero-Trust Auto Connect v1.8.5 — полноценный интерактивный помощник подключения к кластерам Teleport (tsh) на Windows 10/11 без прав администратора. Автоматически проверяет, устанавливает и обновляет официальный клиент tsh с проверкой контрольной суммы, поддерживает Passwordless / Windows Hello / YubiKey / TOTP вход, контролирует срок жизни сертификата (TTL), и предоставляет удобное меню серверов с возвратом после выхода из SSH.

---

## ⬇️ Скачать готовый комплект (Работает на любом ПК)

| Канал загрузки | Ссылка | Назначение |
|---|---|---|
| **REANE Trust CDN (Основной)** | [⬇️ REANE-Teleport-Connect-v1.8.5-Windows.zip](https://trust.reane.com.ua/api/verification/ecosystem/software/download/VRF-SW-CB246D?format=zip) | Официальный портал с живым отчётом подписи и AV |
| **GitHub Releases (Резервное зеркало)** | [🐙 Releases v1.8.5](https://github.com/ReaneZ/reane-teleport-connect/releases/tag/v1.8.5) | Резервный канал загрузки подписанного ZIP и `SHA256SUMS.txt` |
| **Страница релиза и аудита** | [🛡️ trust.reane.com.ua/releases.html?app=teleport-connect](https://trust.reane.com.ua/releases.html?app=teleport-connect) | Полный паспорт, сертификат Authenticode, ClamAV & VirusTotal |

> **Почему комплект `.ZIP` запускается на любом Windows 10/11 без ошибок?**
> Внутри архива лежат подписанные файлы и умный `.cmd`-лаунчер, который автоматически снимает метку интернета Windows (`Unblock-File`) и запускает PowerShell с `-ExecutionPolicy Bypass` — без ручных настроек системы.

---

## ✨ Возможности

- Встроенная проверка цифровой подписи, авто-предложение установки REANE Root CA и блокировка при модификации файла (SHA-256 Anti-Tamper)
- Автоматическая установка и обновление tsh в %LOCALAPPDATA%\Programs\Teleport без прав администратора
- 4 способа входа: Пароль + Windows Hello/YubiKey, Passwordless Passkey, TOTP и браузер SSO
- Умный контроль срока действия ключа (TTL) и авто-напоминание за 60 минут до истечения
- Режим [0] «Только получить ключ» для удобной работы из VS Code / Cursor / терминала
- Единый исправленный комплект: start-teleport.bat + подписанный teleport-connect.ps1 + REANE-Root-CA.cer + инструкция

## 🚀 Быстрый запуск

**Системные требования:** Windows 10 (1803+) или Windows 11, учётная запись Teleport. Права администратора не требуются.

1. Скачайте REANE-Teleport-Connect-v1.8.5-Windows.zip и распакуйте все файлы в одну папку.
2. Запустите двойным кликом start-teleport.bat (лаунчер сам снимет блокировку Windows, проверит Root CA и откроет Windows Terminal / PowerShell).
3. Введите логин Teleport, выберите TTL ключа и подтвердите вход через Windows Hello / Passkey.

### Запуск одной командой
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://trust.reane.com.ua/api/verification/ecosystem/software/download/VRF-SW-CB246D?format=zip -OutFile Teleport-Connect.zip; Expand-Archive Teleport-Connect.zip -DestinationPath .\REANE-Teleport-Connect -Force; Start-Process .\REANE-Teleport-Connect\start-teleport.bat"
```

---

## 🛡️ Безопасность, подпись и защита от модификации (Anti-Tamper)

- **Обязательная проверка при запуске (`REANE Trust Integrity Guard`):** перед запуском проверяется криптографическая подпись (`Authenticode` / `PKCS#7`), наличие корневого сертификата **REANE Ecosystem Trust Root CA** на ПК (если не установлен — лаунчер предлагает установить его в 1 клик) и точное совпадение `SHA-256` с официальным реестром REANE Trust.
- **Защита от модификации:** если исходный код был изменён пользователем (Open-Source MIT) или повреждён/подменён, хеш и подпись больше не совпадают — лаунчер **блокирует запуск (`Exit 99`)** с понятным предупреждением и ссылкой на официальный оригинал.
- **Цифровая подпись:** `Microsoft Windows Authenticode SIP V1 + RFC 3161 TSA (REANE Code Signing CA)`
- **Издатель:** `REANE Official Release Signer` (Root CA SHA-1: `11E7E4087D771BE3FF4582C8E8045680A966ABDB`)
- **ClamAV Enterprise Daemon (3.6M+ сигнатур):** `CLEAN` (основной файл и ZIP-архив)
- **VirusTotal v3:** [0/72 — открыть живой отчёт ↗](https://www.virustotal.com/gui/file/eab6287a4cea53b92a9781075f623c83e19b72e1f6fb39cceb6f1462c7cdfcf7)
- **ZIP SHA-256:** `8357e49079fda0ee1fc4153f4ecf502a2e997cef3e8fb7df4e7e4b1e83c36f3f`

### Состав комплекта (`REANE-Teleport-Connect-v1.8.5-Windows.zip`)

| Файл | Назначение | Размер | Статус | SHA-256 (префикс) |
|---|---|---:|---|---|
| `teleport-connect.ps1` | Подписанный скрипт Teleport Auto Connect со встроенной самопроверкой подписи и хеша | `48001` B | `Signed` | `eab6287a4cea53b9…` |
| `start-teleport.bat` | Защищённый лаунчер: проверяет подпись, Root CA и SHA-256 перед запуском Windows Terminal | `7080` B | `Signed` | `cf618047240cbd00…` |
| `REANE-Verify-Integrity.ps1` | Подписанный модуль криптографической проверки подписи, Root CA и защиты от модификации | `21211` B | `Signed` | `2b6c37c758da879b…` |
| `Install-REANE-RootCA.cmd` | Установка корневого сертификата REANE Root CA в 1 клик | `6478` B | `Signed` | `0ba383aade72028c…` |
| `REANE-Root-CA.cer` | Корневой сертификат REANE Ecosystem Trust Root CA | `2021` B | `Verified` | `75ec24fae324f957…` |
| `ИНСТРУКЦИЯ.txt` | Полная русская инструкция по входу и работе | `11517` B | `Verified` | `3accdf6a7d1ca2bd…` |
| `LICENSE` | Свободная открытая лицензия MIT | `1099` B | `Verified` | `e8ba080ac2d7da92…` |
| `SHA256SUMS.txt` | Контрольные суммы SHA-256 всех файлов комплекта | `605` B | `Verified` | `5d5c7dc07fc28ecf…` |

---

## 🔒 Приватность и прозрачная телеметрия (Zero-PII)

- Исходный код полностью открыт под лицензией **MIT**.
- Умный лаунчер выполняет один неблокирующий анонимный запрос счётчика запусков (`artifact_id`, `version`, `platform`) на `trust.reane.com.ua` (таймаут 2 сек) для статистики и проверки обновлений — **без имён ПК, логинов, файлов и сырых IP**.
- Чтобы полностью отключить учёт запусков, задайте переменную окружения:
  ```cmd
  set REANE_NO_TELEMETRY=1
  ```

## 📄 Лицензия

Распространяется свободно по лицензии [MIT License](./LICENSE) © 2026 REANE Network.
