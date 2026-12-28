@echo off
setlocal DisableDelayedExpansion
rem SPDX-License-Identifier: MIT
rem Register the extracted applications for this user, or in a folder supplied on the command line.
set "BL_ROOT=%~dp0"
set "BL_SHORTCUTS=%~1"
powershell.exe -NoProfile -NonInteractive -Command ^
  "$ErrorActionPreference = 'Stop';" ^
  "$shell = New-Object -ComObject WScript.Shell;" ^
  "$folders = @($env:BL_SHORTCUTS);" ^
  "if (!$env:BL_SHORTCUTS) { $folders = @($shell.SpecialFolders.Item('Programs'), $shell.SpecialFolders.Item('Desktop')) };" ^
  "function Register($name, $target) {" ^
  "  foreach ($folder in $folders) {" ^
  "    $path = Join-Path $folder ($name + '.lnk');" ^
  "    $link = $shell.CreateShortcut($path);" ^
  "    $link.TargetPath = $target; $link.Arguments = '';" ^
  "    $link.WorkingDirectory = $env:BL_ROOT; $link.IconLocation = $target + ',0';" ^
  "    $link.Save(); Write-Host Registered $path;" ^
  "  }" ^
  "};" ^
  "if (Test-Path -LiteralPath (Join-Path $env:BL_ROOT 'bin')) {" ^
  "  foreach ($app in 'Designer','Player') {" ^
  "    $exe = Join-Path $env:BL_ROOT ('bin\bluelava-' + $app.ToLowerInvariant() + '.exe');" ^
  "    if (Test-Path -LiteralPath $exe) { Register ('Blue Lava ' + $app) $exe }" ^
  "  }" ^
  "} else {" ^
  "  $game = @(Get-ChildItem -LiteralPath $env:BL_ROOT -File -Filter '*.exe');" ^
  "  if ($game.Count -ne 1) { throw 'Expected one game executable in the bundle.' };" ^
  "  Register ($game[0].BaseName) ($game[0].FullName)" ^
  "}"
exit /b %errorlevel%
