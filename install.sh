#!/usr/bin/env bash
# MDBIoT M1 firmware installer/updater
# Installs html.7z and python.7z while preserving device configuration and logs.

set -Eeuo pipefail
IFS=$'\n\t'

REPO="${REPO:-https://github.com/HWInnovationASF/m1_firmware.git}"
SOURCE_DIR="${SOURCE_DIR:-}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
WEB_DEST="${WEB_DEST:-/var/www/html}"
HOME_DEST="${HOME_DEST:-/home/mdbcare}"
RUN_USER="${RUN_USER:-$(basename "$HOME_DEST")}"
WEB_GROUP="${WEB_GROUP:-www-data}"
KEEP_BACKUPS="${KEEP_BACKUPS:-3}"
YES="${YES:-0}"
SKIP_SERVICE="${SKIP_SERVICE:-0}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/mdbiot}"
DB_ROOT_PASSWORD="${DB_ROOT_PASSWORD:-Scada@2024}"
DB_APP_USER="${DB_APP_USER:-meow}"
DB_APP_PASSWORD="${DB_APP_PASSWORD:-Scada@2024}"
ENABLE_MDBCARE_PASSWORDLESS_SUDO="${ENABLE_MDBCARE_PASSWORDLESS_SUDO:-1}"
AUTOMATION_MODE="${AUTOMATION_MODE:-}"
HAD_AUTOMATION_CONFIG=0
[[ -f "$WEB_DEST/meow/config/automation_control.json" ]] && HAD_AUTOMATION_CONFIG=1

if [[ $EUID -ne 0 ]]; then
  echo "กรุณารันด้วยสิทธิ์ root: sudo ./install.sh" >&2
  exit 1
fi

if ! [[ "$KEEP_BACKUPS" =~ ^[0-9]+$ ]]; then
  echo "KEEP_BACKUPS ต้องเป็นเลขจำนวนเต็มตั้งแต่ 0 ขึ้นไป" >&2
  exit 1
fi

WORK="$(mktemp -d /tmp/mdbiot-install.XXXXXX)"
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT
trap 'echo "ติดตั้งไม่สำเร็จที่บรรทัด $LINENO" >&2' ERR

echo "==================================================="
echo " MDBIoT M1 firmware installer"
echo " Web destination    : $WEB_DEST"
echo " Python destination : $HOME_DEST/python"
echo " Runtime user       : $RUN_USER"
echo "==================================================="

if [[ "$YES" != "1" ]]; then
  read -r -p "ดำเนินการติดตั้ง/อัปเดตหรือไม่? พิมพ์ yes: " answer
  [[ "$answer" == "yes" ]] || { echo "ยกเลิก"; exit 0; }
fi

select_automation_mode() {
  local default_mode choice
  default_mode="off"
  [[ "$HAD_AUTOMATION_CONFIG" == "1" ]] && default_mode="preserve"

  if [[ -z "$AUTOMATION_MODE" && "$YES" != "1" ]]; then
    echo ""
    echo "เลือกโหมด Automation หลังติดตั้ง"
    [[ "$HAD_AUTOMATION_CONFIG" == "1" ]] && echo "  0) ใช้ค่าปัจจุบันของเครื่องนี้ต่อไป (แนะนำสำหรับการอัปเดต)"
    echo "  1) ปิด — อ่านมิเตอร์อย่างเดียว"
    echo "  2) Simulation — คำนวณและเก็บ Log แต่ไม่เขียน Modbus"
    echo "  3) Live — ทำงานจริงและเขียนคำสั่งไปยังอุปกรณ์"
    read -r -p "เลือก [${default_mode}]: " choice
    case "$choice" in
      0|preserve) AUTOMATION_MODE="preserve" ;;
      1|off) AUTOMATION_MODE="off" ;;
      2|simulation|sim) AUTOMATION_MODE="simulation" ;;
      3|live|real) AUTOMATION_MODE="live" ;;
      '') AUTOMATION_MODE="$default_mode" ;;
      *) echo "ตัวเลือก Automation ไม่ถูกต้อง" >&2; exit 1 ;;
    esac
  elif [[ -z "$AUTOMATION_MODE" ]]; then
    AUTOMATION_MODE="$default_mode"
  fi

  case "$AUTOMATION_MODE" in
    preserve|off|simulation|live) ;;
    *) echo "AUTOMATION_MODE ต้องเป็น preserve, off, simulation หรือ live" >&2; exit 1 ;;
  esac
  if [[ "$AUTOMATION_MODE" == "preserve" && "$HAD_AUTOMATION_CONFIG" != "1" ]]; then
    AUTOMATION_MODE="off"
  fi
  echo "Automation mode     : $AUTOMATION_MODE"
}

