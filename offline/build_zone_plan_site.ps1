param(
  [string]$OutputDirectory = ""
)

$ErrorActionPreference = "Stop"
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$profilesPath = Join-Path $repositoryRoot "game\ZonePlanProfiles.lua"
$zoneQuestLevelDataPath = Join-Path $repositoryRoot "game\ZoneQuestLevelData.lua"
if (!(Test-Path -LiteralPath $profilesPath)) {
  throw "Zone-plan profiles are missing. Run offline\build_zone_plans.ps1 first."
}
if (!(Test-Path -LiteralPath $zoneQuestLevelDataPath)) {
  throw "Zone quest-level data is missing. Run offline\generate_zone_quest_level_data.lua first."
}

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
  $OutputDirectory = Join-Path $repositoryRoot "docs"
} else {
  $OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
}

$dataDirectory = Join-Path $OutputDirectory "data"
New-Item -ItemType Directory -Path $dataDirectory -Force | Out-Null

$plansPath = Join-Path $dataDirectory "zone-plans.json"
$geometryPath = Join-Path $dataDirectory "world-geometry.json"
$plansStagingPath = "$($plansPath).tmp"
$geometryStagingPath = "$($geometryPath).tmp"
& lua (Join-Path $PSScriptRoot "export_zone_plan_site.lua") `
  $profilesPath $zoneQuestLevelDataPath $plansStagingPath $geometryStagingPath
if ($LASTEXITCODE -ne 0) {
  throw "The static zone-plan data export failed."
}

function Publish-GeneratedFile([string]$StagedPath, [string]$DestinationPath) {
  if (!(Test-Path -LiteralPath $StagedPath)) {
    throw "The static data export did not produce $StagedPath."
  }
  if (Test-Path -LiteralPath $DestinationPath) {
    $backupPath = "$($DestinationPath).$([guid]::NewGuid().ToString('N')).bak"
    [IO.File]::Replace($StagedPath, $DestinationPath, $backupPath)
    if (Test-Path -LiteralPath $backupPath) {
      Remove-Item -LiteralPath $backupPath -Force
    }
  } else {
    [IO.File]::Move($StagedPath, $DestinationPath)
  }
}

Publish-GeneratedFile $plansStagingPath $plansPath
Publish-GeneratedFile $geometryStagingPath $geometryPath

$pagePath = Join-Path $PSScriptRoot "zone_plans.html"
$mapScriptPath = Join-Path $PSScriptRoot "route_map.js"
Copy-Item -LiteralPath $pagePath `
  -Destination (Join-Path $OutputDirectory "index.html") -Force
Copy-Item -LiteralPath $pagePath `
  -Destination (Join-Path $OutputDirectory "zone_plans.html") -Force
Copy-Item -LiteralPath $mapScriptPath `
  -Destination (Join-Path $OutputDirectory "route_map.js") -Force

Write-Host "Static zone-plan site written to $OutputDirectory"
