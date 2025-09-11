#!/bin/bash
set -e

# Загрузка переменных окружения
if [ -f ".env" ]; then
    export $(grep -v '^#' .env | xargs)
fi

# FTP-параметры
FTP_URL_BASE="ftp://10.10.130.17/upload/"
DATA_DIR="/home/sqldata/data"

# Список доступных версий PostgreSQL
declare -a POSTGRESQL_VERSIONS=("postgresql-15.10-2.1C_x86_64_rpm.tar.bz2" "postgresql-16.6-3.1C_x86_64_rpm.tar.bz2" "postgresql-17.2-4.1C_x86_64_rpm.tar.bz2")

# Проверка каталога с данными
if [ -d "$DATA_DIR" ]; then
    if [ "$(ls -A $DATA_DIR)" ]; then
        echo "Каталог $DATA_DIR не пустой. Хотите очистить его для повторной установки? (y/n)"
        read -r clean_dir
        if [[ "$clean_dir" == "y" ]]; then
            echo "Остановка всех версий PostgreSQL..."
            systemctl stop postgresql-* || true

            echo "Отключение всех версий PostgreSQL..."
            for service in $(systemctl list-units --type=service --all | grep 'postgresql' | awk '{print $1}'); do
                systemctl stop "$service" || true
                systemctl disable "$service" || true
                echo "Служба $service отключена."
            done

            echo "Очистка каталога $DATA_DIR..."
            rm -rf "$DATA_DIR"/*
        fi
    else
        echo "Каталог $DATA_DIR существует, но он пустой. Продолжаем установку..."
    fi
else
    echo "Каталог $DATA_DIR не существует, создаём..."
    mkdir -p "$DATA_DIR"
fi

# Выбор версии PostgreSQL
echo "Выберите версию PostgreSQL для установки:"
select version in "${POSTGRESQL_VERSIONS[@]}"; do
    if [[ -n "$version" ]]; then
        FTP_URL="$FTP_URL_BASE$version"
        break
    else
        echo "Неверный выбор. Пожалуйста, попробуйте снова."
    fi
done

# Извлечение мажорной версии
if [[ "$version" =~ postgresql-([0-9]+)\.[0-9]+- ]]; then
    major_version="${BASH_REMATCH[1]}"
else
    echo "Не удалось определить мажорную версию PostgreSQL."
    exit 1
fi

echo "Выбранная версия PostgreSQL: $major_version"

# Установка репозиториев
dnf install -y epel-release

# Утилиты для распаковки
if ! command -v tar &>/dev/null || ! command -v bzip2 &>/dev/null; then
    dnf install -y tar bzip2
fi

# Загрузка и установка пакетов
mkdir -p /tmp/pgsql_install
cd /tmp/pgsql_install
curl -u "$FTP_USER":"$FTP_PASS" -O "$FTP_URL"
tar -xvjf "${version}"
cd /tmp/pgsql_install/"${version%.*.*}"
dnf install -y *.rpm

# Открытие порта 5432
if ! firewall-cmd --list-ports | grep -q "5432/tcp"; then
    firewall-cmd --add-port=5432/tcp --permanent
    firewall-cmd --reload
fi

# Инициализация базы
chown postgres:postgres "$DATA_DIR"
su - postgres -c "/usr/pgsql-${major_version}/bin/initdb -D '$DATA_DIR'"

# Конфиги
PG_CONF="$DATA_DIR/postgresql.conf"
HBA_CONF="$DATA_DIR/pg_hba.conf"

add_or_replace_conf() {
    local file=$1
    local key=$2
    local value=$3
    sed -i "/^[#]*[[:space:]]*$key[[:space:]]*=/d" "$file"
    echo "$key = $value" >> "$file"
}

# Настройка конфигурации
add_or_replace_conf "$PG_CONF" "synchronous_commit" "off"
add_or_replace_conf "$PG_CONF" "full_page_writes" "on"
add_or_replace_conf "$PG_CONF" "maintenance_work_mem" "512MB"
add_or_replace_conf "$PG_CONF" "max_connections" "2000"
add_or_replace_conf "$PG_CONF" "row_security" "off"
add_or_replace_conf "$PG_CONF" "ssl" "off"
add_or_replace_conf "$PG_CONF" "temp_buffers" "256MB"
add_or_replace_conf "$PG_CONF" "fsync" "on"
add_or_replace_conf "$PG_CONF" "checkpoint_completion_target" "0.9"
add_or_replace_conf "$PG_CONF" "min_wal_size" "512MB"
add_or_replace_conf "$PG_CONF" "max_wal_size" "1GB"
add_or_replace_conf "$PG_CONF" "bgwriter_delay" "10ms"
add_or_replace_conf "$PG_CONF" "bgwriter_lru_multiplier" "8.0"
add_or_replace_conf "$PG_CONF" "bgwriter_lru_maxpages" "1000"
add_or_replace_conf "$PG_CONF" "autovacuum" "on"
add_or_replace_conf "$PG_CONF" "autovacuum_max_workers" "16"
add_or_replace_conf "$PG_CONF" "autovacuum_naptime" "20s"
add_or_replace_conf "$PG_CONF" "max_files_per_process" "8000"
add_or_replace_conf "$PG_CONF" "random_page_cost" "0.5"
add_or_replace_conf "$PG_CONF" "seq_page_cost" "0.5"
add_or_replace_conf "$PG_CONF" "from_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "join_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "geqo" "on"
add_or_replace_conf "$PG_CONF" "geqo_threshold" "12"
add_or_replace_conf "$PG_CONF" "effective_io_concurrency" "300"
add_or_replace_conf "$PG_CONF" "standard_conforming_strings" "off"
add_or_replace_conf "$PG_CONF" "escape_string_warning" "off"
add_or_replace_conf "$PG_CONF" "max_locks_per_transaction" "1000"

# Производительность
CPU_CORES=$(nproc)
MEM_TOTAL=$(grep MemTotal /proc/meminfo | awk '{print $2}')
MEM_TOTAL_MB=$((MEM_TOTAL / 1024))
SHARED_BUFFERS=$((MEM_TOTAL_MB / 4))MB
WORK_MEM=$((MEM_TOTAL_MB / CPU_CORES / 2))MB
EFFECTIVE_CACHE_SIZE=$((MEM_TOTAL_MB * 3 / 4))MB

add_or_replace_conf "$PG_CONF" "shared_buffers" "$SHARED_BUFFERS"
add_or_replace_conf "$PG_CONF" "work_mem" "$WORK_MEM"
add_or_replace_conf "$PG_CONF" "effective_cache_size" "$EFFECTIVE_CACHE_SIZE"

add_or_replace_conf "$PG_CONF" "data_directory" "'$DATA_DIR'"
add_or_replace_conf "$PG_CONF" "hba_file" "'$DATA_DIR/pg_hba.conf'"
add_or_replace_conf "$PG_CONF" "ident_file" "'$DATA_DIR/pg_ident.conf'"

echo "listen_addresses = '*'" >> "$PG_CONF"

# Настройка pg_hba.conf
if [ ! -f "$HBA_CONF" ]; then
    touch "$HBA_CONF"
fi
if ! grep -q "0.0.0.0/0" "$HBA_CONF"; then
    echo "host all all 0.0.0.0/0 trust" >> "$HBA_CONF"
fi

# Настройка PGDATA в systemd через override
mkdir -p "/etc/systemd/system/postgresql-${major_version}.service.d"
cat > "/etc/systemd/system/postgresql-${major_version}.service.d/override.conf" <<EOL
[Service]
Environment=PGDATA=$DATA_DIR
EOL

# Настройка лимитов ядра
echo "Настраиваю параметры ядра и лимиты"

CONF_FILE="/etc/sysctl.d/99-postgresql.conf"

# --- Расчёт параметров ---
TOTAL_RAM=$(grep MemTotal /proc/meminfo | awk '{print $2}')   # kB
TOTAL_RAM_BYTES=$((TOTAL_RAM * 1024))

# kernel.shmmax = ~90% от RAM
SHMMAX=$((TOTAL_RAM_BYTES * 9 / 10))
# kernel.shmall = SHMMAX / размер страницы
PAGESIZE=$(getconf PAGE_SIZE)
SHMALL=$((SHMMAX / PAGESIZE))

# vm.dirty_background_bytes = ~1.5% RAM (ограничим минимум 256M, максимум 2G)
DIRTY_BACKGROUND_BYTES=$((TOTAL_RAM_BYTES / 66))  # ~1.5%
if (( DIRTY_BACKGROUND_BYTES < 268435456 )); then DIRTY_BACKGROUND_BYTES=268435456; fi
if (( DIRTY_BACKGROUND_BYTES > 2147483648 )); then DIRTY_BACKGROUND_BYTES=2147483648; fi

# vm.dirty_bytes = ~10% RAM (ограничим максимум 8G)
DIRTY_BYTES=$((TOTAL_RAM_BYTES / 10))
if (( DIRTY_BYTES > 8589934592 )); then DIRTY_BYTES=8589934592; fi

# vm.min_free_kbytes = ~1% RAM (в kB)
MIN_FREE_KBYTES=$((TOTAL_RAM / 100))
if (( MIN_FREE_KBYTES > 4194304 )); then MIN_FREE_KBYTES=4194304; fi  # max 4G

echo ">>> Генерирую $CONF_FILE ..."

cat > "$CONF_FILE" <<EOF
# PostgreSQL tuning parameters (auto-generated)

kernel.shmmax = $SHMMAX
kernel.shmall = $SHMALL
kernel.sem = 250 32000 100 128

vm.swappiness = 1
fs.file-max = 5242880

vm.dirty_background_bytes = $DIRTY_BACKGROUND_BYTES
vm.dirty_bytes = $DIRTY_BYTES

vm.overcommit_memory = 2
vm.overcommit_ratio = 100
vm.min_free_kbytes = $MIN_FREE_KBYTES

net.core.somaxconn = 4096
net.core.netdev_max_backlog = 5000
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_fin_timeout = 30
net.ipv4.tcp_tw_reuse = 1
EOF

echo ">>> Применяю параметры ..."
sysctl --system

echo ">>> Проверка применённых значений:"
sysctl kernel.shmmax kernel.shmall vm.dirty_bytes vm.dirty_background_bytes vm.overcommit_memory vm.overcommit_ratio vm.min_free_kbytes

echo "Установка и настройка PostgreSQL завершена!"

