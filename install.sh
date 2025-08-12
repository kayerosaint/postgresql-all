#!/bin/bash
set -e

# Загрузка переменных окружения
if [ -f ".env" ]; then
    export $(grep -v '^#' .env | xargs)
fi

# FTP-параметры
FTP_URL_BASE="ftp://10.10.130.17/upload/"
DATA_DIR="/mnt/data0/sqldata"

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
add_or_replace_conf "$PG_CONF" "autovacuum_max_workers" "4"
add_or_replace_conf "$PG_CONF" "autovacuum_naptime" "20s"
add_or_replace_conf "$PG_CONF" "max_files_per_process" "8000"
add_or_replace_conf "$PG_CONF" "random_page_cost" "1.7"
add_or_replace_conf "$PG_CONF" "from_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "join_collapse_limit" "20"
add_or_replace_conf "$PG_CONF" "geqo" "on"
add_or_replace_conf "$PG_CONF" "geqo_threshold" "12"
add_or_replace_conf "$PG_CONF" "effective_io_concurrency" "2"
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

systemctl daemon-reload
systemctl enable "postgresql-${major_version}"
systemctl start "postgresql-${major_version}"

# Пароль для postgres
echo "Хотите установить пароль для пользователя postgres? (y/n)"
read -r set_pass
if [[ "$set_pass" == "y" ]]; then
    echo "Введите пароль:"
    read -s new_pass
    su - postgres -c "psql -c \"ALTER USER postgres PASSWORD '$new_pass';\""
fi

# Настройка лимитов ядра
echo "Хотите настроить параметры ядра и лимиты? (y/n)"
read -r set_limits
if [[ "$set_limits" == "y" ]]; then
    sed -i '/kernel.shmmax/d' /etc/sysctl.conf
    sed -i '/kernel.shmall/d' /etc/sysctl.conf
    sed -i '/kernel.sem/d' /etc/sysctl.conf
    sed -i '/fs.file-max/d' /etc/sysctl.conf
    sed -i '/vm.swappiness/d' /etc/sysctl.conf
    sed -i '/vm.dirty_bytes/d' /etc/sysctl.conf
    sed -i '/vm.dirty_background_bytes/d' /etc/sysctl.conf

    cat >> /etc/sysctl.conf <<EOL
kernel.shmmax = $((MEM_TOTAL * 1024))
kernel.shmall = $((MEM_TOTAL * 1024 / 4096))
kernel.sem = 250 32000 100 128
vm.swappiness=1
vm.dirty_bytes = 134217728
vm.dirty_background_bytes = 1073741824
EOL
    sysctl -p

    sed -i '/postgres   soft   nofile/d' /etc/security/limits.conf
    sed -i '/postgres   hard   nofile/d' /etc/security/limits.conf
    cat >> /etc/security/limits.conf <<EOL
postgres   soft   nofile   100000
postgres   hard   nofile   100000
EOL
fi

echo "Установка и настройка PostgreSQL завершена!"

