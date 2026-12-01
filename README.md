# MDBIoT M1 Firmware

MDBIoT M1 web dashboard, Python runtime, and deploy-first installer for
Raspberry Pi OS, Debian, Ubuntu, and Windows through WSL2.

OS packages and Python libraries are installed separately by `setup-os.sh`.
`install.sh` deploys M1 onto the prepared Apache and MariaDB stack.

## Linux / Raspberry Pi

```bash
git clone https://github.com/HWInnovationASF/m1_firmware.git
cd m1_firmware
sudo bash setup-os.sh  # New machines or missing dependencies only
sudo bash install.sh
```

## Windows / WSL2

```powershell
git clone https://github.com/HWInnovationASF/m1_firmware.git
cd m1_firmware
.\install-windows.ps1
```

See [INSTALL.md](INSTALL.md) for existing-server paths, non-interactive usage,
optional dependencies, full-stack installation, and update instructions.

Successful installs automatically maintain runtime logs before the service is
restarted. Use `--skip-log-maintenance` only when maintenance must be deferred.

สำหรับเครื่องใหม่ที่ยังไม่มี Web server, Database หรือ Python โปรดอ่าน
[คู่มือติดตั้งเครื่องใหม่ภาษาไทย](FRESH_INSTALL_TH.md)
