# Scans Assets/Songs/<category>/*.mp3 and writes songs.json + Javascript/songs-data.js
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

# Reads the comment from the mp3's ID3v2.3/2.4 tag (shown as credits), "" if there is none
function Get-Mp3Comment($path) {
  $reader = New-Object System.IO.BinaryReader([System.IO.File]::OpenRead($path))
  try {
    $head = $reader.ReadBytes(10)
    if ($head.Length -lt 10 -or [Text.Encoding]::ASCII.GetString($head, 0, 3) -ne "ID3") { return "" }
    $version = $head[3]
    if ($version -ne 3 -and $version -ne 4) { return "" }
    $size = ([int]$head[6] -shl 21) + ([int]$head[7] -shl 14) + ([int]$head[8] -shl 7) + $head[9]
    $tag = $reader.ReadBytes($size)
  } finally {
    $reader.Close()
  }

  $pos = 0
  while ($pos + 10 -le $tag.Length -and $tag[$pos] -ne 0) {
    $id = [Text.Encoding]::ASCII.GetString($tag, $pos, 4)
    $bits = if ($version -eq 4) { 7 } else { 8 }
    $len = 0
    for ($i = 4; $i -lt 8; $i++) { $len = ($len -shl $bits) + $tag[$pos + $i] }
    $start = $pos + 10
    $pos = $start + $len
    if ($len -le 0 -or $pos -gt $tag.Length) { break }
    if ($id -ne "COMM" -and $id -ne "TXXX") { continue }

    # COMM: encoding, language (3 bytes), description, text. TXXX: encoding, description, text
    $skip = if ($id -eq "COMM") { 4 } else { 1 }
    if ($len -le $skip) { continue }
    $encoding = switch ($tag[$start]) {
      0 { [Text.Encoding]::GetEncoding(28591) }
      1 { if ($tag[$start + $skip] -eq 0xFE) { [Text.Encoding]::BigEndianUnicode } else { [Text.Encoding]::Unicode } }
      2 { [Text.Encoding]::BigEndianUnicode }
      default { [Text.Encoding]::UTF8 }
    }
    $text = $encoding.GetString($tag, $start + $skip, $len - $skip).Replace([string][char]0xFEFF, "")
    $description, $value = $text.Split([char[]]@([char]0), 2)
    $wanted = if ($id -eq "COMM") { "" } else { "comment" }
    if ($value -and $description -eq $wanted) { return $value.Trim([char]0, [char]32, [char]13, [char]10) }
  }
  return ""
}

$categories = @()
Get-ChildItem -LiteralPath $songsDir -Directory | Sort-Object Name | ForEach-Object {
  $folder = $_.Name
  $files = Get-ChildItem -LiteralPath $_.FullName -File |
    Where-Object { $_.Extension -eq ".mp3" } |
    Sort-Object Name

  if (-not $files) {
    Write-Warning "Skipping $folder (no mp3 files)"
    return
  }

  $category = [ordered]@{
    id    = $folder
    title = if ($categoryTitles.ContainsKey($folder)) { $categoryTitles[$folder] } else { $folder }
    songs = @(
      $files | ForEach-Object {
        if ($_.Length -gt $maxBytes) {
          Write-Warning "$folder/$($_.Name) is larger than 100 MB, GitHub will reject it"
        }
        [ordered]@{
          # Escaped so that spaces, umlauts, # and % work in the URL
          src     = "./Assets/Songs/" + [Uri]::EscapeDataString($folder) + "/" + [Uri]::EscapeDataString($_.Name)
          title   = $_.BaseName
          credits = Get-Mp3Comment $_.FullName
        }
      }
    )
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
Write-Host "Wrote $($categories.Count) categories to $outFile"
