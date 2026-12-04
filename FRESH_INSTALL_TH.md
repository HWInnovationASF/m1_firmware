# ติดตั้ง MDBIoT M1 บนเครื่องใหม่

สำหรับ Raspberry Pi OS หรือ Debian ที่ใช้ systemd ให้เตรียมแพ็กเกจระบบก่อน

```bash
sudo apt-get update
sudo apt-get install -y git
git clone https://github.com/HWInnovationASF/m1_firmware.git
cd m1_firmware
sudo bash setup-os.sh
```

ขั้นนี้ลง Apache, PHP, MariaDB, OpenVPN และไลบรารี Python พร้อมเปิด Apache และ MariaDB

จากนั้นติดตั้ง M1

```bash
sudo bash install.sh
```

เปิดหน้าเว็บที่ `http://IP-ADDRESS/` รายการ Model List จะมีข้อมูลตั้งต้น ให้ตั้ง Device SN จริงในหน้า Communication และตั้งอุปกรณ์หน้างาน จากนั้นเปิดบริการเก็บข้อมูล

```bash
sudo systemctl enable --now py_multi.service
systemctl status apache2 mariadb py_multi --no-pager
```

ถ้าคัดลอกชุดติดตั้งไปใช้แบบออฟไลน์ ให้คัดลอกโฟลเดอร์ `installer-defaults/` ไปพร้อมสคริปต์และไฟล์ `.7z`

เครื่อง M1 เดิมให้ใช้หน้า Firmware Update หรือรัน `install.sh` จากแพ็กเกจใหม่ การเตรียมแพ็กเกจระบบเป็นงานแยกต่างหาก
