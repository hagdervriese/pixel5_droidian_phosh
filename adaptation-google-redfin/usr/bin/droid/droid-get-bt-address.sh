#!/bin/sh
set -eu
mkdir -p /var/lib/bluetooth
if [ -r /proc/device-tree/chosen/cdt/cdb2/bt_addr ]; then
    tr -d ' \r\n\0' < /proc/device-tree/chosen/cdt/cdb2/bt_addr > /var/lib/bluetooth/board-address
    printf '\n' >> /var/lib/bluetooth/board-address
    chmod 644 /var/lib/bluetooth/board-address
fi
