[CmdletBinding()]
param([string]$Version = '0.1.2', [switch]$RunSmokeTest)

$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?$') { throw "Invalid version: $Version" }

$root = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'Get-OcrModels.ps1')
$project = Join-Path $root 'src/SmoothScreenshot.Windows/SmoothScreenshot.Windows.csproj'
$artifacts = Join-Path $root 'artifacts'
$publish = Join-Path $artifacts "SmoothScreenshot-v$Version-win-x64"
dotnet publish $project -c Release -r win-x64 --self-contained true -p:Version=$Version -p:DebugType=None -o $publish
if ($LASTEXITCODE -ne 0) { throw "dotnet publish exited with $LASTEXITCODE." }

$required = @('SmoothScreenshot.exe', 'Tesseract.dll', 'x64/tesseract50.dll', 'x64/leptonica-1.82.0.dll',
              'tessdata/eng.traineddata', 'tessdata/chi_sim.traineddata')
foreach ($file in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $publish $file))) { throw "Release file missing: $file" }
}
Copy-Item (Join-Path $root 'README.md'), (Join-Path (Split-Path -Parent $root) 'LICENSE'), (Join-Path $root 'THIRD-PARTY-NOTICES.md') -Destination $publish
Copy-Item (Join-Path $root 'licenses') -Destination $publish -Recurse -Force
$assets = Get-Content (Join-Path (Split-Path $project) 'obj/project.assets.json') -Raw | ConvertFrom-Json -AsHashtable
$frameworks = $assets.project.frameworks.Values
foreach ($pack in @('Microsoft.NETCore.App.Runtime.win-x64', 'Microsoft.WindowsDesktop.App.Runtime.win-x64')) {
    $dependency = $frameworks.downloadDependencies | Where-Object name -eq $pack | Select-Object -First 1
    if (-not $dependency -or $dependency.version -notmatch '^\[([^,]+),') { throw "Unable to locate license for $pack" }
    $version = $Matches[1].Trim()
    foreach ($cache in $assets.packageFolders.Keys) {
        $packPath = Join-Path $cache "$($pack.ToLowerInvariant())/$version"
        if (-not (Test-Path -LiteralPath $packPath)) { continue }
        $target = Join-Path $publish "licenses/$pack"
        New-Item -ItemType Directory -Force $target | Out-Null
        Get-ChildItem $packPath -File | Where-Object Name -Match '^(LICENSE|THIRD-PARTY-NOTICES)' | Copy-Item -Destination $target
        break
    }
}

if ($RunSmokeTest) {
    $process = Start-Process (Join-Path $publish 'SmoothScreenshot.exe') -ArgumentList '--self-test' -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Windows smoke test exited with $($process.ExitCode)." }
}

$zip = Join-Path $artifacts "SmoothScreenshot-v$Version-win-x64.zip"
$temporaryZip = "$zip.tmp"
if (Test-Path $temporaryZip) { Remove-Item $temporaryZip }
$archive = [IO.Compression.ZipFile]::Open($temporaryZip, [IO.Compression.ZipArchiveMode]::Create)
try {
    $folder = Split-Path $publish -Leaf
    foreach ($item in Get-ChildItem $publish -File -Recurse | Sort-Object FullName) {
        $relative = [IO.Path]::GetRelativePath($publish, $item.FullName).Replace('\', '/')
        $entry = $archive.CreateEntry("$folder/$relative", [IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
        $inputFile = [IO.File]::OpenRead($item.FullName)
        try {
            $outputFile = $entry.Open()
            try { $inputFile.CopyTo($outputFile) } finally { $outputFile.Dispose() }
        } finally { $inputFile.Dispose() }
    }
} finally {
    $archive.Dispose()
}
Move-Item $temporaryZip $zip -Force
$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $(Split-Path $zip -Leaf)" | Set-Content "$zip.sha256" -Encoding ascii
Write-Output $zip
