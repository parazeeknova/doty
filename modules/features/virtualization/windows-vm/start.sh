#!/usr/bin/env bash
# Stage the profile and the signed firmware INF from the same driver bundle
# Dockur uses. The archive has hard links between versions of the INF.
if [ -d /apos-oem ]; then
    driver_dir=$(mktemp -d) || return 1
    tar -xJf /var/drivers.txz -C "$driver_dir" ./qemufwcfg || return 1
    mkdir -p /oem/qemufwcfg || return 1
    cp -R /apos-oem/. /oem/ || return 1
    cp "$driver_dir"/qemufwcfg/w11/amd64/qemufwcfg.{inf,cat} /oem/qemufwcfg/ || return 1
fi

# Container root maps to the desktop user under rootless Podman.
sed -i \
    -e 's/server min protocol = NT1/server min protocol = SMB2_02/' \
    -e 's/follow symlinks = yes/follow symlinks = no/' \
    -e 's/wide links = yes/wide links = no/' \
    -e 's/chmod 2777/chmod 00700/g' \
    -e 's/chown "1000:1000"/chown "0:0"/' \
    -e 's/create mask = 0666/create mask = 0600/' \
    -e 's/directory mask = 02777/directory mask = 0700/' \
    -e 's/create mode = 0666/create mode = 0600/' \
    -e 's/directory mode = 02777/directory mode = 0700/' \
    /run/samba.sh || return 1

grep -Fq 'follow symlinks = no' /run/samba.sh &&
    grep -Fq 'wide links = no' /run/samba.sh &&
    grep -Fq 'chown "0:0"' /run/samba.sh
