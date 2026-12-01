param([string]$Ip = "192.168.100.189", [int]$Minutes = 15, [string]$Log)
$end = (Get-Date).AddMinutes($Minutes)
"time     bigPing page(bytes,s) uptime heap   heapMin rssi" | Out-File $Log -Encoding utf8
while ((Get-Date) -lt $end) {
  $t = (Get-Date).ToString('HH:mm:ss')
  $pong = (ping -n 2 -l 1400 -w 1500 $Ip | Select-String "Received = (\d)").Matches[0].Groups[1].Value
  $page = curl.exe -s -m 8 -o NUL -w "%{size_download},%{time_total}" "http://$Ip/"
  $s = curl.exe -s -m 4 "http://$Ip/api/state"
  $u = if ($s -match '"uptime":(\d+)') { $Matches[1] } else { "-" }
  $h = if ($s -match '"heap":(\d+)') { $Matches[1] } else { "-" }
  $hm = if ($s -match '"heapMin":(\d+)') { $Matches[1] } else { "-" }
  $r = if ($s -match '"rssi":(-?\d+)') { $Matches[1] } else { "-" }
  "$t  $pong/2     $page   $u  $h $hm $r" | Out-File $Log -Append -Encoding utf8
  Start-Sleep -Seconds 15
}
"done" | Out-File $Log -Append -Encoding utf8
