# Учебные БД в Docker: PostgreSQL + ClickHouse

Образы с **уже загруженными данными**: схема и наполнение выполняются на этапе
`build`, поэтому контейнер стартует за 1–6 секунд и ничего не импортирует при
каждом запуске. Одновременно поднимается только одна база.

| | PostgreSQL | ClickHouse |
|---|---|---|
| Блоки заданий | 1–6 | 7–8 |
| База | `retail` | `retail_analytics` |
| Пользователь | `postgres` | `default` |
| Порты | 5432 | 8123 (HTTP), 9000 (native) |
| Размер образа | ~676 МБ | ~1.08 ГБ |
| Память в работе | ~17 МБ | ~360 МБ |
| Старт | ~6 с | ~6 с |

Данные: у PostgreSQL 60 товаров / 90 заказов / 280 строк заказов / 24 персоны /
180 остатков; у ClickHouse 147 тыс. строк (3 МБ на диске после сжатия).

## Быстрый старт

```bash
cp .env.example .env      # при желании поменяйте пароль
./db build                # собрать оба образа (~1.5 мин)

./db pg                   # поднять PostgreSQL
./db psql                 # интерактивный psql

./db ch                   # переключиться на ClickHouse (Postgres погасится сам)
./db client               # интерактивный clickhouse-client

./db status               # что запущено и сколько ест
./db stop                 # остановить всё
./db reset                # вернуть базу в исходное состояние
```

## Почему данные внутри образа

`./db reset` пересоздаёт контейнер, и база возвращается ровно к состоянию после
сборки — это удобно, когда задание испортило данные. Обратная сторона: **всё,
что вы изменили, теряется при пересоздании контейнера**. Пока контейнер живёт
(в том числе через `docker restart`), изменения сохраняются.

Если нужна постоянная своя песочница, добавьте в `docker-compose.yml` том:

```yaml
    volumes:
      - pgdata:/var/lib/postgresql/baked      # для postgres
      - chdata:/var/lib/clickhouse-baked      # для clickhouse
```

Том при первом запуске получит копию запечённых данных.

## Подключение

По умолчанию порты слушают только `127.0.0.1` на сервере, поэтому с рабочей
машины ходим через SSH-туннель. Ничего настраивать на сервере для этого не надо.

### Разовый туннель

```bash
# PostgreSQL
ssh -N -L 5432:127.0.0.1:5432 root@132.243.112.226

# ClickHouse (HTTP + native одной командой)
ssh -N -L 8123:127.0.0.1:8123 -L 9000:127.0.0.1:9000 root@132.243.112.226
```

`-N` — не открывать shell, только проброс. Терминал останется занятым; чтобы
увести в фон, добавьте `-f`:

```bash
ssh -f -N -o ExitOnForwardFailure=yes -L 5432:127.0.0.1:5432 root@132.243.112.226
```

`ExitOnForwardFailure=yes` важен: без него ssh молча подключится, даже если
локальный порт занят, и вы будете думать, что туннель есть.

Закрыть фоновый туннель:

```bash
for p in $(pgrep -x ssh); do
  tr '\0' ' ' < /proc/$p/cmdline | grep -q '5432' && kill $p
done
```

### Постоянный вариант через ~/.ssh/config

Удобнее один раз прописать:

```
Host itmo-db
  HostName 132.243.112.226
  User root
  LocalForward 5432 127.0.0.1:5432
  LocalForward 8123 127.0.0.1:8123
  LocalForward 9000 127.0.0.1:9000
  ServerAliveInterval 30
  ServerAliveCountMax 3
  ExitOnForwardFailure yes
```

Дальше просто `ssh -N -f itmo-db`. Пробрасываются сразу все три порта — это
нормально, даже когда запущена только одна база: неиспользуемый порт просто не
ответит на попытку подключения.

Если локальные порты 5432/8123 уже заняты своими базами, поменяйте **левое**
число: `-L 15432:127.0.0.1:5432`, и подключайтесь на `localhost:15432`.

### Параметры подключения

Когда туннель поднят, база выглядит как локальная — всегда `localhost`,
не IP сервера.

**PostgreSQL** (`./db pg`)

| параметр | значение |
|---|---|
| Host | `localhost` |
| Port | `5432` |
| Database | `retail` |
| User | `postgres` |
| Password | `itmo2026` (из `.env`) |
| SSL | выключен |

```bash
psql "postgresql://postgres:itmo2026@localhost:5432/retail"
# или
PGPASSWORD=itmo2026 psql -h localhost -p 5432 -U postgres -d retail
```

JDBC для DBeaver/IDEA: `jdbc:postgresql://localhost:5432/retail`

Схемы лежат внутри базы `retail`: `production`, `sales`, `person`, `inventory`.
В DBeaver они видны, если в настройках подключения включить **Show all databases**
или просто раскрыть `retail → Schemas`.

**ClickHouse** (`./db ch`)

| параметр | значение |
|---|---|
| Host | `localhost` |
| Port | `8123` (HTTP) или `9000` (native) |
| Database | `retail_analytics` |
| User | `default` |
| Password | `itmo2026` (из `.env`) |
| SSL | выключен |

```bash
# HTTP, без установки клиента
curl "http://localhost:8123/?user=default&password=itmo2026" \
     --data-binary "SELECT count() FROM retail_analytics.fact_orders"

# native-клиент
clickhouse-client -h localhost --port 9000 --user default --password itmo2026 \
                  --database retail_analytics
```

