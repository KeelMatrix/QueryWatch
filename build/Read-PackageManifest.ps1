param(
    [Parameter(Mandatory)][IO.Compression.ZipArchive] $Archive,
    [Parameter(Mandatory)][string] $Id,
    [Parameter(Mandatory)][string] $Version
)
$ErrorActionPreference = 'Stop'
$manifests = @($Archive.Entries | Where-Object FullName -like '*.nuspec')
if ($manifests.Count -ne 1 -or $manifests[0].FullName -cne "$Id.nuspec") {
    throw "Expected one $Id.nuspec for $Id $Version."
}
$reader = [IO.StreamReader]::new($manifests[0].Open())
try { $metadata = ([xml]$reader.ReadToEnd()).package.metadata }
finally { $reader.Dispose() }
if ($metadata.id -cne $Id -or $metadata.version -ne $Version) {
    throw "Unexpected package identity. Expected $Id $Version, got $($metadata.id) $($metadata.version)."
}
$metadata
