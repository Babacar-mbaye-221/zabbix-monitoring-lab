#!/bin/bash
# Workaround for the slow boot on srv-zbx01 (see "Known limitations" in the README).
# Run it about 6 minutes after boot: it restarts the services that timed out.
sudo systemctl reset-failed
sudo systemctl start mariadb zabbix-server zabbix-agent2 nginx php8.5-fpm chrony
systemctl is-active mariadb zabbix-server zabbix-agent2 nginx php8.5-fpm chrony
