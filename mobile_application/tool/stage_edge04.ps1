# Seed ONLY the optional model directory of an already-installed APK.
# Requires one authorized Android device. Never uninstall, clear storage or change preferences.
param([string]$Bundle = "$PSScriptRoot\..\..\emotion_training\edge\.work\bundle")
$ErrorActionPreference = 'Stop'
$app = 'com.sysmentalhealth.solace_mobile'
$folder = "/sdcard/Android/data/$app/files/edge04-usb"
$manifest = Get-Content -LiteralPath "$PSScriptRoot\..\assets\edge04.json" -Raw | ConvertFrom-Json
$adb = (Get-Command adb -CommandType Application).Source
$items = $manifest.assets.PSObject.Properties
foreach ($item in $items) {
    if ($item.Name -notmatch '^[A-Za-z0-9_-][A-Za-z0-9._-]+$') { throw 'Unexpected asset name' }
    $file = Join-Path $Bundle $item.Name
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ne $item.Value.sha256) {
        throw "Invalid local asset $file"
    }
}
& $adb shell mkdir -p $folder
if ($LASTEXITCODE) { throw 'A connected authorized device with Solace installed is required.' }
foreach ($item in $items) {
    $file = Join-Path $Bundle $item.Name
    $dest = "$folder/$($item.Name)"
    & $adb push $file "$dest.usb"
    if ($LASTEXITCODE) { throw "Transfer failed for $dest" }
    $hash = & $adb shell sha256sum "$dest.usb"
    if ($LASTEXITCODE -or ($hash -split '\s+')[0] -ne $item.Value.sha256) { throw "Device hash mismatch for $dest" }
    & $adb shell mv "$dest.usb" $dest
    if ($LASTEXITCODE) { throw "Cannot activate $dest" }
}
Write-Output 'Files verified. Reopen Solace and enable Offline emotion readings in Permissions & privacy.'
