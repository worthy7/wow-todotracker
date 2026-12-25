param(
  [double]$SecondsPerZone = 0,
  [int]$ParallelZones = 2,
  [ValidateSet("cp-sat", "bnb", "routing", "race")]
  [string]$Solver = "cp-sat",
  [string[]]$PriorityArea = @(),
  [string]$OnlyArea = ""
)

$ErrorActionPreference = "Stop"
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$catalogPath = Join-Path $env:TEMP (
  "tdt-zone-catalog-" + [guid]::NewGuid().ToString("N") + ".json"
)
$profilesPath = Join-Path $repositoryRoot "game\ZonePlanProfiles.lua"
$checkpointPath = Join-Path $PSScriptRoot "zone_plan_incumbents.json"

if ($SecondsPerZone -lt 0) {
  throw "SecondsPerZone must be zero (unlimited) or positive."
}
if ($ParallelZones -lt 1) {
  throw "ParallelZones must be at least one."
}

try {
  if (!(Test-Path -LiteralPath $checkpointPath) -and
      (Test-Path -LiteralPath $profilesPath)) {
    & lua (Join-Path $PSScriptRoot "export_zone_plan_profiles.lua") `
      $profilesPath $checkpointPath
    if ($LASTEXITCODE -ne 0) {
      throw "The existing Zone Plan profiles could not be loaded as incumbents."
    }
  }

  & lua (Join-Path $PSScriptRoot "dump_route_data.lua") `
    $catalogPath 1 60 true false true
  if ($LASTEXITCODE -ne 0) {
    throw "The shared quest-task catalog export failed."
  }

  $solverArguments = @(
    $catalogPath,
    $profilesPath,
    "--parallel-zones",
    [string]$ParallelZones,
    "--solver",
    $Solver,
    "--checkpoint",
    $checkpointPath
  )
  if ($SecondsPerZone -gt 0) {
    $secondsArgument = $SecondsPerZone.ToString(
      [Globalization.CultureInfo]::InvariantCulture
    )
    $solverArguments += @("--seconds-per-zone", $secondsArgument)
  }
  foreach ($area in $PriorityArea) {
    $solverArguments += @("--priority-area", $area)
  }
  if (![string]::IsNullOrWhiteSpace($OnlyArea)) {
    $solverArguments += @("--only-area", $OnlyArea)
  }
  & python (Join-Path $PSScriptRoot "zone_plan_ortools.py") @solverArguments
  if ($LASTEXITCODE -ne 0) {
    throw "The zone-plan optimization failed."
  }
}
finally {
  if (Test-Path -LiteralPath $catalogPath) {
    Remove-Item -LiteralPath $catalogPath -Force
  }
}
