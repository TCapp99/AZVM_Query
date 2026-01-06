
<# 
.SYNOPSIS
  Export all Azure VM sizes available in a specific region to CSV, including useful capabilities.

.PARAMETER Region
  Azure region name (e.g., eastus, westeurope). Use values from az account list-locations.

.PARAMETER OutFile
  Path to the CSV output file.

.NOTES
  Requires Az.Accounts and Az.Compute modules.
  Tested with Az 11.x+. Sign in first or let the script prompt you.

.EXAMPLE
  .\Get-AzureVmSizesByRegion.ps1 -Region eastus -OutFile .\eastus-vm-sizes.csv
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$Region,

    [Parameter(Mandatory=$true)]
    [string]$OutFile
)

# Ensure Az modules are available
$requiredModules = @('Az.Accounts','Az.Compute')
foreach ($m in $requiredModules) {
    if (-not (Get-Module -ListAvailable -Name $m)) {
        Write-Host "Installing module $m..." -ForegroundColor Yellow
        Install-Module -Name $m -Scope CurrentUser -Force -AllowClobber
    }
}

Import-Module Az.Accounts -ErrorAction Stop
Import-Module Az.Compute  -ErrorAction Stop

# Sign in if needed
try {
    if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
} catch {
    Connect-AzAccount | Out-Null
}

# Validate region (optional but helpful)
$locations = (Get-AzLocation).Location
if ($Region -notin $locations) {
    throw "Region '$Region' is not recognized. Try one of: $($locations -join ', ')"
}

# --- Approach 1: Get-AzComputeResourceSku (richer metadata + capabilities) ---
# Filter to VM resource type and region
$skus = Get-AzComputeResourceSku `
    | Where-Object {
        $_.ResourceType -eq 'virtualMachines' -and
        ($_.Locations -contains $Region)
    }

# Helper: pull a capability value by name (e.g., 'vCPUs', 'MemoryGB')
function Get-CapVal {
    param($caps, [string]$name)
    $caps | Where-Object { $_.Name -eq $name } | Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue
}

# Helper: boolean capability (Y/N) when value is 'True'/'Supported'
function Get-YN {
    param($val)
    if ($null -eq $val) { return 'N' }
    if ($val -is [string]) {
        return (($val -match '^(true|supported)$')) ? 'Y' : 'N'
    }
    if ($val -is [boolean]) { return ($val ? 'Y' : 'N') }
    return 'N'
}

# Build report rows
$rows = foreach ($sku in $skus) {
    $caps = $sku.Capabilities

    # Common capability fields
    $vcpu          = Get-CapVal $caps 'vCPUs'
    $memGB         = Get-CapVal $caps 'MemoryGB'
    $premiumIO     = Get-YN     (Get-CapVal $caps 'PremiumIO')
    $anSupported   = Get-YN     (Get-CapVal $caps 'AcceleratedNetworking')
    $ephemeralOS   = Get-YN     (Get-CapVal $caps 'EphemeralOSDiskSupported')
    $gen           = Get-CapVal $caps 'HyperVGenerations'   # e.g., 'V1,V2'
    $diskType      = Get-CapVal $caps 'CachedDiskType'      # e.g., 'SSD'
    $maxDataDisks  = Get-CapVal $caps 'MaxDataDiskCount'
    $spotSupport   = Get-YN     (Get-CapVal $caps 'SpotEligible')
    $maxNICs       = Get-CapVal $caps 'MaxNetworkInterfaces'

    # Zones, restrictions, etc.
    $zones         = ($sku.LocationInfo | Where-Object {$_.Location -eq $Region} | 
                      Select-Object -ExpandProperty Zones -ErrorAction SilentlyContinue) -join ';'
    $restrictions  = ($sku.Restrictions | ForEach-Object {
                        "$($_.ReasonCode):$($_.Type)"
                      }) -join ';'

    # Series/family parsing (e.g., Standard_D4s_v5 → Series=D, Size=D4s_v5)
    $name = $sku.Name
    $series = $null
    if ($name -match '^([A-Za-z]+)') { $series = $Matches[1] }

    [pscustomobject]@{
        Region                  = $Region
        SkuName                 = $name
        VmSeries                = $series
        Family                  = $sku.Family
        Tier                    = $sku.Tier
        vCPUs                   = [int]($vcpu)
        MemoryGB                = [decimal]($memGB)
        MaxDataDiskCount        = [int]($maxDataDisks)
        MaxNetworkInterfaces    = [int]($maxNICs)
        PremiumIO               = $premiumIO
        AcceleratedNetworking   = $anSupported
        EphemeralOSDisk         = $ephemeralOS
        HyperVGenerations       = $gen
        CachedDiskType          = $diskType
        SpotEligible            = $spotSupport
        AvailabilityZones       = $zones
        Restrictions            = $restrictions
        LocationInfoCount       = ($sku.LocationInfo | Measure-Object).Count
        ApiType                 = 'ComputeResourceSku'
    }
}

# --- (Optional) Approach 2: Get-AzVMSize for cross-check / raw sizes ---
# Uncomment if you also want the simpler list from VMSize API merged in.
# $vmSizes = Get-AzVMSize -Location $Region
# $rows2 = $vmSizes | ForEach-Object {
#     [pscustomobject]@{
#         Region                  = $Region
#         SkuName                 = $_.Name
#         VmSeries                = ($_.Name -replace '^Standard_','' -replace '(_.*)$','' -replace '^([A-Za-z]+).*','$1')
#         Family                  = $null
#         Tier                    = $null
#         vCPUs                   = $_.NumberOfCores
#         MemoryGB                = [math]::Round($_.MemoryInMB/1024,2)
#         MaxDataDiskCount        = $_.MaxDataDiskCount
#         MaxNetworkInterfaces    = $null
#         PremiumIO               = $null
#         AcceleratedNetworking   = $null
#         EphemeralOSDisk         = $null
#         HyperVGenerations       = $null
#         CachedDiskType          = $null
#         SpotEligible            = $null
#         AvailabilityZones       = $null
#         Restrictions            = $null
#         LocationInfoCount       = $null
#         ApiType                 = 'VMSize'
#     }
# }
# $rows = $rows + $rows2

# Sort for readability
$rows = $rows | Sort-Object VmSeries, SkuName

# Write CSV
$dir = Split-Path -Parent $OutFile
if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
$rows | Export-Csv -Path $OutFile -NoTypeInformation -Encoding UTF8

Write-Host "Exported $($rows.Count) VM size entries for region '$Region' to: $OutFile" -ForegroundColor Green
