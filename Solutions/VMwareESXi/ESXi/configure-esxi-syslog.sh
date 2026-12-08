#!/bin/sh
# Run ON an ESXi host (SSH or ESXi Shell) as root.
# Points remote syslog at the forwarder, opens the outbound syslog ruleset,
# reloads syslog and sends a test message.
#
# Usage:  sh configure-esxi-syslog.sh tcp://10.10.10.50:514
#         sh configure-esxi-syslog.sh "tcp://10.10.10.50:514,tcp://10.10.10.51:514"
#
# Disable SSH again afterwards: the "SSH enabled on ESXi host" rule will fire.
set -e

LOGHOST="$1"
if [ -z "$LOGHOST" ]; then
  echo "Usage: $0 <protocol://address:port>[,<protocol://address:port>]"
  exit 1
fi

echo "Current syslog configuration:"
esxcli system syslog config get

echo "Setting Syslog.global.logHost to $LOGHOST"
esxcli system syslog config set --loghost="$LOGHOST"
esxcli system syslog reload

echo "Enabling outbound syslog firewall ruleset (UDP 514, TCP 514/1514)"
esxcli network firewall ruleset set --ruleset-id=syslog --enabled=true
esxcli network firewall refresh

echo "Result:"
esxcli system syslog config get
esxcli network firewall ruleset list -r syslog

esxcli system syslog mark --message "Sentinel syslog test from $(hostname)"
echo "Test message sent. Look for 'Sentinel syslog test' in the Syslog table."
