<#
Start the Solace emotion service on 127.0.0.1:8766 (or just check its files with -CheckOnly).

Paths come from local.env next to this script (copy local.env.example). Trained heads default to .\artifacts.
  .\start_emotion_service.ps1              voice + text
  .\start_emotion_service.ps1 -Face        also the server-side camera model
  .\start_emotion_service.ps1 -CheckOnly   verify models and trained heads (sha256), then exit
Health once loaded (about 50 s): http://127.0.0.1:8766/healthz
#>
param([switch]$Face, [switch]$CheckOnly, [int]$Port = 8766)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$envFile = Join-Path $here 'local.env'
if (Test-Path $envFile) {
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.+?)\s*$') {
            if (-not [Environment]::GetEnvironmentVariable($Matches[1])) { Set-Item "env:$($Matches[1])" $Matches[2] }
        }
    }
}
$py = $env:SOLACE_EMOTION_PYTHON
if (-not $py) { $py = if (Test-Path "$here\.venv\Scripts\python.exe") { "$here\.venv\Scripts\python.exe" } else { 'python' } }
if (-not $env:SOLACE_EMOTION_ARTIFACTS_DIR) { $env:SOLACE_EMOTION_ARTIFACTS_DIR = Join-Path $here 'artifacts' }
$env:EMOTION_FACE = if ($Face) { '1' } else { '0' }
Write-Host "python    $py"
Write-Host "models    $env:SOLACE_EMOTION_MODELS_DIR"
Write-Host "artifacts $env:SOLACE_EMOTION_ARTIFACTS_DIR"
Push-Location $here
try {
    $check = @('check_assets.py', '--verify-hashes')
    if ($Face) { $check += '--face' }
    & $py @check
    if ($LASTEXITCODE -ne 0) {
        throw "Emotion files missing or changed (listed above). Fix local.env, or retrain/export the heads (README 'Retraining')."
    }
    if ($CheckOnly) { return }
    & $py -m uvicorn emotion_api:app --host 127.0.0.1 --port $Port
} finally {
    Pop-Location
}
