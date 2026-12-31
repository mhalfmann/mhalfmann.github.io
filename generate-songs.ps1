# Scans Assets/Songs/<category>/*.mp3 and Assets/Songs/<category>/<album>/*.mp3, writes songs.json + Javascript/songs-data.js
# Run after adding songs:  powershell -File .\generate-songs.ps1

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$songsDir = Join-Path $root "Assets\Songs"
$outFile = Join-Path $root "songs.json"
$outJs = Join-Path $root "Javascript\songs-data.js"

# Optional: nicer display names, folder name = title
$categoryTitles = @{
}

# GitHub rejects files over 100 MB
$maxBytes = 100MB

# Returns the frames of the mp3's ID3v2.3/2.4 tag as objects with id and data
function Get-Id3Frames($path) {
  $reader = New-Object System.IO.BinaryReader([System.IO.File]::OpenRead($path))
  try {
    $head = $reader.ReadBytes(10)
    if ($head.Length -lt 10 -or [Text.Encoding]::ASCII.GetString($head, 0, 3) -ne "ID3") { return }
    $version = $head[3]
    if ($version -ne 3 -and $version -ne 4) { return }
    $size = ([int]$head[6] -shl 21) + ([int]$head[7] -shl 14) + ([int]$head[8] -shl 7) + $head[9]
    $tag = $reader.ReadBytes($size)
  } finally {
    $reader.Close()
  }

  $bits = if ($version -eq 4) { 7 } else { 8 }
  $pos = 0
  while ($pos + 10 -le $tag.Length -and $tag[$pos] -ne 0) {
    $id = [Text.Encoding]::ASCII.GetString($tag, $pos, 4)
    $len = 0
    for ($i = 4; $i -lt 8; $i++) { $len = ($len -shl $bits) + $tag[$pos + $i] }
    $start = $pos + 10
    $pos = $start + $len
    if ($len -le 0 -or $pos -gt $tag.Length) { return }
    $data = New-Object byte[] $len
    [Array]::Copy($tag, $start, $data, 0, $len)
    [pscustomobject]@{ id = $id; data = $data }
  }
}

# Comment from the tag (shown as credits), "" if there is none
function Get-Mp3Comment($frames) {
  foreach ($frame in $frames) {
    if ($frame.id -ne "COMM" -and $frame.id -ne "TXXX") { continue }
    $data = $frame.data

    # COMM: encoding, language (3 bytes), description, text. TXXX: encoding, description, text
    $skip = if ($frame.id -eq "COMM") { 4 } else { 1 }
    if ($data.Length -le $skip) { continue }
    $encoding = switch ($data[0]) {
      0 { [Text.Encoding]::GetEncoding(28591) }
      1 { if ($data[$skip] -eq 0xFE) { [Text.Encoding]::BigEndianUnicode } else { [Text.Encoding]::Unicode } }
      2 { [Text.Encoding]::BigEndianUnicode }
      default { [Text.Encoding]::UTF8 }
    }
    $text = $encoding.GetString($data, $skip, $data.Length - $skip).Replace([string][char]0xFEFF, "")
    $description, $value = $text.Split([char[]]@([char]0), 2)
    $wanted = if ($frame.id -eq "COMM") { "" } else { "comment" }
    if ($value -and $description -eq $wanted) { return $value.Trim([char]0, [char]32, [char]13, [char]10) }
  }
  return ""
}

