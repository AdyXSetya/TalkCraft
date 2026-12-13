# buat-shortcut.ps1 - membuat pintasan "TalkCraft" (ikon sendiri) di Desktop dan Start Menu.
# Jalankan dari folder aplikasi:  powershell -ExecutionPolicy Bypass -File .\buat-shortcut.ps1
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$ico  = Join-Path $root 'assets\icon\talkcraft.ico'
$bat  = Join-Path $root 'start.bat'
if (-not (Test-Path $bat)) { throw "start.bat tidak ditemukan di $root" }
$ws = New-Object -ComObject WScript.Shell
$targets = @(
  [Environment]::GetFolderPath('Desktop'),
  (Join-Path ([Environment]::GetFolderPath('Programs')) '')
)
foreach ($dir in $targets) {
  if (-not (Test-Path $dir)) { continue }
  $lnk = $ws.CreateShortcut((Join-Path $dir 'TalkCraft.lnk'))
  $lnk.TargetPath       = $bat
  $lnk.WorkingDirectory = $root
  $lnk.WindowStyle      = 7          # minimized: jendela konsol tidak mengganggu
  $lnk.Description      = 'TalkCraft - asisten suara lokal'
  if (Test-Path $ico) { $lnk.IconLocation = "$ico,0" }
  $lnk.Save()
  Write-Host "Pintasan dibuat: $dir\TalkCraft.lnk"
}
