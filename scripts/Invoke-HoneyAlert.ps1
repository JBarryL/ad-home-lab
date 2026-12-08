# Invoke-HoneyAlert.ps1
# Run by a Task Scheduler task when the Security log gets a failed-logon /
# credential-validation event for the honey account svc_backup.
# Writes one alert line per NEW matching event to a log file.
# Remembers the last handled EventRecordID, so every event is logged exactly once
# (one logon attempt can create several events, and each starts this task).

$honeyUser = 'svc_backup'
$logDir    = 'C:\HoneyAlerts'
$logFile   = Join-Path $logDir 'honey-alerts.log'
$stateFile = Join-Path $logDir 'last-record.txt'

if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir | Out-Null
}

$lastId = 0
if (Test-Path $stateFile) { $lastId = [long](Get-Content $stateFile) }

# 4625 = logon failed, 4771 = Kerberos pre-auth failed, 4776 = NTLM credential validation
$xpath = "*[System[(EventID=4625 or EventID=4771 or EventID=4776) and EventRecordID > $lastId]] and " +
         "*[EventData[Data[@Name='TargetUserName']='$honeyUser']]"

$events = Get-WinEvent -LogName Security -FilterXPath $xpath -ErrorAction SilentlyContinue
if (-not $events) { exit }

# Oldest first, so the log reads in time order
foreach ($evt in ($events | Sort-Object RecordId)) {
    # Read the event's data fields into a hashtable
    $xml  = [xml]$evt.ToXml()
    $data = @{}
    foreach ($d in $xml.Event.EventData.Data) { $data[$d.Name] = $d.'#text' }

    # Where did the attempt come from? Field name depends on the event type.
    $source = @($data['IpAddress'], $data['WorkstationName'], $data['Workstation']) |
              Where-Object { $_ -and $_ -ne '-' } |
              Select-Object -First 1
    if (-not $source) { $source = 'unknown' }

    # \: = literal colon (Finnish culture would otherwise turn : into .)
    $line = '{0}  ALERT: honey account {1} touched | EventID {2} | Source {3}' -f `
            $evt.TimeCreated.ToString('d.M.yyyy HH\:mm\:ss'), $honeyUser, $evt.Id, $source

    Add-Content -Path $logFile -Value $line
    $lastId = $evt.RecordId
}

Set-Content -Path $stateFile -Value $lastId
