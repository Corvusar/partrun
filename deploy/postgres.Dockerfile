FROM postgres:17
COPY --chmod=755 init-postgres.sh /docker-entrypoint-initdb.d/init-part-run.sh
