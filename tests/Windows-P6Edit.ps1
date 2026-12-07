[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
# Owner's current explicit P6 editing instruction and standing authorization:
# only the fixed verified reference COPY, native registered-resource drag,
# position/scale/grid, save/reopen and orderly owned exit; no external import.
& (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory -Edit
