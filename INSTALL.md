# MDBIoT M1 installation

On a new Raspberry Pi OS or Debian system with systemd, first prepare the OS:

```bash
sudo apt-get update
sudo apt-get install -y git
git clone https://github.com/HWInnovationASF/m1_firmware.git
cd m1_firmware
sudo bash setup-os.sh
```

This installs Apache, PHP, MariaDB, OpenVPN, system tools, and Python libraries. It enables Apache and MariaDB.

Install or update M1 separately:

```bash
sudo bash install.sh
```

The M1 installer deploys the app, configures the M1 Apache site and MariaDB database, and manages the M1 service. It checks OS prerequisites and preserves existing M1 configuration and logs.

Existing M1 devices can use Firmware Update from the web UI. For unattended updates that preserve the Automation mode, run `sudo env YES=1 AUTOMATION_MODE=preserve bash install.sh`. Run `setup-os.sh` separately when system dependencies need installation or maintenance.

See the [Thai fresh-install guide](FRESH_INSTALL_TH.md).
