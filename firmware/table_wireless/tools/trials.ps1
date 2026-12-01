param([string]$Port = "COM6", [string[]]$Targets, [string]$Log)
$sp = New-Object System.IO.Ports.SerialPort $Port, 115200
$sp.DtrEnable = $false; $sp.RtsEnable = $false
$sp.Open(); Start-Sleep -Milliseconds 300; $null = $sp.ReadExisting()
$sp.WriteLine("debug on"); Start-Sleep -Milliseconds 200; $null = $sp.ReadExisting()
"" | Out-File $Log -Encoding utf8
$summary = @()
foreach ($t in $Targets) {
  $t0 = Get-Date
  $sp.WriteLine("goto $t")
  $buf = ""
  $end = (Get-Date).AddSeconds(130)
  while ((Get-Date) -lt $end) {
    Start-Sleep -Milliseconds 300
    $buf += $sp.ReadExisting()
    if ($buf -match '\(model:') { Start-Sleep -Milliseconds 300; $buf += $sp.ReadExisting(); break }   # goFinish line
  }
  $secs = [int]((Get-Date) - $t0).TotalSeconds
  $lines = ($buf -split "`n") | Where-Object { $_ -match '\[goto\]|unknown segments' } | ForEach-Object { $_.Trim() }
  "=== target $t ($secs s)" | Out-File $Log -Append -Encoding utf8
  $lines | Out-File $Log -Append -Encoding utf8
  $final = ($lines | Where-Object { $_ -match '\(model:' } | Select-Object -Last 1) -replace '\s+\(model.*', '' -replace '\[goto\] ', ''
  $taps = ($lines | Where-Object { $_ -match ' tap \d' }).Count
  $holds = ($lines | Where-Object { $_ -match 'release at' }).Count
  $summary += "{0,6}  ->  {1,-22} holds {2}  taps {3,2}  {4,3}s" -f $t, $final, $holds, $taps, $secs
  Start-Sleep -Seconds 2
}
$sp.WriteLine("debug off"); $sp.Close()
$summary
