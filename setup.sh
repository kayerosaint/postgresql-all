#!/bin/bash
set -e

# Загрузка переменных окружения
DATA_DIR="/home/sqldata/data"

# Функция для добавления или замены строки в конфигурационном файле
add_or_replace_conf() {
    local file=$1
    local key=$2
    local value=$3

    # Удаление всех вариантов ключа, включая комментарии, но только если они начинаются с ключа
    sed -i "/^[#]*[[:space:]]*$key[[:space:]]*=/d" "$file"

    # Добавление новой строки
    echo "$key = $value" >> "$file"
}

# Настройка конфигурации PostgreSQL
PG_CONF="$DATA_DIR/postgresql.base.conf"
PG_CONF2="$DATA_DIR/postgresql.conf"

# Убедимся, что все необходимые параметры настроены правильно
add_or_replace_conf "$PG_CONF" "synchronous_commit" "off"
add_or_replace_conf "$PG_CONF" "full_page_writes" "off"
add_or_replace_conf "$PG_CONF" "maintenance_work_mem" "512MB"
add_or_replace_conf "$PG_CONF" "max_connections" "2000"
add_or_replace_conf "$PG_CONF" "row_security" "off"
add_or_replace_conf "$PG_CONF" "ssl" "off"
add_or_replace_conf "$PG_CONF" "temp_buffers" "256MB"
add_or_replace_conf "$PG_CONF" "fsync" "on"
add_or_replace_conf "$PG_CONF" "checkpoint_completion_target" "0.9"
add_or_replace_conf "$PG_CONF" "min_wal_size" "512MB"
add_or_replace_conf "$PG_CONF" "max_wal_size" "1GB"
add_or_replace_conf "$PG_CONF" "commit_delay" "1000"
add_or_replace_conf "$PG_CONF" "commit_siblings" "5"
add_or_replace_conf "$PG_CONF" "bgwriter_delay" "20ms"
add_or_replace_conf "$PG_CONF" "bgwriter_lru_multiplier" "4.0"
add_or_replace_conf "$PG_CONF" "bgwriter_lru_maxpages" "400"
add_or_replace_conf "$PG_CONF" "autovacuum" "on"
add_or_replace_conf "$PG_CONF" "autovacuum_max_workers" "16"
add_or_replace_conf "$PG_CONF" "autovacuum_naptime" "20s"
add_or_replace_conf "$PG_CONF" "max_files_per_process" "8000"
add_or_replace_conf "$PG_CONF" "random_page_cost" "1.2"
add_or_replace_conf "$PG_CONF" "from_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "join_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "geqo" "on"
add_or_replace_conf "$PG_CONF" "geqo_threshold" "12"
add_or_replace_conf "$PG_CONF" "effective_io_concurrency" "1"
add_or_replace_conf "$PG_CONF" "standard_conforming_strings" "off"
add_or_replace_conf "$PG_CONF" "escape_string_warning" "off"
add_or_replace_conf "$PG_CONF" "max_locks_per_transaction" "1000"

# Определение параметров производительности
CPU_CORES=$(nproc)
MEM_TOTAL=$(grep MemTotal /proc/meminfo | awk '{print $2}')
MEM_TOTAL_MB=$((MEM_TOTAL / 1024))  # Переводим в МБ
SHARED_BUFFERS=$((MEM_TOTAL_MB / 4))MB
WORK_MEM=$((MEM_TOTAL_MB / CPU_CORES / 2))MB
EFFECTIVE_CACHE_SIZE=$((MEM_TOTAL_MB * 3 / 4))MB

# Проверка и добавление/замена параметров производительности
add_or_replace_conf "$PG_CONF" "shared_buffers" "$SHARED_BUFFERS"
add_or_replace_conf "$PG_CONF" "work_mem" "$WORK_MEM"
add_or_replace_conf "$PG_CONF" "effective_cache_size" "$EFFECTIVE_CACHE_SIZE"

# Обработка специальных параметров
add_or_replace_conf "$PG_CONF" "data_directory" "'$DATA_DIR'"
add_or_replace_conf "$PG_CONF" "hba_file" "'$DATA_DIR/pg_hba.conf'"
add_or_replace_conf "$PG_CONF" "ident_file" "'$DATA_DIR/pg_ident.conf'"
add_or_replace_conf "$PG_CONF2" "hba_file" "'$DATA_DIR/pg_hba.conf'"
add_or_replace_conf "$PG_CONF2" "ident_file" "'$DATA_DIR/pg_ident.conf'"

# Обработка listen_addresses
if grep -q "listen_addresses" "$PG_CONF"; then
    # Удаление строки с listen_addresses, если она уже существует
    sed -i '/listen_addresses/d' "$PG_CONF"
fi
echo "listen_addresses = '*'" >> "$PG_CONF"

echo "Настройка PostgreSQL via Patroni  завершена!"
