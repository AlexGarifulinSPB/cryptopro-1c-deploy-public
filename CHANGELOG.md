# Changelog

Формат: [Keep a Changelog](https://keepachangelog.com/ru/1.0.0/), версионирование по [SemVer](https://semver.org/lang/ru/).

## [Unreleased]

### Planned для v0.2

- Поддержка RHEL 8+ / AlmaLinux / Astra Linux (rpm-пакеты)
- Команда `--rollback <date>` для возврата к состоянию до запуска
- Integration tests в Docker
- ONBOARDING.md для новых админов
- Исследование альтернатив `csptest -passwd -change`

## [0.1.0] - 2026-04-30

### Added

- 9-этапный bash-агент одноактного развёртывания CryptoPro CSP + 1С на Linux
- Поддержка Ubuntu 22.04+ / Debian 11+
- 12 модулей: logger, detectors, backup, secrets, prereq, cryptopro-install, license, keys-import, certs-import, passwords, tests, report
- Идемпотентность: повторный запуск не ломает систему
- Два режима: `--apply` (выполнить) и `--dry-run` (показать план)
- Структурированное логирование в `/var/log/cryptopro-1c-deploy/<deploy-id>/`
- Бэкап с `manifest.jsonl` + SHA-256 в `/root/cryptopro_backups/<deploy-id>/`
- Стадия 7 в `detect-and-instruct` режиме (см. CSPTEST-PASSWD-LIMITATION.md)
- 123 unit-теста (bats), shellcheck rc=0
- Финальный отчёт `summary.txt` с UTF-8-aware выравниванием

### Security

- Серийные номера лицензий никогда не логируются (ADR-001)
- Пароли контейнеров никогда не попадают в `run.log` или `summary.txt`
- Валидация `chmod 600` для `passwords.json`
- Дистрибутив CryptoPro не входит в репозиторий

### Documentation

- README.md с quick start
- docs/PREREQUISITES.md — подготовка артефактов
- docs/ARCHITECTURE.md — дизайн агента
- docs/CSPTEST-PASSWD-LIMITATION.md — технический долг по паролям
- CONTRIBUTING.md, SECURITY.md, CODE_OF_CONDUCT.md

### Known Issues

- Stage 7 не автоматизирует установку паролей — `csptest -passwd -change` зависает в non-interactive режиме. Агент детектит состояние и генерирует точную инструкцию для админа в `summary.txt`.
- Косметика: двойной заголовок «Этап 7» в выводе summary.

[Unreleased]: https://github.com/AlexGarifulinSPB/cryptopro-1c-deploy/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/AlexGarifulinSPB/cryptopro-1c-deploy/releases/tag/v0.1.0
