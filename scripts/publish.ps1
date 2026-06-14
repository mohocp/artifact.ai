#requires -version 5.1
# artifact.ai publish helper for Windows PowerShell. Mirrors publish.sh.
#   .\publish.ps1 <dir-or-file> [-Slug s] [-ApiKey k] [-Title t] [-Desc d] [-Spa] [-Ttl n]
#   .\publish.ps1 claim <slug> [-Token TOKEN]
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$BASE = if ($env:ARTIFACT_BASE_URL) { $env:ARTIFACT_BASE_URL.TrimEnd('/') } else { "https://dataecho.ai" }
$UA = "artifact-skill/1.2 publish.ps1"

function Fail($m) { Write-Error "publish.ps1: $m"; exit 1 }

function Resolve-Key($flag) {
  if ($flag) { return $flag }
  if ($env:ARTIFACT_API_KEY) { return $env:ARTIFACT_API_KEY.Trim() }
  $c = Join-Path $HOME ".artifact/credentials"
  if (Test-Path $c) { $v = (Get-Content $c -Raw).Trim(); if ($v) { return $v } }
  return $null
}

function Api($method, $url, $body, $key) {
  $headers = @{ "User-Agent" = $UA }
  if ($key) { $headers["Authorization"] = "Bearer $key" }
  try {
    if ($null -ne $body) {
      return Invoke-RestMethod -Method $method -Uri $url -Headers $headers -ContentType "application/json" -Body ($body | ConvertTo-Json -Depth 8)
    }
    return Invoke-RestMethod -Method $method -Uri $url -Headers $headers
  } catch {
    $msg = $_.ErrorDetails.Message
    if (-not $msg -and $_.Exception.Response) {
      $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $msg = $sr.ReadToEnd()
    }
    Fail "$method $url -> $msg"
  }
}

function Guess-ContentType($path) {
  switch -regex ($path.ToLower()) {
    '\.html?$' { 'text/html; charset=utf-8'; break }
    '\.css$'   { 'text/css; charset=utf-8'; break }
    '\.m?js$'  { 'text/javascript; charset=utf-8'; break }
    '\.json$'  { 'application/json; charset=utf-8'; break }
    '\.svg$'   { 'image/svg+xml'; break }
    '\.png$'   { 'image/png'; break }
    '\.jpe?g$' { 'image/jpeg'; break }
    '\.gif$'   { 'image/gif'; break }
    '\.webp$'  { 'image/webp'; break }
    '\.ico$'   { 'image/x-icon'; break }
    '\.pdf$'   { 'application/pdf'; break }
    '\.txt$'   { 'text/plain; charset=utf-8'; break }
    '\.md$'    { 'text/markdown; charset=utf-8'; break }
    '\.woff2?$'{ 'font/woff2'; break }
    '\.mp4$'   { 'video/mp4'; break }
    default    { 'application/octet-stream' }
  }
}

function Claims-Path($slug) { Join-Path $HOME ".artifact/claims/$slug.json" }

function Do-Claim($claimArgs) {
  $slug = $null; $token = $null; $apiKey = $null
  for ($i = 0; $i -lt $claimArgs.Count; $i++) {
    switch ($claimArgs[$i]) {
      "-Token"   { $i++; $token = $claimArgs[$i] }
      "--token"  { $i++; $token = $claimArgs[$i] }
      "-ApiKey"  { $i++; $apiKey = $claimArgs[$i] }
      "--api-key"{ $i++; $apiKey = $claimArgs[$i] }
      default    { if (-not $slug) { $slug = $claimArgs[$i] } }
    }
  }
  if (-not $slug) { Fail "usage: publish.ps1 claim <slug> [-Token TOKEN]" }
  $key = Resolve-Key $apiKey
  if (-not $key) { Fail "claim needs an API key - sign in first and save it to ~/.artifact/credentials" }
  if (-not $token) {
    $cf = Claims-Path $slug
    if (Test-Path $cf) { $token = (Get-Content $cf -Raw | ConvertFrom-Json).claimToken }
  }
  if (-not $token) { Fail "no claimToken for $slug: pass -Token or have ~/.artifact/claims/$slug.json" }
  Api POST "$BASE/api/v1/publish/$slug/claim" @{ claimToken = $token } $key | Out-Null
  $hostName = ($BASE -replace '^https?://', '')
  Write-Host "claimed: https://$slug.$hostName/ is now permanent under your account"
  Remove-Item (Claims-Path $slug) -ErrorAction SilentlyContinue
}

# ---------------- main ----------------
if ($args.Count -ge 1 -and $args[0] -eq "claim") { Do-Claim ($args[1..($args.Count - 1)]); exit 0 }

