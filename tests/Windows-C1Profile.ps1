[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
# Fail closed until the owner explicitly approves the exact prepared C1 run
# and the curator/developer pins its compiled adapter artifact and hash.
throw 'c1-specific-owner-authorization-required'