select_automation_mode

check_platform() {
  if [[ "$WEB_DEST" != "/var/www/html" || "$HOME_DEST" != "/home/mdbcare" || "$RUN_USER" != "mdbcare" ]]; then
    echo "This M1 bundle requires /var/www/html/meow and /home/mdbcare/python." >&2
    exit 1
  fi
  local missing=() tool
  for tool in git 7z rsync php openssl apache2ctl mariadb python3 visudo systemctl; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  if ((${#missing[@]})); then
    printf 'Missing required commands: %s\n' "${missing[*]}" >&2
    echo "Run sudo bash setup-os.sh before installing M1." >&2
    exit 1
  fi
  if ! systemctl is-active --quiet mariadb.service; then
    echo "MariaDB is not running. Start mariadb.service or run sudo bash setup-os.sh." >&2
    exit 1
  fi
  if ! php -r 'exit(extension_loaded("openssl") && extension_loaded("mysqli") ? 0 : 1);' ||
     ! /usr/bin/python3 -c 'import filelock, serial, minimalmodbus, pyModbusTCP, numpy, Crypto, paho.mqtt.client, psutil, websocket, rel, bacpypes, paramiko, requests'; then
    echo "M1 runtime dependencies are incomplete. Run sudo bash setup-os.sh." >&2
    exit 1
  fi
}

check_platform

configure_database() {
  [[ "$DB_ROOT_PASSWORD" =~ ^[A-Za-z0-9@._%+=:-]+$ ]] || { echo "DB_ROOT_PASSWORD contains unsupported characters" >&2; exit 1; }
  [[ "$DB_APP_PASSWORD" =~ ^[A-Za-z0-9@._%+=:-]+$ ]] || { echo "DB_APP_PASSWORD contains unsupported characters" >&2; exit 1; }
  [[ "$DB_APP_USER" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "DB_APP_USER is invalid" >&2; exit 1; }

  local mysql=(mariadb)
  if ! "${mysql[@]}" --batch --skip-column-names -e 'SELECT 1' >/dev/null 2>&1; then
    mysql=(mariadb -uroot "-p$DB_ROOT_PASSWORD")
    "${mysql[@]}" --batch --skip-column-names -e 'SELECT 1' >/dev/null
  fi

  echo "==> Configure MariaDB database"
  "${mysql[@]}" <<SQL
CREATE DATABASE IF NOT EXISTS \`A-system\` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE TABLE IF NOT EXISTS \`A-system\`.\`send_log5\` (
  \`id\` int(11) NOT NULL,
  \`device_SN\` varchar(32) CHARACTER SET utf8 NOT NULL,
  \`ts\` datetime NOT NULL,
  \`Data\` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK (json_valid(\`Data\`)),
  \`status\` int(11) NOT NULL DEFAULT 0
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4;
CREATE USER IF NOT EXISTS '$DB_APP_USER'@'localhost' IDENTIFIED BY '$DB_APP_PASSWORD';
CREATE USER IF NOT EXISTS '$DB_APP_USER'@'%' IDENTIFIED BY '$DB_APP_PASSWORD';
ALTER USER '$DB_APP_USER'@'localhost' IDENTIFIED BY '$DB_APP_PASSWORD';
ALTER USER '$DB_APP_USER'@'%' IDENTIFIED BY '$DB_APP_PASSWORD';
GRANT ALL PRIVILEGES ON \`A-system\`.* TO '$DB_APP_USER'@'localhost';
GRANT ALL PRIVILEGES ON \`A-system\`.* TO '$DB_APP_USER'@'%';
FLUSH PRIVILEGES;
ALTER USER 'root'@'localhost' IDENTIFIED BY '$DB_ROOT_PASSWORD';
SQL
}

configure_apache() {
  echo "==> Configure Apache web root"
  mkdir -p "$WEB_DEST/meow"
  if [[ ! -e "$WEB_DEST/meow/phpmyadmin" ]]; then
    ln -s /usr/share/phpmyadmin "$WEB_DEST/meow/phpmyadmin"
  fi
  sed -i -E 's|^[[:space:]]*DocumentRoot[[:space:]]+.*$|\tDocumentRoot /var/www/html/meow|' /etc/apache2/sites-available/000-default.conf
  apache2ctl configtest
}

configure_sudoers() {
  echo "==> Configure required sudo permissions"
  local sudoers_file=/etc/sudoers.d/mdbiot
  {
    if [[ "$ENABLE_MDBCARE_PASSWORDLESS_SUDO" == "1" ]]; then
      printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$RUN_USER"
    fi
    printf '%s\n' \
      'www-data ALL=(root) NOPASSWD: /usr/bin/nmcli' \
      'www-data ALL=(root) NOPASSWD: /usr/local/sbin/m1-firmware-update check, /usr/local/sbin/m1-firmware-update install' \
      'www-data ALL=(root) NOPASSWD: /sbin/reboot'
  } > "$sudoers_file"
  chmod 0440 "$sudoers_file"
  visudo -cf "$sudoers_file" >/dev/null
}

report_progress() {
  if [[ -n "${MDBIOT_PROGRESS_FILE:-}" ]]; then
    printf '%s\n' "$1" > "$MDBIOT_PROGRESS_FILE"
  fi
}

report_progress configure
if ! id "$RUN_USER" >/dev/null 2>&1; then
  echo "==> Create runtime user: $RUN_USER"
  useradd --create-home --shell /bin/bash "$RUN_USER"
fi
# Apache can create or replace shared configuration files as www-data. Keep the
# runtime service in the same group so MQTT/FTP downloads can update them too.
if ! getent group "$WEB_GROUP" >/dev/null 2>&1; then
  echo "Web group does not exist: $WEB_GROUP" >&2
  exit 1
fi
usermod -aG "$WEB_GROUP" "$RUN_USER"
if [[ -n "$SOURCE_DIR" ]]; then
  SOURCE_DIR="$(readlink -f "$SOURCE_DIR")"
  [[ -d "$SOURCE_DIR" ]] || { echo "ไม่พบ SOURCE_DIR: $SOURCE_DIR" >&2; exit 1; }
  SOURCE="$SOURCE_DIR"
elif [[ -f "$SCRIPT_DIR/html.7z" && -f "$SCRIPT_DIR/python.7z" ]]; then
  echo "==> Use installation packages beside install.sh"
  SOURCE="$SCRIPT_DIR"
else
  echo "==> Download firmware"
  git clone --depth 1 "$REPO" "$WORK/repository"
  SOURCE="$WORK/repository"
fi

DEFAULTS="$SOURCE/installer-defaults"
for file in rgl.json detail_rgl.json parameter_list.json; do
  [[ -s "$DEFAULTS/$file" ]] || { echo "Missing installer-defaults/$file. Use the complete M1 bundle." >&2; exit 1; }
done

for archive in html.7z python.7z; do
  [[ -f "$SOURCE/$archive" ]] || { echo "ไม่พบ $archive ใน $SOURCE" >&2; exit 1; }
  7z t "$SOURCE/$archive" >/dev/null
done

echo "==> Extract packages"
report_progress extract
7z x -y "$SOURCE/html.7z" -o"$WORK/html" >/dev/null
7z x -y "$SOURCE/python.7z" -o"$WORK/python" >/dev/null
WEB_SOURCE="$WORK/html/html"
PY_SOURCE="$WORK/python/python"
[[ -d "$WEB_SOURCE/meow" ]] || { echo "html.7z ไม่มีโครงสร้าง html/meow" >&2; exit 1; }
[[ -f "$PY_SOURCE/py_multi.py" ]] || { echo "python.7z ไม่มี python/py_multi.py" >&2; exit 1; }

configure_database
configure_apache
configure_sudoers

timestamp="$(date +%Y%m%d_%H%M%S)"
backup_dir="$BACKUP_ROOT/$timestamp"
mkdir -p "$backup_dir/web" "$backup_dir/python"

echo "==> Backup current configuration: $backup_dir"
report_progress backup
[[ -d "$WEB_DEST/meow/config" ]] && cp -a "$WEB_DEST/meow/config" "$backup_dir/web/"
[[ -d "$WEB_DEST/meow/data" ]] && cp -a "$WEB_DEST/meow/data" "$backup_dir/web/"
[[ -f "$WEB_DEST/meow/userauth.json" ]] && cp -a "$WEB_DEST/meow/userauth.json" "$backup_dir/web/"
for item in VPN dfl.json cma.json tou_schedule.json automation_last_commands.json; do
  [[ -e "$HOME_DEST/python/$item" ]] && cp -a "$HOME_DEST/python/$item" "$backup_dir/python/"
done

mkdir -p "$WEB_DEST/meow/config" "$WEB_DEST/meow/data" "$HOME_DEST/python"

echo "==> Update web application (preserve config/data/logs)"
report_progress web
rsync -a \
  --exclude='/meow/config/' \
  --exclude='/meow/data/' \
  --exclude='/meow/userauth.json' \
  --exclude='/meow/log_device/' \
  --exclude='/meow/log_err/' \
  --exclude='/meow/dlog/' \
  --exclude='/meow/textfile/' \
  "$WEB_SOURCE/" "$WEB_DEST/"

seed_web() {
  local relative="$1"
  if [[ ! -e "$WEB_DEST/$relative" && -e "$WEB_SOURCE/$relative" ]]; then
    mkdir -p "$(dirname "$WEB_DEST/$relative")"
    cp -a "$WEB_SOURCE/$relative" "$WEB_DEST/$relative"
  fi
}

for file in \
  meow/config/dvl.json meow/config/cml.json meow/config/detail_rgl.json \
  meow/config/parameter_list.json meow/config/rgl.json \
  meow/config/automation_control.json meow/config/command_list.json \
  meow/config/mainconfig.json meow/config/network.php meow/config/rgl_demo.json \
  meow/data/mcf_default.json meow/data/mcf_network.json meow/data/mcf.json; do
  seed_web "$file"
done

# Create site-neutral files only when the site has no existing configuration.
for file in config/dvl.json config/cml.json data/mcf_default.json data/mcf_network.json; do
  if [[ ! -e "$WEB_DEST/meow/$file" ]]; then
    printf '{}\n' > "$WEB_DEST/meow/$file"
  fi
done
if [[ ! -e "$WEB_DEST/meow/config/parameter_list.json" ]]; then
  install -m 0664 "$DEFAULTS/parameter_list.json" "$WEB_DEST/meow/config/parameter_list.json"
fi

# Apply only the explicitly selected mode. "preserve" leaves an existing
# machine untouched. A fresh/non-interactive installation defaults to "off".
if [[ "$AUTOMATION_MODE" != "preserve" && -f "$WEB_DEST/meow/config/automation_control.json" ]]; then
  echo "==> Set Automation mode: $AUTOMATION_MODE"
  AUTOMATION_MODE="$AUTOMATION_MODE" php -r '
    $mode=getenv("AUTOMATION_MODE");
    $path=$argv[1];
    $config=json_decode(@file_get_contents($path),true);
    if(!is_array($config)){fwrite(STDERR,"Invalid automation_control.json\n");exit(1);}
    if($mode==="off"){
      $config["enabled"]=false;
      $config["simulation_log_enabled"]=false;
    }elseif($mode==="simulation"){
      $config["enabled"]=true;
      $config["simulation_log_enabled"]=true;
    }elseif($mode==="live"){
      $config["enabled"]=true;
      $config["simulation_log_enabled"]=false;
    }else{
      fwrite(STDERR,"Invalid Automation mode\n");exit(1);
    }
    $json=json_encode($config,JSON_PRETTY_PRINT|JSON_UNESCAPED_UNICODE|JSON_UNESCAPED_SLASHES);
    if($json===false||file_put_contents($path,$json."\n")===false)exit(1);
  ' "$WEB_DEST/meow/config/automation_control.json"
fi

if [[ "$AUTOMATION_MODE" == "preserve" ]]; then
  echo "==> Preserve current Automation mode"
fi

for file in rgl.json detail_rgl.json; do
  echo "==> Seed model library: $file"
  php -r '
    [$script,$existing,$firmware,$output]=$argv;
    $current=is_file($existing) ? json_decode(file_get_contents($existing)) : (object)[];
    $incoming=json_decode(file_get_contents($firmware));
    if((!is_object($current)&&$current!==[])||!is_object($incoming)||!(array)$incoming){
      fwrite(STDERR,"Invalid model library; existing file preserved: ".$existing."\n");exit(1);
    }
    $json=json_encode((object)((array)$current+(array)$incoming),JSON_PRETTY_PRINT|JSON_UNESCAPED_UNICODE|JSON_UNESCAPED_SLASHES);
    if($json===false||file_put_contents($output,$json)===false)exit(1);
  ' "$WEB_DEST/meow/config/$file" "$DEFAULTS/$file" "$WORK/$file"
  install -m 0664 "$WORK/$file" "$WEB_DEST/meow/config/$file"
done

if [[ ! -f "$WEB_DEST/meow/userauth.json" && -f "$WEB_SOURCE/meow/userauth.json" ]]; then
  echo "==> Install bundled user authentication"
  install -o www-data -g "$WEB_GROUP" -m 0660 \
    "$WEB_SOURCE/meow/userauth.json" "$WEB_DEST/meow/userauth.json"
fi

auth_file="$WEB_DEST/meow/userauth.json"
if [[ "${RESET_ADMINASEFA:-0}" == "1" && -z "${INITIAL_ADMIN_PASSWORD:-}" ]]; then
  echo "RESET_ADMINASEFA=1 requires INITIAL_ADMIN_PASSWORD." >&2
  exit 1
fi
if [[ ! -f "$auth_file" || -n "${INITIAL_ADMIN_PASSWORD:-}" ]]; then
  initial_password="${INITIAL_ADMIN_PASSWORD:-$(openssl rand -hex 12)}"
  initial_auth="$(INITIAL_ADMIN_PASSWORD="$initial_password" php -r '
    $password=getenv("INITIAL_ADMIN_PASSWORD");
    if (!is_string($password) || $password === "" || strlen($password) > 72) {
      fwrite(STDERR,"Initial password must contain 1 to 72 bytes.\n");
      exit(1);
    }
    $path=$argv[1];
    $legacy_iv=str_repeat(chr(0),16);
    $users=[];
    if (is_file($path)) {
      $encoded=file_get_contents($path);
      $cipher=is_string($encoded) ? base64_decode($encoded,true) : false;
      $clear=$cipher === false ? false : openssl_decrypt($cipher,"AES-128-CBC","inno2024",0,$legacy_iv);
      $json=is_string($clear) ? base64_decode($clear,true) : false;
      $users=is_string($json) ? json_decode($json,true) : null;
      if (!is_array($users) || !$users) {
        fwrite(STDERR,"Cannot read existing M1 accounts; preserving original file.\n");
        exit(1);
      }
      if (array_key_exists("adminasefa",$users) && getenv("RESET_ADMINASEFA") !== "1") exit(0);
    } else {
      foreach (["superadmin","admin"] as $role) {
        $users[$role]=["password"=>password_hash($password,PASSWORD_BCRYPT),"type"=>$role];
      }
    }
    $users["adminasefa"] ??= ["type"=>"admin"];
    $users["adminasefa"]["password"]=password_hash($password,PASSWORD_BCRYPT);
    $encrypted=openssl_encrypt(base64_encode(json_encode($users,JSON_UNESCAPED_SLASHES)),"AES-128-CBC","inno2024",0,$legacy_iv);
    if ($encrypted === false) exit(1);
    echo base64_encode($encrypted);
  ' "$auth_file")"
  if [[ -n "$initial_auth" ]]; then
    auth_temp="$(mktemp "$WEB_DEST/meow/.userauth.XXXXXX")"
    printf '%s' "$initial_auth" > "$auth_temp"
    chown "www-data:$WEB_GROUP" "$auth_temp"
    chmod 0660 "$auth_temp"
    mv -fT -- "$auth_temp" "$auth_file"
    echo "M1 admin account: adminasefa"
    if [[ -z "${INITIAL_ADMIN_PASSWORD:-}" ]]; then
      echo "Temporary password: $initial_password"
    fi
  fi
fi
chown "www-data:$WEB_GROUP" "$WEB_DEST/meow/userauth.json"
chmod 0660 "$WEB_DEST/meow/userauth.json"
runuser -u www-data -- test -r "$WEB_DEST/meow/userauth.json" || {
  echo "Apache cannot read the M1 user authentication file." >&2
  exit 1
}

echo "==> Update Python application (preserve runtime data/config)"
report_progress python
rsync -a \
  --exclude='/VPN/' \
  --exclude='/dlog/' \
  --exclude='/log_action/' \
  --exclude='/log_err/' \
  --exclude='/battery_control_logs/' \
  --exclude='/dfl.json' \
  --exclude='/cma.json' \
  --exclude='/tou_schedule.json' \
  --exclude='/automation_last_commands.json' \
  --exclude='/mqtt_command_history.json' \
  --exclude='/mqtt_command_history.json.lock' \
  "$PY_SOURCE/" "$HOME_DEST/python/"

for file in dfl.json cma.json tou_schedule.json; do
  [[ -e "$HOME_DEST/python/$file" ]] || { [[ -e "$PY_SOURCE/$file" ]] && cp -a "$PY_SOURCE/$file" "$HOME_DEST/python/$file"; }
done

for directory in log_device log_err dlog textfile; do mkdir -p "$WEB_DEST/meow/$directory"; done
for directory in log_action log_err dlog VPN battery_control_logs log_event; do mkdir -p "$HOME_DEST/python/$directory"; done
mkdir -p "$HOME_DEST/python/log_event_audit"

echo "==> Set ownership and safe writable permissions"
report_progress permissions
chown -R "$RUN_USER:$WEB_GROUP" "$WEB_DEST/meow/config" "$WEB_DEST/meow/data" "$WEB_DEST/meow"/log_device "$WEB_DEST/meow"/log_err "$WEB_DEST/meow"/dlog "$WEB_DEST/meow"/textfile
find "$WEB_DEST/meow/config" "$WEB_DEST/meow/data" "$WEB_DEST/meow"/log_device "$WEB_DEST/meow"/log_err "$WEB_DEST/meow"/dlog "$WEB_DEST/meow"/textfile -type d -exec chmod 2775 {} +
find "$WEB_DEST/meow/config" "$WEB_DEST/meow/data" "$WEB_DEST/meow"/log_device "$WEB_DEST/meow"/log_err "$WEB_DEST/meow"/dlog "$WEB_DEST/meow"/textfile -type f -exec chmod 0664 {} +
chown -R "$RUN_USER:$RUN_USER" "$HOME_DEST/python"
find "$HOME_DEST/python" -type d -exec chmod 0755 {} +
find "$HOME_DEST/python" -type f -exec chmod 0644 {} +
find "$HOME_DEST/python" -type f -name '*.sh' -exec chmod 0755 {} +
# py_multi owns structured events; Apache owns acknowledgement/audit state.
chown -R "$RUN_USER:$WEB_GROUP" "$HOME_DEST/python/log_event"
find "$HOME_DEST/python/log_event" -type d -exec chmod 0750 {} +
find "$HOME_DEST/python/log_event" -type f -exec chmod 0640 {} +
chown -R "www-data:$WEB_GROUP" "$HOME_DEST/python/log_event_audit"
find "$HOME_DEST/python/log_event_audit" -type d -exec chmod 0750 {} +
find "$HOME_DEST/python/log_event_audit" -type f -exec chmod 0640 {} +
if [[ -f "$HOME_DEST/python/mqtt_ftp_action.jsonl" ]]; then
  chown "$RUN_USER:$WEB_GROUP" "$HOME_DEST/python/mqtt_ftp_action.jsonl"
  chmod 0664 "$HOME_DEST/python/mqtt_ftp_action.jsonl"
fi
if [[ -d "$HOME_DEST/python/VPN" ]]; then
  find "$HOME_DEST/python/VPN" -type d -exec chmod 0700 {} +
  find "$HOME_DEST/python/VPN" -type f -exec chmod 0600 {} +
fi

php -l "$WEB_DEST/meow/index.php" >/dev/null
install -d -o root -g "$WEB_GROUP" -m 0750 /var/lib/m1-modbus
if [[ ! -e /var/lib/m1-modbus/request.json ]]; then
  install -o "$RUN_USER" -g "$WEB_GROUP" -m 0660 /dev/null /var/lib/m1-modbus/request.json
fi
python3 -m py_compile "$HOME_DEST/python/py_multi.py"

report_progress services
if [[ -f "$SOURCE/m1" ]]; then
  install -m 0755 "$SOURCE/m1" /usr/local/bin/m1
fi
if [[ -f "$SOURCE/m1-firmware-update" ]]; then
  install -m 0755 "$SOURCE/m1-firmware-update" /usr/local/sbin/m1-firmware-update
fi
if [[ "$SKIP_SERVICE" != "1" ]] && command -v systemctl >/dev/null 2>&1; then
  echo "==> Configure py_multi.service"
  cat > /etc/systemd/system/py_multi.service <<UNIT
[Unit]
Description=MDBIoT py_multi runner
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
SupplementaryGroups=$WEB_GROUP
WorkingDirectory=$HOME_DEST/python
Environment=PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 $HOME_DEST/python/py_multi.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  if php -r '$d=json_decode(file_get_contents($argv[1]),true); exit(trim((string)($d["deviceSN"]??"")) === "" ? 1 : 0);' "$WEB_DEST/meow/data/mcf_default.json"; then
    systemctl enable py_multi.service
    systemctl restart py_multi.service
    systemctl is-active --quiet py_multi.service || { systemctl status py_multi.service --no-pager; exit 1; }
  else
    echo "M1 web is ready. Configure the assigned Device SN before enabling py_multi.service."
  fi
fi

if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files apache2.service >/dev/null 2>&1; then
  systemctl enable apache2.service >/dev/null 2>&1 || true
  systemctl reload-or-restart apache2.service
fi

if ((KEEP_BACKUPS == 0)); then
  rm -rf -- "$backup_dir"
else
  mapfile -t old_backups < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -r | tail -n +$((KEEP_BACKUPS + 1)))
  for old in "${old_backups[@]}"; do
    [[ "$old" =~ ^[0-9]{8}_[0-9]{6}$ ]] && rm -rf -- "$BACKUP_ROOT/$old"
  done
fi

echo "==================================================="
echo "ติดตั้ง MDBIoT firmware สำเร็จ"
echo "Web       : $WEB_DEST/meow"
echo "Python    : $HOME_DEST/python"
echo "Backup    : $backup_dir"
echo "ตรวจสอบ   : systemctl status py_multi.service"
echo "==================================================="
