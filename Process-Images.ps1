param(
    [string]$Folder = (Join-Path $PSScriptRoot 'new'),
    [string[]]$InputPaths,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_-]*$')][string]$Prefix = 'BOOK',
    [ValidateRange(1,10000)][int]$Size = 1200,
    [switch]$Preview
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$Folder = (Resolve-Path -LiteralPath $Folder).Path
$archive = Join-Path $PSScriptRoot '.intake/processed-originals'
$manifestPath = Join-Path $archive 'manifest.json'
$records = @()
if (Test-Path -LiteralPath $manifestPath) {
    $records = @(Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json)
}
$extensions = @('.jpg','.jpeg','.png','.bmp','.tif','.tiff','.heic','.heif')
$candidates = if ($InputPaths) { Get-Item -LiteralPath $InputPaths } else { Get-ChildItem -LiteralPath $Folder -File }
$files = @($candidates | Where-Object { $_.Extension.ToLowerInvariant() -in $extensions } |
    Sort-Object @{Expression={ [regex]::Replace($_.Name, '\d+', {param($m) $m.Value.PadLeft(12,'0')}) }})
# BOOK and MAG share the existing numeric sequence.
$highest = 0
foreach ($file in @(Get-ChildItem -LiteralPath $Folder -File) + $files) {
    if ($file.BaseName -match '^(?:BOOK|MAG|'+[regex]::Escape($Prefix)+')-(\d+)$') {
        $highest = [Math]::Max($highest, [int]$Matches[1])
    }
}
$encoder = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
$count = 0
foreach ($file in $files) {
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    if (@($records | Where-Object { $_.output -eq $file.FullName -and $_.hash -eq $hash }).Count) { continue }
    $previous = @($records | Where-Object { $_.originalHash -eq $hash -and (Test-Path -LiteralPath $_.output) })
    if ($previous.Count -and (Get-FileHash -LiteralPath $previous[-1].output -Algorithm SHA256).Hash -eq $previous[-1].hash) { continue }
    if ($file.BaseName -match '^(?:BOOK|MAG|'+[regex]::Escape($Prefix)+')-\d+$') {
        $name = $file.BaseName.ToUpperInvariant() + '.jpg'
    } else {
        do { $highest++; $name = "$Prefix-$highest.jpg" } while (Test-Path -LiteralPath (Join-Path $Folder $name))
    }
    $target = Join-Path $Folder $name
    if ($target -ine $file.FullName -and (Test-Path -LiteralPath $target)) {
        throw "Destination already exists: $target"
    }
    if ($Preview) { Write-Output "$($file.Name) -> $name (longest side: $Size px)"; continue }
    New-Item -ItemType Directory -Path $archive -Force | Out-Null
    $backup = Join-Path $archive ($hash + $file.Extension.ToLowerInvariant())
    if (!(Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $file.FullName -Destination $backup }
    $source = $null; $bitmap = $null; $graphics = $null; $parameters = $null
    $decoded = $null
    $temporary = Join-Path $Folder ([guid]::NewGuid().ToString() + '.tmp')
    try {
        $sourcePath = $file.FullName
        if ($file.Extension.ToLowerInvariant() -in @('.heic','.heif')) {
            $decoded = Join-Path $Folder ([guid]::NewGuid().ToString() + '.png')
            & node (Join-Path $PSScriptRoot 'scripts/decode-heic.cjs') $file.FullName $decoded $Size
            if ($LASTEXITCODE -ne 0) { throw "HEIC conversion failed: $($file.Name)" }
            $sourcePath = $decoded
        }
        $source = [System.Drawing.Image]::FromFile($sourcePath)
        if (274 -in $source.PropertyIdList) {
            $orientation = [BitConverter]::ToUInt16($source.GetPropertyItem(274).Value,0)
            $rotations = @{2=4;3=2;4=6;5=5;6=1;7=7;8=3}
            if ($rotations.ContainsKey([int]$orientation)) { $source.RotateFlip([System.Drawing.RotateFlipType]$rotations[[int]$orientation]) }
        }
        $scale = $Size / [double][Math]::Max($source.Width,$source.Height)
        $width = [Math]::Max(1,[int][Math]::Round($source.Width*$scale))
        $height = [Math]::Max(1,[int][Math]::Round($source.Height*$scale))
        $bitmap = [System.Drawing.Bitmap]::new($width,$height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.Clear([System.Drawing.Color]::White)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.DrawImage($source,0,0,$width,$height)
        $parameters = [System.Drawing.Imaging.EncoderParameters]::new(1)
        $parameters.Param[0] = [System.Drawing.Imaging.EncoderParameter]::new([System.Drawing.Imaging.Encoder]::Quality,[long]95)
        $bitmap.Save($temporary,$encoder,$parameters)
    } finally {
        if ($parameters) { $parameters.Dispose() }
        if ($graphics) { $graphics.Dispose() }
        if ($bitmap) { $bitmap.Dispose() }
        if ($source) { $source.Dispose() }
        if ($decoded -and (Test-Path -LiteralPath $decoded)) { Remove-Item -LiteralPath $decoded }
    }
    Move-Item -LiteralPath $temporary -Destination $target -Force
    if ($target -ine $file.FullName -and $file.DirectoryName -ieq $Folder) { Remove-Item -LiteralPath $file.FullName }
    $records = @($records | Where-Object { $_.output -ine $target }) + @([pscustomobject]@{
        output=$target; hash=(Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash; original=$backup; originalHash=$hash
    })
    $manifestTemp = "$manifestPath.tmp"
    ConvertTo-Json -InputObject @($records) -Depth 4 | Set-Content -LiteralPath $manifestTemp -Encoding UTF8
    Move-Item -LiteralPath $manifestTemp -Destination $manifestPath -Force
    $count++
    Write-Output "$($file.Name) -> $name (${width}x${height})"
}
Write-Output "Done. Processed: $count"
