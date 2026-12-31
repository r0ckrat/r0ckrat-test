#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  python3 python3-venv python3-pip build-essential \
  libffi-dev libssl-dev libxml2-dev libxslt1-dev libjpeg-dev zlib1g-dev \
  libmagic1 ca-certificates

if [ ! -x /srv/stack/venv/bin/python ]; then
  python3 -m venv /srv/stack/venv
fi
/srv/stack/venv/bin/pip install --upgrade pip wheel
/srv/stack/venv/bin/pip install --upgrade --prefer-binary calibreweb flask waitress

if [ "${INSTALL_CALIBRE:-0}" = "1" ]; then
  # Large (several hundred MB). Only needed for ebook-convert / metadata tools.
  apt-get install -y --no-install-recommends calibre
fi

echo "Inside-Ubuntu setup finished."
