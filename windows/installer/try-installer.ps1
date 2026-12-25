# Installs, tries and removes SecondScreen on a throwaway Windows computer, such as GitHub's.
# Don't run it on a PC that someone uses: it makes Windows trust the driver's publisher without asking.
param([Parameter(Mandatory)][string]$Setup)
$ErrorActionPreference = 'Stop'
$folder = "$env:ProgramFiles\SecondScreen"
$problems = 0
function Check($name, $isRight) {
	Write-Host ("{0}  {1}" -f $(if ($isRight) { 'OK    ' } else { 'FAILED' }), $name)
	if (-not $isRight) { $script:problems++ }
}
function Run($file, $arguments) {
	$process = Start-Process $file $arguments -PassThru
	if (-not $process.WaitForExit(120000)) { $process.Kill(); return 'no answer' }
	$process.ExitCode
}
function Get-Extra { Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object FriendlyName -eq 'Virtual Display Driver' }

$publisher = (Get-AuthenticodeSignature "$PSScriptRoot\display\mttvdd.cat")
Write-Host "Driver signed by $($publisher.SignerCertificate.Subject): $($publisher.Status)"
Check 'the driver has a valid signature' ($publisher.Status -eq 'Valid')
$trusted = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPublisher', 'LocalMachine')
$trusted.Open('ReadWrite'); $trusted.Add($publisher.SignerCertificate); $trusted.Close()

$code = Run $Setup '/S'
Check "installing (code $code)" ($code -in 0, 3010)
$device = Get-Extra
$device | Format-List FriendlyName, Status, Problem, InstanceId | Out-String | Write-Host
Check 'one extra display, which works' (@($device).Count -eq 1 -and $device.Status -eq 'OK')
Check 'the installer knows that the driver is its own' (Test-Path "$folder\driver-installed")
Check 'the entry in Windows settings' (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\SecondScreen')

# As if the person had put the extra screen to the left of the main one before.
$place = "$env:APPDATA\SecondScreen\extra-screen.json"
$null = New-Item -Force -ItemType Directory (Split-Path $place)
Set-Content -Encoding Ascii $place '{"x":-2360,"y":0}'
$check = Start-Process "$folder\SecondScreen.exe" '-check', '-show', 'extend' -PassThru -RedirectStandardOutput check.txt -RedirectStandardError errors.txt
Start-Sleep 5
$screens = powershell -NoProfile -Command {
	# Without this, Windows gives scaled sizes.
	$user32 = Add-Type -PassThru -Name User32 -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);'
	$null = $user32::SetThreadDpiAwarenessContext([IntPtr](-4))
	Add-Type -AssemblyName System.Windows.Forms
	[Windows.Forms.Screen]::AllScreens | ForEach-Object { "$($_.Bounds)" }
}
Write-Host "Screens while in use: $screens"
if (-not $check.WaitForExit(90000)) { $check.Kill() }
$text = Get-Content check.txt, errors.txt -Raw
Write-Host $text
Check 'the extra screen is off until it is used' ("$text" -match 'extra screen is off, then is on')
Check 'it has the size of the iPad' ("$screens" -match 'Width=2360,Height=1640')
Check 'it is where it was before' ("$screens" -match 'X=-2360,Y=0,Width=2360')
Check 'its place is remembered' ((Get-Content $place -Raw) -match '"x":-2360')
Check 'it goes away afterwards' ("$text" -match 'At the end the extra screen is off')

Start-Process "$folder\SecondScreen.exe"
Start-Sleep 5
Check 'the program opens' (@(Get-Process SecondScreen -ErrorAction SilentlyContinue).Count -eq 1)
$code = Run $Setup '/S'
Check "installing again while it is open (code $code)" ($code -eq 0)
Check 'still one extra display' (@(Get-Extra).Count -eq 1)
Check 'the open program was ended' (-not (Get-Process SecondScreen -ErrorAction SilentlyContinue))

$code = Run "$folder\Uninstall.exe" "/S _?=$folder"
Check "uninstalling (code $code)" ($code -in 0, 3010)
Check 'no extra display is left' (@(Get-Extra | Where-Object Status -eq 'OK').Count -eq 0)
Check 'the driver is gone from Windows' (-not (Get-WindowsDriver -Online | Where-Object OriginalFileName -like '*mttvdd.inf'))
Check 'the program is gone' (-not (Test-Path "$folder\SecondScreen.exe"))
Check 'its registry entries are gone' (-not (Test-Path 'HKLM:\SOFTWARE\MikeTheTech') -and -not (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\SecondScreen'))
# Now as if someone else had installed the driver.
$code = Run $Setup '/S'
Remove-Item "$folder\driver-installed"
$code = Run $Setup '/S'
Check "installing on a PC that has the driver (code $code)" ($code -eq 0 -and -not (Test-Path "$folder\driver-installed"))
$code = Run "$folder\Uninstall.exe" "/S _?=$folder"
$device = Get-Extra
Check "uninstalling leaves that driver alone (code $code)" ($code -eq 0 -and @($device).Count -eq 1 -and $device.Status -eq 'OK')
Write-Host "$problems problems"
exit $problems
