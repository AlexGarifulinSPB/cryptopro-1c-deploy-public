# Подготовка артефактов перед запуском агента

Прежде чем запускать `install.sh`, нужно подготовить 4 артефакта:

1. **Дистрибутив CryptoPro CSP** (`linux-amd64_deb.tgz`)
2. **Ключевые контейнеры** (директории с `.key` файлами)
3. **Сертификаты** (`.cer` файлы)
4. **passwords.json** (опционально)

Этот документ — пошаговая инструкция как их получить и разместить.

## Условные обозначения

- `<admin>` — твой пользователь на сервере, с которого будешь запускать `sudo bash install.sh` (например, `admin`)
- `<your-server-ip>` — IP или DNS-имя целевого сервера (например, `192.168.1.100`)
- `<deploy-dir>` — каталог на сервере где будут лежать артефакты, обычно `/home/<admin>/cryptopro-deploy/`

Замени их на свои значения везде в командах ниже.

## 1. Скачать дистрибутив CryptoPro CSP

### С официального сайта

1. Зарегистрируйся на [https://cryptopro.ru](https://cryptopro.ru)
2. Скачай **CryptoPro CSP 5.0 R3** для Linux (deb-пакеты для Ubuntu/Debian)
3. Файл должен называться `linux-amd64_deb.tgz`, размер ~37 МБ

### Скопировать на сервер

#### С Windows (твоя dev-машина) → на сервер

```bash
# В Git Bash на Windows
scp ~/Downloads/linux-amd64_deb.tgz <admin>@<your-server-ip>:/home/<admin>/cryptopro-deploy/
```

При первом подключении SSH спросит подтверждение fingerprint — отвечай `yes`. Затем введи пароль.

#### С Linux/Mac → на сервер

```bash
scp ~/Downloads/linux-amd64_deb.tgz <admin>@<your-server-ip>:/home/<admin>/cryptopro-deploy/
```

### Проверить что скопировалось

```bash
ssh <admin>@<your-server-ip>
ls -la /home/<admin>/cryptopro-deploy/
# -rw-r--r-- 1 <admin> <admin> 37980667 ... linux-amd64_deb.tgz
```

## 2. Получить ключевые контейнеры

Контейнеры выдаются твоим клиентом или Удостоверяющим Центром (УЦ).

### Структура контейнера

Каждый контейнер — это **директория** с **6 файлами** одинакового вида:

```
<container-name>.000/
├── header.key
├── masks.key
├── masks2.key
├── name.key
├── primary.key
└── primary2.key
```

Все 6 файлов **обязательны**, иначе контейнер не работает.

### Структура для агента

Агент ждёт что в `--keys-dir` лежат **директории контейнеров** (не файлы напрямую):

```
keys/
├── 11111111.000/      # контейнер 1
│   ├── name.key
│   ├── header.key
│   └── ...
└── 22222222.000/      # контейнер 2
    ├── name.key
    └── ...
```

Цифры — это начало имени контейнера, обычно ИНН организации или внутренний ID УЦ.

### Скопировать на сервер

Если контейнеры лежат на флешке/диске:

```bash
# Сначала упаковать в tar.gz
tar czf keys.tar.gz keys/

# Скопировать на сервер
scp keys.tar.gz <admin>@<your-server-ip>:/home/<admin>/cryptopro-deploy/

# На сервере распаковать
ssh <admin>@<your-server-ip>
cd /home/<admin>/cryptopro-deploy/
tar xzf keys.tar.gz
ls -la keys/
# должно быть видно директории контейнеров
```

## 3. Получить сертификаты

### Откуда брать

Сертификаты `.cer` обычно идут в комплекте с контейнером от УЦ. Если их нет — можно экспортировать из контейнера через `csptest`, но проще получить от клиента.

### Скопировать на сервер

```bash
# С Windows
scp -r /c/temp/certs <admin>@<your-server-ip>:/home/<admin>/cryptopro-deploy/

# Проверить
ssh <admin>@<your-server-ip>
ls -la /home/<admin>/cryptopro-deploy/certs/
# -rw-r--r-- 1 <admin> <admin> ~1500 ... example1.cer
# -rw-r--r-- 1 <admin> <admin> ~1500 ... example2.cer
```

## 4. Создать passwords.json (опционально)

Если на контейнерах **есть** пароли и ты хочешь автоматизировать установку — нужен `passwords.json`. Если контейнеры без паролей — этот шаг можно пропустить.

**Внимание:** в CryptoPro 5.0 R3 автоматическая установка паролей не работает (`csptest -passwd` зависает). Агент в любом случае работает в режиме `detect-and-instruct` — он определяет состояние паролей и генерирует инструкции для ручного выполнения. Подробнее — `docs/CSPTEST-PASSWD-LIMITATION.md`.

### Формат файла

См. `templates/passwords.json.example`. Краткий пример:

```json
{
  "version": 1,
  "containers": [
    {
      "name": "\\\\.\\HDIMAGE\\11111111@2026-01-27-Petrov - Copy",
      "password": "secret123"
    },
    {
      "name": "\\\\.\\HDIMAGE\\22222222@2025-07-10-Sidorov - Copy",
      "password": ""
    }
  ]
}
```

`name` — это **FQCN контейнера**, который можно получить командой:

```bash
sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest \
    -keyset -enum_containers -fqcn -verifycontext
```

(после того как контейнеры уже импортированы — то есть после первого прогона агента).

### Безопасность

```bash
# На сервере, после копирования passwords.json
chmod 600 /home/<admin>/cryptopro-deploy/passwords.json

# Проверить
ls -la /home/<admin>/cryptopro-deploy/passwords.json
# -rw------- 1 <admin> <admin> ... passwords.json
```

Агент **отказывается** работать с `passwords.json` если у файла права не `600` или у группы/world есть доступ.

## 5. Получить лицензионный ключ

### Trial

CryptoPro CSP включает 90-дневную Trial-лицензию автоматически после установки. Для тестового развёртывания этого хватит.

### Коммерческая

1. Купить на [cryptopro.ru](https://cryptopro.ru)
2. Получить серийный номер вида `XXXXX-XXXXX-XXXXX-XXXXX-XXXXX`
3. **Не публиковать его нигде** — это лицензионный ключ, его утечка нарушает соглашение

При запуске агента — передавать через `--license XXXXX-XXXXX-XXXXX-XXXXX-XXXXX`. Агент **никогда** не пишет серийник в логи или summary.txt.

## 6. Финальная структура каталогов на сервере

После всех копирований:

```
/home/<admin>/cryptopro-deploy/
├── linux-amd64_deb.tgz             # дистрибутив (37 МБ)
├── keys/                           # контейнеры
│   ├── 11111111.000/
│   └── 22222222.000/
├── certs/                          # сертификаты
│   ├── example1.cer
│   └── example2.cer
└── passwords.json                  # пароли (chmod 600), опционально
```

## 7. Запуск агента

```bash
ssh <admin>@<your-server-ip>
sudo su

# Клонируем агент (если ещё не клонировали)
git clone https://github.com/AlexGarifulinSPB/cryptopro-1c-deploy.git
cd cryptopro-1c-deploy

# Сначала dry-run
sudo bash install.sh --dry-run \
    --distrib /home/<admin>/cryptopro-deploy/linux-amd64_deb.tgz \
    --keys-dir /home/<admin>/cryptopro-deploy/keys \
    --certs-dir /home/<admin>/cryptopro-deploy/certs \
    --license <YOUR-LICENSE-KEY> \
    --user usr1cv8 \
    --passwords-file /home/<admin>/cryptopro-deploy/passwords.json
```

Если dry-run показал что планы разумные — apply:

```bash
sudo bash install.sh --apply \
    --distrib /home/<admin>/cryptopro-deploy/linux-amd64_deb.tgz \
    --keys-dir /home/<admin>/cryptopro-deploy/keys \
    --certs-dir /home/<admin>/cryptopro-deploy/certs \
    --license <YOUR-LICENSE-KEY> \
    --user usr1cv8 \
    --passwords-file /home/<admin>/cryptopro-deploy/passwords.json
```

После завершения смотри финальный отчёт:

```bash
ls -t /var/log/cryptopro-1c-deploy/ | head -1 | xargs -I{} cat /var/log/cryptopro-1c-deploy/{}/summary.txt
```

## Troubleshooting

### "passwords.json: world-readable" 

```bash
chmod 600 passwords.json
```

### "Дистрибутив не найден"

Проверь путь в `--distrib`. Используй ДЕМО_ОООный путь.

### "Контейнеры не видны после импорта"

Проверь что директории контейнеров находятся прямо в `--keys-dir`, а не глубже в подкаталогах. Структура должна быть `<keys-dir>/<container-name>.000/`, не `<keys-dir>/<sub>/<container-name>.000/`.

### Прочее

См. лог: `/var/log/cryptopro-1c-deploy/<deploy-id>/run.log` и `errors.log`.