$target = $null; $slug = $null; $apiKey = $null; $client = $null; $title = $null; $desc = $null; $spa = $false; $ttl = $null
for ($i = 0; $i -lt $args.Count; $i++) {
  switch ($args[$i]) {
    "-Slug"    { $i++; $slug = $args[$i] }
    "--slug"   { $i++; $slug = $args[$i] }
    "-ApiKey"  { $i++; $apiKey = $args[$i] }
    "--api-key"{ $i++; $apiKey = $args[$i] }
    "-Client"  { $i++; $client = $args[$i] }
    "--client" { $i++; $client = $args[$i] }
    "-Title"   { $i++; $title = $args[$i] }
    "--title"  { $i++; $title = $args[$i] }
    "-Desc"    { $i++; $desc = $args[$i] }
    "--desc"   { $i++; $desc = $args[$i] }
    "-Ttl"     { $i++; $ttl = [int]$args[$i] }
    "--ttl"    { $i++; $ttl = [int]$args[$i] }
    "-Spa"     { $spa = $true }
    "--spa"    { $spa = $true }
    default    { if (-not $target) { $target = $args[$i] } }
  }
}
if (-not $target) { Fail "usage: publish.ps1 <dir-or-file> [-Slug s] [-ApiKey k] ...  |  publish.ps1 claim <slug>" }
$key = Resolve-Key $apiKey

$skipDirs = @(".git", "node_modules", "__pycache__", ".next")
$items = @()
if (Test-Path $target -PathType Leaf) {
  $f = Get-Item $target
  $items += [pscustomobject]@{ rel = $f.Name; full = $f.FullName }
} elseif (Test-Path $target -PathType Container) {
  $root = (Resolve-Path $target).Path
  Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/'
    $segs = $rel -split '/'
    $skip = ($_.Name -eq ".DS_Store") -or ($segs | Where-Object { $skipDirs -contains $_ })
    if (-not $skip) { $items += [pscustomobject]@{ rel = $rel; full = $_.FullName } }
  }
} else { Fail "$target not found" }
if ($items.Count -eq 0) { Fail "no files to publish" }

$manifest = @()
$byPath = @{}
foreach ($it in $items) {
  $size = (Get-Item -LiteralPath $it.full).Length
  $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $it.full).Hash.ToLower()
  $manifest += @{ path = $it.rel; size = $size; contentType = (Guess-ContentType $it.rel); hash = $hash }
  $byPath[$it.rel] = $it.full
}

$body = @{ files = $manifest }
$viewer = @{}
if ($title) { $viewer.title = $title }
if ($desc) { $viewer.description = $desc }
if ($viewer.Count) { $body.viewer = $viewer }
if ($spa) { $body.spaMode = $true }
if ($ttl) { $body.ttlSeconds = $ttl }

if ($slug) {
  if (-not $key) { $cf = Claims-Path $slug; if (Test-Path $cf) { $body.claimToken = (Get-Content $cf -Raw | ConvertFrom-Json).claimToken } }
  $created = Api PUT "$BASE/api/v1/publish/$slug" $body $key
} else {
  $created = Api POST "$BASE/api/v1/publish" $body $key
}

$up = $created.upload
Write-Host "site: $($created.slug)  ($($up.uploads.Count) to upload, $($up.skipped.Count) unchanged)"
foreach ($u in $up.uploads) {
  $ct = $u.headers."Content-Type"
  Invoke-WebRequest -Method Put -Uri $u.url -InFile $byPath[$u.path] -ContentType $ct -Headers @{ "User-Agent" = $UA } -UseBasicParsing | Out-Null
  Write-Host "  uploaded $($u.path)"
}
$finBody = @{ versionId = $up.versionId }
if ($created.anonymous -and $body.claimToken) { $finBody.claimToken = $body.claimToken }
$fin = Api POST $up.finalizeUrl $finBody $key

if ($created.kind -eq "app" -or $fin.kind -eq "app") {
  Write-Host ""
  Write-Host "building container app $($created.slug) (Dockerfile detected)..."
  $deadline = (Get-Date).AddSeconds(600); $last = $null
  while ((Get-Date) -lt $deadline) {
    $st = Api GET "$BASE/api/v1/publish/$($created.slug)/app?logs=0" $null $key
    $s = $st.app.status
    if ($s -ne $last) { Write-Host "  status: $s"; $last = $s }
    if ($s -eq "live") { Write-Host ""; Write-Host "OK app live: $($fin.siteUrl)"; exit 0 }
    if ($s -eq "failed") { Fail "build failed: $($st.app.error)" }
    Start-Sleep -Seconds 3
  }
  Write-Host "  still building - check later: $BASE/api/v1/publish/$($created.slug)/app"
  exit 0
}

Write-Host ""
Write-Host "OK live: $($fin.siteUrl)"
if ($created.anonymous) {
  $dir = Join-Path $HOME ".artifact/claims"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  @{ slug = $created.slug; siteUrl = $fin.siteUrl; claimToken = $created.claimToken; claimUrl = $created.claimUrl; expiresAt = $created.expiresAt } | ConvertTo-Json | Set-Content -LiteralPath (Claims-Path $created.slug)
  Write-Host "anonymous - expires $($created.expiresAt)"
  Write-Host "  claim to keep: $($created.claimUrl)"
  Write-Host "  after sign-in:  .\publish.ps1 claim $($created.slug)"
}
