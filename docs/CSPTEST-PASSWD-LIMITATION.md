# Технический долг: csptest -passwd в CryptoPro 5.0 R3

## Проблема

В CryptoPro CSP 5.0 R3 (тестировано на 5.0.13003-7, Ubuntu 24.04) команда

```bash
csptest -passwd -container '<FQCN>' -change '<NEW_PIN>' [-passwd '<OLD_PIN>']
```

**зависает в non-interactive режиме**, что делает её **непригодной для автоматизации**.

## Воспроизведение

### Сценарий 1: без `-passwd <old>`

```bash
$ sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest \
    -passwd -container '\\.\HDIMAGE\testpwd1' -change 'NewPwd123'
# процесс крутит CPU 99.9%
# Ctrl+C игнорируется
# kill (SIGTERM) игнорируется
# только kill -9 (SIGKILL) останавливает
```

### Сценарий 2: с `-passwd <old>`

```bash
$ sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest \
    -passwd -container '\\.\HDIMAGE\testpwd1' -change 'NewPwd123' -passwd 'OldPwd456'
# процесс висит в sleep, CPU 0%
# Ctrl+C игнорируется
# kill (SIGTERM) игнорируется
# только kill -9 (SIGKILL) останавливает
```

### Что говорит ps aux

```
usr1cv8 884250 99.9 0.0 ... csptest -passwd -container ...testpwd1 -change NewPwd123    # Rl
usr1cv8 884455  0.0 0.0 ... csptest -passwd -container ...testpwd1 -change NewPwd123 -passwd OldPwd456    # Sl
```

## Почему это критично

1. **SIGKILL может оставить контейнер в неконсистентном состоянии.** Файлы `name.key` / `primary.key` могут стать нечитаемыми.
2. **Если использовать `timeout 30`** — таймаут сработает, процесс пойдёт kill -9 → риск.
3. **Если использовать `expect`** — псевдо-tty создаётся, но csptest всё равно может зависнуть на каком-то промпте который мы не угадали.
4. **Если использовать `</dev/null`** или heredoc — csptest читает из tty прямо, не из stdin.

## Что РАБОТАЕТ non-interactively

Read-only операции csptest **не зависают**, отрабатывают за <100 мс:

```bash
# Перечислить контейнеры
csptest -keyset -enum_containers -fqcn -verifycontext

# Узнать состояние пароля контейнера (без знания пароля)
csptest -passwd -container '<FQCN>' -pininfo

# Удалить контейнер (на нашей версии работает на пустых контейнерах)
csptest -keyset -deletekeyset -container '<FQCN>'
```

## Что РАБОТАЕТ только интерактивно (с tty)

```bash
# Создать новый контейнер — требует энтропии (двигать мышкой/клавишами)
csptest -keyset -newkeyset -container '<FQCN>'

# Опция -silent блокирует с ошибкой 0x80090022:
# "Поставщик не смог выполнить действие, поскольку контекст был получен как тихий."
```

## Решение в v0.1: detect-and-instruct

Модуль `lib/passwords.sh` принимает следующее проектное решение:

1. **НЕ вызывает** `csptest -passwd -change` (никогда)
2. Использует только `csptest -passwd -pininfo` для **детекта** состояния:
   - `No password needed` → классифицирует как `NO_PASSWORD`
   - `Passwd needed` → классифицирует как `HAS_PASSWORD`
3. Опционально читает `passwords.json` для получения **списка имён** контейнеров (не паролей!)
4. **Генерирует в `summary.txt`** точную команду для каждого контейнера которую админу нужно выполнить **в живом TTY** под root

Пример вывода в `summary.txt`:

```
=== Этап 7 — Установка паролей (требует ручного TTY) ===

ВАЖНО: csptest -passwd НЕ работает non-interactively
       в CryptoPro 5.0 R3 — виснет, требует SIGKILL.
       Команды ниже выполняйте В ЖИВОМ ТЕРМИНАЛЕ под root,
       НЕ через cron/скрипт/CI.

----------------------------------------------------------------
Контейнер: \\.\HDIMAGE\11111111@2026-01-27-Petrov - Copy
  Текущее состояние: БЕЗ ПАРОЛЯ
  Действие: установить пароль из passwords.json
  Команда (новый пароль из json):
    sudo -u usr1cv8 /opt/cprocsp/bin/amd64/csptest \
      -passwd -container '\\.\HDIMAGE\11111111@2026-01-27-Petrov - Copy' \
      -change '<NEW_PASSWORD_FROM_JSON>'
----------------------------------------------------------------
Контейнер: \\.\HDIMAGE\22222222@2025-07-10-Sidorov - Copy
  Текущее состояние: ПАРОЛЬ УСТАНОВЛЕН
  Действие: пароль установлен ранее, актуальность не проверяется
```

## Что мы пробовали

| Подход | Результат |
|--------|-----------|
| `csptest -passwd -change <new>` | Зависает 99.9% CPU |
| `csptest -passwd -change <new> -passwd <old>` | Зависает в sleep |
| `csptest -passwd -change <new> -silent` | То же — `-silent` влияет только на UI |
| `timeout 30 csptest ...` | Таймаут срабатывает, kill -9 → риск |
| `</dev/null csptest ...` | Не помогает, csptest читает из tty |
| `expect` обёртка | Хрупко, требует точного знания всех промптов |

## Что хотели бы попробовать (PR welcome!)

- **`csptestf`** — другой бинарник в `/opt/cprocsp/bin/amd64/csptestf` — может иметь стабильный non-interactive режим
- **Пакет `cprocsp-pki-cades-64`** — может содержать утилиты для смены пароля через C-API
- **Низкоуровневая работа с `.key` файлами** — рискованно, без документации формата
- **`script -c`** для эмуляции tty — возможно поможет, не пробовали
- **1С Конфигуратор API** — если 1С умеет менять пароль контейнера через свой API
- **`pcsc-tools`** + `pkcs11` интерфейс — не уверены что CryptoPro его экспортирует

## Если у вас есть рабочий способ

Откройте PR! Особенно ценны проверенные на реальной системе подходы. Минимальный critirium для merge:

1. Метод **не зависает** на чистом контейнере без пароля
2. Метод **не зависает** на контейнере с известным паролем
3. Метод **корректно отказывает** на контейнере с неверным указанным старым паролем (не зависает, а возвращает осмысленный rc)
4. Метод **не повреждает** контейнер при отказе
5. Покрыт unit-тестами (можно с моком, но интеграция должна быть проверена)

## Ссылки

- [CryptoPro CSP 5.0 R3 release notes](https://cryptopro.ru/products/csp) (требует регистрации)
- [Сообщество CryptoPro](https://www.cryptopro.ru/forum2/) — могут быть workaround'ы
- Issue в этом репо для этой проблемы: будет открыт после public release
