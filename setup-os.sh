#!/usr/bin/env bash
# Prepare the OS packages and runtime libraries required by MDBIoT M1.
set -Eeuo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash setup-os.sh" >&2
  exit 1
fi

command -v apt-get >/dev/null 2>&1 || { echo "This installer requires Debian/Ubuntu with apt-get" >&2; exit 1; }
echo "==> Install Apache, PHP, MariaDB, OpenVPN and system dependencies"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  apache2 mariadb-server php php-cli php-mysql php-ftp php-xml php-mbstring php-curl php-zip phpmyadmin \
  openvpn network-manager python3 python3-pip python3-tk python3-requests python3-rpi.gpio \
  git p7zip-full rsync openssl sudo

phpenmod mysqli
systemctl enable --now mariadb.service
systemctl enable --now apache2.service

echo "==> Install Python libraries"
local pip_options=(--disable-pip-version-check)
if python3 -m pip help install 2>/dev/null | grep -q -- '--break-system-packages'; then
  pip_options+=(--break-system-packages)
fi
python3 -m pip install "${pip_options[@]}" \
  pyserial minimalmodbus pyModbusTCP numpy pycryptodome paho-mqtt psutil \
  websocket-client rel filelock bacpypes paramiko requests

echo "OS setup complete. Run sudo bash install.sh to install M1."
