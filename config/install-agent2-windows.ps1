# Install Zabbix Agent 2 on SRV-DC01 (Windows Server 2022)
# Run in an elevated PowerShell. The MSI was downloaded on the host PC and copied to C:\Temp
# (the VM has no Internet access).

# 1. Install: SKIP=fw prevents the installer from creating a broad firewall rule
msiexec.exe /l*v "C:\zabbix-install.log" /i "C:\Temp\zabbix_agent2-7.0.32-windows-amd64-openssl.msi" /qn+ `
  SERVER=192.168.10.20 SERVERACTIVE=192.168.10.20 HOSTNAME=SRV-DC01 SKIP=fw

# 2. Firewall: only the Zabbix server can reach the agent
New-NetFirewallRule -DisplayName "Zabbix Agent 2 - srv-zbx01" -Direction Inbound `
  -Protocol TCP -LocalPort 10050 -RemoteAddress 192.168.10.20 -Action Allow

# 3. Checks
Get-Service "Zabbix Agent 2" | Format-List Name,Status,StartType
Get-NetTCPConnection -LocalPort 10050 -State Listen
Get-NetFirewallRule -DisplayName "Zabbix Agent 2 - srv-zbx01" | Get-NetFirewallAddressFilter | Format-List RemoteAddress
