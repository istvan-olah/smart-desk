param(
  [string]$Port = "COM5",
  [int]$Seconds = 5,
  [string[]]$Send = @()
)
# Opens the port without toggling DTR/RTS (so the ESP32 does not reset),
# sends each command, then prints everything received for $Seconds.
$sp = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
$sp.DtrEnable = $false
$sp.RtsEnable = $false
$sp.ReadTimeout = 200
$sp.NewLine = "`n"
$sp.Open()
try {
  Start-Sleep -Milliseconds 200
  $null = $sp.ReadExisting()
  foreach ($c in $Send) { $sp.WriteLine($c); Start-Sleep -Milliseconds 300 }
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) {
    $s = $sp.ReadExisting()
    if ($s) { Write-Output $s }
    Start-Sleep -Milliseconds 50
  }
} finally { $sp.Close() }
