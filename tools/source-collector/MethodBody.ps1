function Get-DDMethodBodyHash([string]$Path, [int]$Rva, [int]$CodeSize) {
    # Read the method body directly from the PE. Cecil's instruction model can normalize encoding.
    $pe = [IO.File]::OpenRead($Path)
    $reader = [IO.BinaryReader]::new($pe)
    try {
        $pe.Position = 0x3c
        $header = $reader.ReadInt32()
        $pe.Position = $header
        if ($reader.ReadUInt32() -ne 0x00004550) { throw 'Invalid PE header.' }
        $pe.Position = $header + 6
        $sections = $reader.ReadUInt16()
        $pe.Position = $header + 20
        $optionalSize = $reader.ReadUInt16()
        for ($section = 0; $section -lt $sections; $section++) {
            $pe.Position = $header + 24 + $optionalSize + 40 * $section + 12
            $virtualAddress = $reader.ReadUInt32()
            $rawSize = $reader.ReadUInt32()
            $rawAddress = $reader.ReadUInt32()
            $relative = [long]$Rva - $virtualAddress
            if ($relative -lt 0 -or $relative -ge $rawSize) { continue }
            $pe.Position = $rawAddress + $relative
            $bodyStart = $pe.Position
            $flags = $reader.ReadByte()
            if (($flags -band 3) -eq 2) {
                $size = $flags -shr 2
            } elseif (($flags -band 3) -eq 3) {
                $words = $reader.ReadByte() -shr 4
                $pe.Position = $bodyStart + 4
                $size = $reader.ReadUInt32()
                $pe.Position = $bodyStart + $words * 4
            } else { throw 'Unknown method body format.' }
            if ($size -ne $CodeSize -or $size -gt 65536) { throw 'Unexpected IL body size.' }
            $bytes = $reader.ReadBytes($size)
            if ($bytes.Length -ne $size) { throw 'Incomplete IL body.' }
            $sha = [Security.Cryptography.SHA256]::Create()
            try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') }
            finally { $sha.Dispose() }
        }
    } finally { $reader.Dispose() }
    throw 'Method RVA was not found in the PE image.'
}
