$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    dotnet publish Desktop/Desktop.csproj -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
        -p:EnableCompressionInSingleFile=true -p:DebugType=None -p:DebugSymbols=false -o dist
    if ($LASTEXITCODE -ne 0) { throw 'Windows publish failed.' }
    Get-FileHash -LiteralPath 'dist/TiktokOfMyself.exe'
} finally {
    Pop-Location
}
