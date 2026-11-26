param(
  [int]$MinimumLevel = 1,
  [int]$MaximumLevel = 60,
  [int]$ChunkIndex = 0,
  [int]$ChunkSize = 100
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$dataPath = Join-Path $root "offline\route_template_data.json"
$tracePath = Join-Path $root ("offline\rolling_route_chunk_{0:D3}.json" -f ($ChunkIndex + 1))

Push-Location $root
try {
  Write-Host "Exporting quest data (levels $MinimumLevel-$MaximumLevel)..."
  & lua offline\dump_route_data.lua $dataPath $MinimumLevel $MaximumLevel false false
  if ($LASTEXITCODE -ne 0) { throw "Quest data export failed." }

  Write-Host "Building route chunk $($ChunkIndex + 1)..."
  & python offline\rolling_route_solver.py $dataPath $tracePath $ChunkIndex $ChunkSize
  if ($LASTEXITCODE -ne 0) { throw "Rolling route generation failed." }

  Write-Host "Done. Refresh the visualizer if it does not update automatically."
} finally {
  Pop-Location
}
