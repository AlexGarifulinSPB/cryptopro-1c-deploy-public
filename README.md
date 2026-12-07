# cryptopro-1c-deploy

Bash-агент для одноактного развёртывания **CryptoPro CSP + 1С** на Linux-серверах.

[![Tests](https://img.shields.io/badge/tests-123%2F123_passing-brightgreen)]()
[![ShellCheck](https://img.shields.io/badge/shellcheck-clean-brightgreen)]()
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Bash](https://img.shields.io/badge/bash-5.0%2B-blue)]()

---

## Зачем

Развёртывание серверной ЭЦП на Linux-сервере 1С — рутина из 50+ ручных шагов: установка пакетов, обновление CA, импорт ключей, активация лицензии, настройка прав, тестирование. Этот агент сводит всё к **одной команде**.

```bash
sudo bash install.sh --apply \
    --distrib /path/to/linux-amd64_deb.tgz \
    --keys-dir /path/to/keys \
    --certs-dir /path/to/certs \
    --license XXXXX-XXXXX-XXXXX-XXXXX-XXXXX \
    --user usr1cv8
```

Время полного развёртывания: **~2 секунды** вместо ~12 часов ручной работы.

---

## Что делает агент (9 этапов)

| Этап | Действие |
|------|----------|
| 1 | Системные зависимости (apt) и обновление CA-сертификатов (критично для 1С!) |
| 2 | Установка пакетов CryptoPro CSP, включая `cprocsp-pki-cades-64` |
| 3 | Активация лицензии и проверка срока действия |
| 5 | Импорт ключевых контейнеров с правильными правами (700/600) |
| 6 | Импорт сертификатов в `uMy` с автопривязкой к контейнерам |
| 7 | **Detect-and-instruct** для паролей контейнеров (см. ниже) |
| 8 | Финальные тесты: ГОСТ-алгоритмы, видимость контейнеров, certmgr |
| 9 | Перезапуск службы 1С (с подтверждением в рабочее время) |
| 📊 | Финальный отчёт в `/var/log/cryptopro-1c-deploy/<deploy-id>/summary.txt` |

---

## Принципы

- **Идемпотентность.** Повторный запуск не ломает систему. Каждое действие проверяется перед выполнением.
- **Безопасность.** Перед изменениями — бэкап в `/root/cryptopro_backups/<deploy-id>/`. `set -euo pipefail` обязательно.
- **Два режима:** `--apply` (выполнить) и `--dry-run` (только показать что будет сделано).
- **Логирование.** Структурированно в `/var/log/cryptopro-1c-deploy/<deploy-id>/`.
- **Откат.** Полный бэкап для возможности `--rollback <date>` (планируется в v0.2).
- **Модульность.** `install.sh` + `lib/{logger,backup,detectors,prereq,cryptopro-install,license,keys-import,certs-import,passwords,tests,report,secrets}.sh`.
- **Никаких секретов в логах.** Серийники лицензий, пароли контейнеров, чувствительные данные — никогда не попадают в `run.log` или `summary.txt`.

---

## Целевые платформы

- **v0.1 (текущая):** Ubuntu 22.04+ / Debian 11+ (deb-пакеты)
- **v0.2 (планируется):** RHEL 8+ / AlmaLinux / Astra Linux (rpm-пакеты)
- **CryptoPro:** CSP 5.0 R3 + расширение `cprocsp-pki-cades-64`
- **1С:** Платформа 8.3.x в режиме клиент-сервер

---

## Что НЕ автоматизируется (ручные шаги)

| Шаг | Почему |
|-----|--------|
| Скачивание дистрибутива CryptoPro | Требует регистрации на cryptopro.ru, лицензия СКЗИ запрещает редистрибуцию |
| Получение `.cer` и `.pfx` файлов | Индивидуальны для каждого клиента, выдаются УЦ |
| Получение лицензионного ключа | Покупается на cryptopro.ru |
| **Установка паролей контейнеров** | `csptest -passwd` в CryptoPro 5.0 R3 не работает non-interactively (см. [docs/CSPTEST-PASSWD-LIMITATION.md]) — агент детектит состояние и генерирует точную инструкцию для админа |
| Настройка ЭДО в Конфигураторе 1С | Требует Конфигуратор и mapping «контейнер → организация» |

---

## Quick start

См. [docs/PREREQUISITES.md](docs/PREREQUISITES.md) для полной инструкции по подготовке артефактов.

### 1. На dev-машине: подготовить артефакты

- Скачать `linux-amd64_deb.tgz` с cryptopro.ru
- Получить контейнеры (`name.key`, `header.key`, `primary.key` × 6 файлов на каждый)
- Получить `.cer` файлы сертификатов
- (Опционально) Создать `passwords.json` (см. [templates/passwords.json.example](templates/passwords.json.example))

### 2. Скопировать на сервер

```bash
scp linux-amd64_deb.tgz admin@<your-server-ip>:/home/admin/cryptopro-deploy/
scp -r keys/ admin@<your-server-ip>:/home/admin/cryptopro-deploy/
scp -r certs/ admin@<your-server-ip>:/home/admin/cryptopro-deploy/
```

### 3. На сервере: клонировать и запустить

```bash
ssh admin@<your-server-ip>
sudo su
git clone https://github.com/AlexGarifulinSPB/cryptopro-1c-deploy.git
cd cryptopro-1c-deploy
```

**Сначала dry-run** (ничего не меняет, только показывает план):

```bash
sudo bash install.sh --dry-run \
    --distrib /home/admin/cryptopro-deploy/linux-amd64_deb.tgz \
    --keys-dir /home/admin/cryptopro-deploy/keys \
    --certs-dir /home/admin/cryptopro-deploy/certs \
    --license <YOUR-LICENSE-KEY> \
    --user usr1cv8
```

**Потом apply** (применяет изменения):

```bash
sudo bash install.sh --apply \
    --distrib /home/admin/cryptopro-deploy/linux-amd64_deb.tgz \
    --keys-dir /home/admin/cryptopro-deploy/keys \
    --certs-dir /home/admin/cryptopro-deploy/certs \
    --license <YOUR-LICENSE-KEY> \
    --user usr1cv8
```

### 4. Просмотреть отчёт

```bash
ls -t /var/log/cryptopro-1c-deploy/ | head -1 | xargs -I{} cat /var/log/cryptopro-1c-deploy/{}/summary.txt
```

---

## Архитектура

```
install.sh                      # Точка входа: парсинг аргументов, оркестрация этапов
├── lib/
│   ├── logger.sh               # Структурированное логирование (run.log + errors.log + summary.txt)
│   ├── detectors.sh            # Определение OS, версии 1С, пользователя 1С
│   ├── backup.sh               # Бэкап файлов и команд с manifest.jsonl
│   ├── secrets.sh              # Обработка passwords.json: валидация, временные файлы chmod 600
│   ├── prereq.sh               # Этап 1: apt-deps + update-ca-certificates --fresh
│   ├── cryptopro-install.sh    # Этап 2: распаковка и установка .deb пакетов
│   ├── license.sh              # Этап 3: активация и проверка лицензии CryptoPro
│   ├── keys-import.sh          # Этап 5: копирование контейнеров + chown/chmod
│   ├── certs-import.sh         # Этап 6: certmgr -inst + автопривязка
│   ├── passwords.sh            # Этап 7: detect-and-instruct (см. ниже)
│   ├── tests.sh                # Этап 8: финальная верификация
│   └── report.sh               # Этап 9 (после рестарта): summary.txt
├── tests/
│   └── unit/                   # bats-тесты (123 теста)
├── docs/
│   ├── PREREQUISITES.md        # Подготовка артефактов
│   ├── ARCHITECTURE.md         # Дизайн агента
│   └── CSPTEST-PASSWD-LIMITATION.md   # Технический долг по паролям
└── templates/
    └── passwords.json.example  # Пример формата passwords.json
```

---

## Detect-and-instruct для паролей (этап 7)

В CryptoPro 5.0 R3 команда `csptest -passwd -change <PIN>` **зависает** в non-interactive режиме (с CPU 99.9% или в sleep), игнорирует SIGTERM, требует SIGKILL. Это создаёт реальный риск повреждения контейнера.

Поэтому агент:

1. **НЕ вызывает** `csptest -passwd -change` (никогда)
2. Использует только read-only `csptest -passwd -pininfo` (~10 мс на контейнер)
3. **Классифицирует** каждый контейнер: `БЕЗ ПАРОЛЯ` / `ПАРОЛЬ УСТАНОВЛЕН` / `НЕ ОПРЕДЕЛЕНО`
4. **Генерирует** в `summary.txt` точные команды для ручного выполнения админом в живом TTY

Подробности — [docs/CSPTEST-PASSWD-LIMITATION.md](docs/CSPTEST-PASSWD-LIMITATION.md).

Если вы знаете рабочий способ автоматизации `-change` (через `csptestf`, `cprocsp-pki`, или иной инструмент) — пожалуйста, [откройте issue](../../issues) или PR!

---

## Безопасность

- Серийные номера лицензий **никогда** не записываются в логи
- Пароли контейнеров из `passwords.json` **никогда** не попадают в `run.log` или `summary.txt`
- `passwords.json` обязан быть `chmod 600` (агент проверяет)
- Перед любыми изменениями — бэкап в `/root/cryptopro_backups/<deploy-id>/` с `manifest.jsonl` и SHA-256
- Дистрибутив CryptoPro **не входит** в этот репозиторий (нарушение лицензии СКЗИ)

См. [SECURITY.md](SECURITY.md) для процедуры репорта уязвимостей.

---

## Roadmap

**v0.2 (планируется):**
- Поддержка RHEL 8+ / AlmaLinux / Astra Linux (rpm-пакеты)
- Команда `--rollback <date>` для возврата к состоянию до запуска
- Integration tests в Docker
- ONBOARDING.md для новых админов

**v0.3+ (исследование):**
- Альтернативы `csptest -passwd` для автоматизации смены паролей
- Интеграция с 1С Конфигуратором через API
- HSM поддержка

---

## Contributing

Pull requests welcome! См. [CONTRIBUTING.md](CONTRIBUTING.md).

Особенно интересны PR от тех, у кого:
- Опыт с RHEL/Astra Linux + CryptoPro
- Найден способ автоматизации `csptest -passwd -change`
- Опыт интеграции с 1С Конфигуратором через API

---

## Авторы

- [@AlexGarifulinSPB](https://github.com/AlexGarifulinSPB) — оригинальный автор и мейнтейнер

При участии Claude (Anthropic) в качестве AI-pair-programmer.

---

## Лицензия

[MIT](LICENSE). CryptoPro CSP и 1С:Предприятие — отдельные коммерческие продукты со своими лицензиями.
