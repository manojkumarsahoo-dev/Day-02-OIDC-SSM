#!/bin/bash
# Idempotent host preparation for the private EC2 (run as root).
# Installs Python, creates /opt/python-app and the python-app systemd service.
# Safe to run on every deploy; fixes instances where user_data did not run.
set -euo pipefail

if ! command -v python3 >/dev/null || ! python3 -m pip --version >/dev/null 2>&1; then
  dnf install -y python3 python3-pip
fi

mkdir -p /opt/python-app
chown ec2-user:ec2-user /opt/python-app

cat > /etc/systemd/system/python-app.service <<'UNIT'
[Unit]
Description=Python Flask App
After=network.target

[Service]
User=ec2-user
WorkingDirectory=/opt/python-app
ExecStart=/opt/python-app/venv/bin/python /opt/python-app/app.py
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable python-app.service
echo "Host prepared"