JDBC для DBeaver: `jdbc:clickhouse://localhost:8123/retail_analytics`
(драйвер ClickHouse работает по HTTP-порту 8123, не по 9000).

Без локальных клиентов можно ходить прямо в контейнер на сервере:
`./db psql` и `./db client`.

### Проверка, что туннель живой

```bash
# PostgreSQL
PGPASSWORD=itmo2026 psql -h localhost -U postgres -d retail -c "SELECT 1"

# ClickHouse
curl -s "http://localhost:8123/?user=default&password=itmo2026" --data-binary "SELECT 1"
```

Типичные ошибки: `Connection refused` — туннель не поднят или на сервере
запущена другая база (`./db status`); `password authentication failed` — пароль
разошёлся с тем, что в `.env` на сервере (после смены нужен `./db build`).

## Доступ через VPN (без туннеля)

Идея: открыть порты наружу, но пустить к ним **только IP VPN-сервера**
`130.17.18.79`. При включённом VPN база доступна как локальная, при выключенном
— порт не отвечает вообще.

Связность проверена: VPN-сервер видит сервер с базами, его исходящий IP —
`130.17.18.79`.

Нужны три вещи.

**1. Открыть порты наружу** — в `.env`:

```
BIND_ADDR=0.0.0.0
```

затем `./db stop && ./db pg` (или `ch`).

**2. Правила firewall.** Обычный `ufw allow from ...` здесь **не сработает**:
Docker вставляет свои правила в `nat`/`DOCKER-USER` до цепочек ufw, и
опубликованный порт виден из интернета даже при `ufw default deny`.
Правила должны идти в `DOCKER-USER`:

```bash
iptables -I DOCKER-USER -p tcp -m multiport --dports 5432,8123,9000 \
         -s 130.17.18.79 -j RETURN
iptables -A DOCKER-USER -p tcp -m multiport --dports 5432,8123,9000 -j DROP

apt install -y iptables-persistent && netfilter-persistent save   # пережить ребут
```

Порядок важен: разрешающее правило вставляется в начало (`-I`), запрещающее
добавляется в конец (`-A`).

**3. Маршрутизация на клиенте.** Клиент должен работать в режиме **TUN**
(Hiddify, NekoBox/sing-box, v2rayN в tun-режиме) — иначе psql и DBeaver просто
не знают о прокси и пойдут напрямую. Обычный SOCKS-режим для них не подходит.

Отдельная ловушка: `132.243.112.226` — российский IP (FirstVDS). Если в профиле
включено «российские адреса мимо VPN» (`geoip:ru → direct`), трафик пойдёт
напрямую и упрётся в DROP. Нужно явное правило, отправляющее этот адрес в прокси:

```json
{ "type": "field", "ip": ["132.243.112.226/32"], "outboundTag": "proxy" }
```

### Что важно понимать про такую схему

Фильтр по IP означает, что база открыта **любому, кто пользуется этим же
VPN-сервером**, — источник для сервера с базами выглядит одинаково. Если вы
единственный клиент 3x-ui, это нормально; если нет, надёжнее остаться на
SSH-туннеле. Пароль в любом случае остаётся единственной настоящей защитой,
так что поменяйте `itmo2026` в `.env` перед тем, как открывать порты.

## Ограничения ресурсов

Сервер: 1 vCPU, 1.8 ГБ RAM, из них ~400 МБ занимает `hermes`.

- PostgreSQL: `mem_limit 512m`, `shared_buffers 64MB`, параллельные планы
  выключены (на одном ядре они только мешают).
- ClickHouse: `mem_limit 1g`, `cpus 0.8`, внутренний потолок 512 МБ в
  `config.d/low-memory.xml`. Без него ClickHouse считает лимит как 90% от RAM
  хоста (~1.6 ГБ) и способен спровоцировать OOM-killer, который выберет жертвой
  `hermes` как самый крупный процесс.
- Шумные системные логи ClickHouse (`trace_log`, `metric_log`, `part_log` и
  прочие) отключены, у `query_log` стоит TTL 3 дня. Иначе на простаивающем
  сервере они за недели съедают больше места, чем сами учебные данные.

### Грабли, на которые уже наступили

Пригодится, если будете править конфиги:

- В ClickHouse 25.8 переопределение `max_thread_pool_size`, `background_pool_size`
  и `background_merges_mutations_concurrency_ratio` через `config.d` **вешает
  сервер на старте** — молча, без внятной ошибки в логе. Ограничение CPU вынесено
  в `cpus` в compose.
- `<engine>` для системных таблиц конфликтует с `<partition_by>` из базового
  конфига (`BAD_ARGUMENTS`). TTL задаётся отдельным элементом `<ttl>`.
- Пароль через `password_sha256_hex` требует `<password remove="1"/>`, иначе
  сервер падает: «More than one field ... to specify authentication info».
- Нужен `CLICKHOUSE_SKIP_USER_SETUP=1`, иначе штатный entrypoint при каждом
  старте перезаписывает `users.d/default-user.xml` и отключает сетевой доступ.
- У PostgreSQL `PGDATA` уведён в `/var/lib/postgresql/baked`, а у ClickHouse путь
  данных — в `/var/lib/clickhouse-baked`: штатные каталоги объявлены как `VOLUME`
  в базовых образах и при запуске перекрываются анонимным томом.
