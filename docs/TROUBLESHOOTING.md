# Troubleshooting

## UUID-ошибки 1С

### `9db1fa37-b455-4f3f-b8dd-7de0ea7d6da3`

Универсальный код «файл не найден». Два сценария:

**A. TLS-сбой** — отсутствуют хеш-симлинки CA в `/etc/ssl/certs`.
Стек: `CryptoImpl.cpp(1564/1825)` + `CryptoGeneralHelpers.cpp(207)`.

Решение: `sudo update-ca-certificates --fresh`. Агент делает это в этапе 1.

**B. analytics в vrd-публикациях Apache** — баг 1С 8.3.27.2130 (нужно проверить, исправлен ли в 8.5).
Стек: `DataSeparationService.cpp(4974)`.

Решение:
```bash
sudo sed -i 's|<analytics enable="true"|<analytics enable="false"|' /var/www/1c/*/default.vrd
sudo systemctl reload apache2
```

### `e5505925-06eb-4692-9975-b35ef1ada5eb`

Стек: `CryptoCAdESMessage.cpp(1072)`. OID `1.2.840.113549.1.9.16.2.23` = `id-aa-ets-CertificateRefs`.

Причина: не установлен `cprocsp-pki-cades-64`.

Решение: агент ставит его в этапе 2. Если по какой-то причине пропустил:
```bash
cd /tmp/cprocsp_install/linux-amd64_deb
sudo dpkg -i cprocsp-pki-cades-64_*.deb
sudo systemctl restart srv1cv8-*@default.service
```

### `580392e6-ba49-4280-ac67-fcd6f2180121`

Подсистема виртуальных ресурсов ИБ. Обычно — побочный эффект 9db1fa37 или e5505925.

## Ошибки CryptoPro

### `0x80090016` — Набор ключей не существует

Имя каталога ≠ имени контейнера. Реальное имя — из `csptest -keyset -enum_containers -fqcn`.

### `0x8010002c` — Требуемый сертификат не существует

В контейнере только закрытый ключ, открытый сертификат отсутствует. Нужен `.cer` от владельца.

### `invalid option -- 'change'` в csptest

Синтаксис из Windows. В Linux `-change` — это параметр режима `-passwd`, не `-keyset`:
```bash
sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest -passwd \
    -container '\\.\HDIMAGE\<UUID> копия' \
    -change '<новый_пароль>'
```

## Проблемы с пользователем

### Сертификаты не появляются в 1С

- Проверь, под каким пользователем работает 1С: `ps -ef | grep ragent`
- Сертификаты должны лежать в `/var/opt/cprocsp/keys/<этот_пользователь>/`
- После любых изменений — рестарт службы 1С

### «Ссылка на ключ : Нет» при `certmgr -list`

Сертификат установился, но не нашёл свой контейнер. В контейнерах нет соответствующего закрытого ключа.

Решение: получить от владельца либо `.pfx` с паролем, либо контейнер отдельно.

## Логи и диагностика

### Где смотреть логи агента

```
/var/log/cryptopro-1c-deploy/<deploy-id>/
├── run.log       # основной журнал
├── errors.log    # только ошибки
└── summary.txt   # итоговый отчёт
```

### Где смотреть логи 1С

```bash
# ТЖ 1С за текущий час
HOUR=$(date +%y%m%d%H)
sudo grep -rh "<UUID-ошибки>" /var/log/1c/tl/rphost_*/${HOUR}.log 2>/dev/null
```

### Базовая диагностика CryptoPro

```bash
/opt/cprocsp/bin/amd64/csptest -enum -info | head -20         # 11 алгоритмов
/opt/cprocsp/sbin/amd64/cpconfig -license -view               # лицензия
sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest \
    -keyset -enum_containers -fqcn -verifycontext             # контейнеры
sudo -u usr1cv8 /opt/cprocsp/bin/amd64/certmgr -list -store uMy | \
    grep -E "Субъект|Контейнер|Ссылка на ключ|Истекает"       # сертификаты
```
