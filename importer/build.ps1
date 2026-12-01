# Builds "DMC5 Audio Importer.exe" from this folder's source. Run in PowerShell from the importer folder:
#   powershell -ExecutionPolicy Bypass -File build.ps1
# Needs Python 3.13 (python.org, with "tcl/tk" ticked). Output: dist\DMC5 Audio Importer.exe
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

# 1. isolated Python environment with pinned packages
python -m venv .venv
.\.venv\Scripts\python -m pip install --upgrade pip
.\.venv\Scripts\python -m pip install -r requirements.txt

# 2. vgmstream r2168 (open-source audio decoder, bundled into the exe) from its official GitHub release
if (-not (Test-Path vgmstream\vgmstream-cli.exe)) {
    Invoke-WebRequest "https://github.com/vgmstream/vgmstream/releases/download/r2168/vgmstream-win64.zip" -OutFile vgmstream-win64.zip
    Expand-Archive vgmstream-win64.zip -DestinationPath vgmstream -Force
    Remove-Item vgmstream-win64.zip
}

# 3. one-file windowed exe
.\.venv\Scripts\python -m PyInstaller --noconfirm --onefile --windowed --name "DMC5 Audio Importer" `
    --add-data "vgmstream;vgmstream" dmc5_importer.py
Write-Host "Built: $PSScriptRoot\dist\DMC5 Audio Importer.exe"
