# Verifie tous les charts avec helm lint (a lancer avant chaque push).
$ErrorActionPreference = "Stop"
Get-ChildItem charts -Directory | Where-Object { $_.Name -ne "fleetman-lib" } | ForEach-Object {
    helm dependency build $_.FullName | Out-Null
    helm lint $_.FullName
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
