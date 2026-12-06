# ClickHouse с уже загруженной учебной базой retail_analytics.
#
# Схема и ~147 тыс. строк импортируются на этапе сборки, так что контейнер
# стартует сразу с готовыми данными — импорт 13.8 МБ SQL не повторяется
# при каждом запуске (на 1 vCPU это заметная экономия).
FROM docker.io/clickhouse/clickhouse-server:25.8

ARG DB_PASSWORD=itmo2026

COPY clickhouse/config.d/ /etc/clickhouse-server/config.d/
COPY clickhouse/users.d/ /etc/clickhouse-server/users.d/
COPY sql/clickhouse_retail_analytics_schema.sql sql/clickhouse_retail_analytics_fill.sql /tmp/sql/

RUN set -eux; \
    mkdir -p /var/lib/clickhouse-baked; \
    chown -R clickhouse:clickhouse /var/lib/clickhouse-baked /etc/clickhouse-server; \
    \
    # Сервер под своим пользователем: ClickHouse не работает от root
    clickhouse su clickhouse:clickhouse \
        clickhouse-server --config-file=/etc/clickhouse-server/config.xml --daemon; \
    \
    for i in $(seq 1 90); do \
        clickhouse-client --query "SELECT 1" >/dev/null 2>&1 && break; \
        sleep 1; \
        [ "$i" = 90 ] && { echo "ClickHouse не поднялся за 90 с"; exit 1; }; \
    done; \
    \
    clickhouse-client --queries-file /tmp/sql/clickhouse_retail_analytics_schema.sql; \
    clickhouse-client --queries-file /tmp/sql/clickhouse_retail_analytics_fill.sql; \
    \
    # Слить куски в крупные партиции: меньше файлов в образе, быстрее чтение
    for t in dim_products dim_customers dim_stores fact_orders fact_order_items fact_inventory_snapshots; do \
        clickhouse-client --query "OPTIMIZE TABLE retail_analytics.$t FINAL"; \
    done; \
    \
    echo "--- загружено ---"; \
    clickhouse-client --query "SELECT table, sum(rows) AS rows, formatReadableSize(sum(bytes_on_disk)) AS size \
        FROM system.parts WHERE database='retail_analytics' AND active \
        GROUP BY table ORDER BY table FORMAT PrettyCompactMonoBlock"; \
    \
    clickhouse-client --query "SYSTEM SHUTDOWN"; \
    # pgrep -x здесь бесполезен: comm обрезается до 15 символов и
    # "clickhouse-server" никогда не совпадёт. Ждём по отсутствию ответа.
    for i in $(seq 1 30); do \
        clickhouse-client --query "SELECT 1" >/dev/null 2>&1 || break; \
        sleep 1; \
    done; \
    sleep 2; \
    \
    rm -rf /tmp/sql /var/lib/clickhouse-baked/tmp/* /var/log/clickhouse-server/*

# Пароль выставляем после импорта, чтобы сборочный clickhouse-client ходил без него
RUN set -eux; \
    hash="$(printf '%s' "${DB_PASSWORD}" | sha256sum | cut -d' ' -f1)"; \
    printf '%s\n' \
        '<clickhouse>' \
        '    <users>' \
        '        <default>' \
        '            <password remove="1"/>' \
        "            <password_sha256_hex>${hash}</password_sha256_hex>" \
        '            <access_management>1</access_management>' \
        '        </default>' \
        '    </users>' \
        '</clickhouse>' > /etc/clickhouse-server/users.d/default-password.xml; \
    chown clickhouse:clickhouse /etc/clickhouse-server/users.d/default-password.xml

# Без этого флага штатный entrypoint при каждом старте перезаписывает
# users.d/default-user.xml и отключает сетевой доступ для 'default',
# затирая наш запечённый пароль.
ENV CLICKHOUSE_SKIP_USER_SETUP=1

EXPOSE 8123 9000

HEALTHCHECK --interval=10s --timeout=5s --start-period=15s --retries=5 \
    CMD wget --no-verbose --tries=1 --spider http://127.0.0.1:8123/ping || exit 1