# Returns the file name of the album cover, "" if there is none.
# Your own cover.jpg/png/webp wins. Otherwise the picture embedded in the mp3s is saved as
# cover-auto.jpg/png, which is rewritten on every run so that it follows changes in the mp3s.
function Get-AlbumCover($dir) {
  foreach ($name in @("cover.jpg", "cover.jpeg", "cover.png", "cover.webp")) {
    if (Test-Path -LiteralPath (Join-Path $dir $name)) { return $name }
  }
  $files = Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Extension -eq ".mp3" } | Sort-Object Name
  foreach ($file in $files) {
    foreach ($frame in (Get-Id3Frames $file.FullName)) {
      if ($frame.id -ne "APIC") { continue }
      # APIC: encoding, mime type + 0, picture type, description + 0 (two bytes for UTF-16), image
      $data = $frame.data
      $i = [Array]::IndexOf($data, [byte]0, 1) + 2
      if ($data[0] -eq 1 -or $data[0] -eq 2) {
        while ($i + 1 -lt $data.Length -and ($data[$i] -ne 0 -or $data[$i + 1] -ne 0)) { $i += 2 }
        $i += 2
      } else {
        while ($i -lt $data.Length -and $data[$i] -ne 0) { $i++ }
        $i += 1
      }
      if ($i + 4 -ge $data.Length) { continue }
      $name = if ($data[$i] -eq 0xFF -and $data[$i + 1] -eq 0xD8) { "cover-auto.jpg" }
        elseif ($data[$i] -eq 0x89 -and $data[$i + 1] -eq 0x50) { "cover-auto.png" }
        else { continue }
      $image = New-Object byte[] ($data.Length - $i)
      [Array]::Copy($data, $i, $image, 0, $image.Length)
      [System.IO.File]::WriteAllBytes((Join-Path $dir $name), $image)
      return $name
    }
  }
  return ""
}

# Lists the mp3 files directly in one folder
function Get-Songs($dir, $url, $album) {
  $cover = if ($album) { Get-AlbumCover $dir } else { "" }
  Get-ChildItem -LiteralPath $dir -File |
    Where-Object { $_.Extension -eq ".mp3" } |
    Sort-Object Name |
    ForEach-Object {
      if ($_.Length -gt $maxBytes) {
        Write-Warning "$($_.FullName) is larger than 100 MB, GitHub will reject it"
      }
      [pscustomobject][ordered]@{
        # Escaped so that spaces, umlauts, # and % work in the URL
        src     = "$url/" + [Uri]::EscapeDataString($_.Name)
        title   = $_.BaseName
        album   = $album
        cover   = if ($cover) { "$url/$cover" } else { "" }
        credits = Get-Mp3Comment (Get-Id3Frames $_.FullName)
      }
    }
}

$categories = @()
Get-ChildItem -LiteralPath $songsDir -Directory | Sort-Object Name | ForEach-Object {
  $folder = $_.Name
  $songs = @(Get-Songs $_.FullName "./Assets/Songs/$([Uri]::EscapeDataString($folder))" "")
  Get-ChildItem -LiteralPath $_.FullName -Directory | Sort-Object Name | ForEach-Object {
    $songs += @(Get-Songs $_.FullName "./Assets/Songs/$([Uri]::EscapeDataString($folder))/$([Uri]::EscapeDataString($_.Name))" $_.Name)
    if (Get-ChildItem -LiteralPath $_.FullName -Directory) {
      Write-Warning "Folders inside $folder/$($_.Name) are ignored, only category/album is supported"
    }
  }

  if (-not $songs.Count) {
    Write-Warning "Skipping $folder (no mp3 files)"
    return
  }

  $category = [ordered]@{
    id    = $folder
    title = if ($categoryTitles.ContainsKey($folder)) { $categoryTitles[$folder] } else { $folder }
    songs = $songs
  }
  $categories += [pscustomobject]$category
}

$loose = @(Get-ChildItem -LiteralPath $songsDir -File | Where-Object { $_.Extension -eq ".mp3" })
if ($loose.Count) {
  Write-Warning "$($loose.Count) mp3 file(s) directly in Assets/Songs are ignored, move them into a category folder"
}

$payload = [ordered]@{
  generated  = (Get-Date).ToString("o")
  categories = $categories
}

$json = $payload | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($outFile, $json, [System.Text.UTF8Encoding]::new($false))
$js = "window.SONGS_CATALOG = " + $json + ";" + [Environment]::NewLine
[System.IO.File]::WriteAllText($outJs, $js, [System.Text.UTF8Encoding]::new($false))
Write-Host "Wrote $(($categories | ForEach-Object { $_.songs.Count } | Measure-Object -Sum).Sum) songs in $($categories.Count) categories to $outFile"
