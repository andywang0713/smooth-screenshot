$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$folder = Join-Path $root 'tessdata'
New-Item -ItemType Directory -Force $folder | Out-Null

$models = @{
    eng = '7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2'
    chi_sim = 'a5fcb6f0db1e1d6d8522f39db4e848f05984669172e584e8d76b6b3141e1f730'
}
foreach ($name in $models.Keys) {
    $target = Join-Path $folder "$name.traineddata"
    if ([IO.File]::Exists($target) -and (Get-FileHash $target -Algorithm SHA256).Hash -eq $models[$name]) { continue }
    $temporary = "$target.download"
    try {
        Invoke-WebRequest -Uri "https://cdn.jsdelivr.net/gh/tesseract-ocr/tessdata_fast@4.1.0/$name.traineddata" -OutFile $temporary
        if ((Get-FileHash $temporary -Algorithm SHA256).Hash -ne $models[$name]) {
            throw "OCR model checksum mismatch ($name)."
        }
        Move-Item -LiteralPath $temporary -Destination $target -Force
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}
