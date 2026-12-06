# PostgreSQL с уже развёрнутой учебной схемой retail.
#
# Данные создаются на этапе сборки и лежат внутри образа, поэтому контейнер
# стартует за секунду и не требует init-скриптов при каждом запуске.
#
# PGDATA намеренно уведён из /var/lib/postgresql/data: этот путь объявлен как
# VOLUME в базовом образе, и при запуске он был бы перекрыт анонимным томом.
FROM docker.io/library/postgres:17-bookworm

ENV PGDATA=/var/lib/postgresql/baked \
    POSTGRES_DB=retail \
    POSTGRES_USER=postgres

ARG DB_PASSWORD=itmo2026
ARG DB_NAME=retail

COPY sql/updated_retail_schema.sql sql/updated_retail_seed.sql /tmp/sql/

# COPY переносит права из контекста сборки; скрипты приехали из архива с 0600
RUN chmod 0644 /tmp/sql/*.sql

USER postgres

RUN set -eux; \
    initdb -D "$PGDATA" --encoding=UTF8 --username=postgres --auth-local=trust; \
    \
    # Сервер поднимаем только на unix-сокете: наружу во время сборки ничего не смотрит
    pg_ctl -D "$PGDATA" -o "-c listen_addresses=''" -w start; \
    \
    psql -v ON_ERROR_STOP=1 --username postgres --dbname postgres \
         -c "ALTER USER postgres PASSWORD '${DB_PASSWORD}'"; \
    createdb --username postgres "${DB_NAME}"; \
    psql -v ON_ERROR_STOP=1 --username postgres --dbname "${DB_NAME}" \
         -f /tmp/sql/updated_retail_schema.sql; \
    psql -v ON_ERROR_STOP=1 --username postgres --dbname "${DB_NAME}" \
         -f /tmp/sql/updated_retail_seed.sql; \
    \
    psql -v ON_ERROR_STOP=1 --username postgres --dbname "${DB_NAME}" \
         -c "ANALYZE"; \
    pg_ctl -D "$PGDATA" -m fast -w stop

# Конфиг дописываем после остановки сервера, чтобы initdb его не перезаписал
USER root
COPY postgres/tuning.conf postgres/pg_hba.conf /tmp/conf/
RUN set -eux; \
    cat /tmp/conf/tuning.conf >> "$PGDATA/postgresql.conf"; \
    cp /tmp/conf/pg_hba.conf "$PGDATA/pg_hba.conf"; \
    chown postgres:postgres "$PGDATA/postgresql.conf" "$PGDATA/pg_hba.conf"; \
    chmod 0600 "$PGDATA/postgresql.conf" "$PGDATA/pg_hba.conf"; \
    rm -rf /tmp/conf /tmp/sql
USER postgres

EXPOSE 5432

HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=5 \
    CMD pg_isready -U postgres -d "${POSTGRES_DB}" || exit 1

CMD ["postgres"]
