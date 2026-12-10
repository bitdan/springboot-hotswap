<#
  Shared by init.ps1 / run.ps1 / compile.ps1.
  Runs in the built-in Windows PowerShell 5.1 and in PowerShell 7+ on Windows, macOS and Linux.
  Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less files in the system code page.
#>
$ErrorActionPreference = 'Stop'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# $IsWindows does not exist in Windows PowerShell 5.1, which only runs on Windows.
$script:OnWindows = ($PSVersionTable.PSEdition -ne 'Core') -or $IsWindows
$script:Sep = [string][IO.Path]::DirectorySeparatorChar
$script:SepRe = [regex]::Escape($script:Sep)
$script:PathSep = [string][IO.Path]::PathSeparator
$script:ExeSuffix = if ($script:OnWindows) { '.exe' } else { '' }

# A JDK executable such as java or javac (java.exe on Windows).
function Get-JdkTool([string]$jdk, [string]$name) { Join-PathParts @($jdk, 'bin', "$name$script:ExeSuffix") }

function Join-PathParts([string[]]$parts) { [IO.Path]::Combine($parts) }

function Write-Utf8Lines([string]$path, [string[]]$lines) {
    [IO.File]::WriteAllLines($path, $lines, $script:Utf8NoBom)
}

# Relative path without [IO.Path]::GetRelativePath (missing in .NET Framework / PowerShell 5.1).
function Get-RelativePath([string]$root, [string]$path) {
    $root = $root.TrimEnd($script:Sep)
    if ($path -eq $root) { return '.' }
    if ($path.StartsWith($root + $script:Sep, [StringComparison]::OrdinalIgnoreCase)) { return $path.Substring($root.Length + 1) }
    $path
}

# JAVA_HOME of a JDK that supports enhanced class redefinition (dcevm / JBR). On macOS the .jdk /
# jbr bundle directory also works: the home is then Contents/Home.
function Resolve-JdkHome([string]$jdk) {
    if (-not $jdk) { return $null }
    if (Test-Path (Get-JdkTool $jdk 'java')) { return $jdk }
    $bundleHome = Join-PathParts @($jdk, 'Contents', 'Home')
    if (Test-Path (Get-JdkTool $bundleHome 'java')) { return $bundleHome }
    $null
}

# hotswap-agent.jar of the HotSwapHelper IntelliJ plugin (https://github.com/gejun123456/HotSwapHelper):
# the plugin author's HotswapAgent 2.0.x build, newer than the one bundled in dcevm 11.
$script:HelperAgentUrl = 'https://raw.githubusercontent.com/gejun123456/HotSwapHelper/master/src/main/resources/hotswap-agent.jar'

# A MyBatis-Plus entity (@TableName) or a mapper interface extending a BaseMapper. Reloading one
# makes HotswapAgent's Spring plugin rebuild the SqlSessionFactory without re-registering existing
# mappers, so MyBatis-Plus's injected statements (insert, selectById, ...) disappear.
$script:MpPattern = '^\s*@TableName\b|interface\s+\w+.*extends.*BaseMapper'

# Version of a HotswapAgent jar, from its hotswap-agent-core pom.properties.
function Get-AgentVersion([string]$jar) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($jar)
    try {
        $entry = $zip.GetEntry('META-INF/maven/org.hotswapagent/hotswap-agent-core/pom.properties')
        if (-not $entry) { return 'unknown' }
        $reader = New-Object IO.StreamReader($entry.Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($text -match '(?m)^version=(.+)$') { $Matches[1].Trim() } else { 'unknown' }
    }
    finally { $zip.Dispose() }
}

# .hotswap/hotswap.conf: KEY=value lines, '#' starts a comment, list values are separated by spaces.
function Read-HotswapConfig([string]$file) {
    $cfg = @{}
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        $text = $line.Trim()
        if (-not $text -or $text.StartsWith('#')) { continue }
        $i = $text.IndexOf('=')
        if ($i -lt 1) { continue }
        $cfg[$text.Substring(0, $i).Trim()] = $text.Substring($i + 1).Trim()
    }
    $cfg
}

# Items of a space-separated list value. Callers wrap the call in @(...): PowerShell turns an empty
# result into $null and a single item into a scalar.
function Get-ConfigList($cfg, [string]$key) {
    if ($cfg[$key]) { $cfg[$key] -split '\s+' | Where-Object { $_ } }
}

function Get-HotswapContext([string]$Project) {
    $root = if ($Project) { (Resolve-Path $Project).Path } else { (Get-Location).Path }
    $configFile = Join-PathParts @($root, '.hotswap', 'hotswap.conf')
    if (-not (Test-Path $configFile)) {
        throw "Missing $configFile. Run init.ps1 -Jdk <dcevm/JBR home> in the project root first."
    }
    $cfg = Read-HotswapConfig $configFile

    $jdk = Resolve-JdkHome $cfg['JDK']
    if (-not $jdk) { throw "JDK in hotswap.conf is not a JDK home: $($cfg['JDK'])" }
    $agentJar = if ($cfg['AGENT_JAR']) { $cfg['AGENT_JAR'] } else { Join-PathParts @($jdk, 'lib', 'hotswap', 'hotswap-agent.jar') }
    if (-not (Test-Path $agentJar)) { throw "HotswapAgent not found: $agentJar (set AGENT_JAR when the JDK does not bundle it)" }

    $repo = if ($cfg['MAVEN_REPO']) { $cfg['MAVEN_REPO'] } else { Join-PathParts @($HOME, '.m2', 'repository') }
    $processors = @(foreach ($gav in @(Get-ConfigList $cfg 'ANNOTATION_PROCESSORS')) {
        $g, $a, $v = $gav -split ':'
        Join-PathParts (@($repo) + ($g -split '\.') + @($a, $v, "$a-$v.jar"))
    })

    $module = if ($cfg['SERVER_MODULE']) { $cfg['SERVER_MODULE'] } else { '.' }
    # A single-module project needs no -pl/-am.
    $mavenModule = @()
    if ($module -ne '.') { $mavenModule = @('-pl', $module, '-am') }
    $work = Join-PathParts @($root, '.hotswap', 'work')
    New-Item -ItemType Directory -Force $work | Out-Null

    New-Object PSObject -Property @{
        Root          = $root
        Config        = $cfg
        Jdk           = $jdk
        AgentJar      = $agentJar
        Processors    = $processors
        ServerModule  = $module
        ServerClasses = [IO.Path]::GetFullPath((Join-PathParts @($root, $module, 'target', 'classes')))
        MavenModule   = $mavenModule
        Work          = $work
        ClasspathFile = Join-PathParts @($work, 'classpath.txt')
        Stamp         = Join-PathParts @($work, 'last-compile')
    }
}

# Maven modules (directories with a pom.xml), skipping build output and EXCLUDE_DIRS.
function Get-ModulePoms([string]$root, $cfg) {
    $exclude = @('target', 'node_modules', '.git', '.hotswap', '.winc', '.idea') + @(Get-ConfigList $cfg 'EXCLUDE_DIRS')
    $pattern = $script:SepRe + '(' + (($exclude | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')' + $script:SepRe
    $depth = if ($cfg['SCAN_DEPTH']) { [int]$cfg['SCAN_DEPTH'] } else { 4 }
    Get-ChildItem $root -Recurse -File -Filter pom.xml -Depth $depth |
        Where-Object { $_.FullName.Substring($root.Length) -notmatch $pattern }
}

function Invoke-Maven($ctx, [string[]]$goals) {
    $mvn = if ($ctx.Config['MAVEN']) { $ctx.Config['MAVEN'] } else { 'mvn' }
    $all = @(Get-ConfigList $ctx.Config 'MAVEN_ARGS') + @('-q') + $ctx.MavenModule +
        @('-DskipTests', '-Dmaven.compiler.useIncrementalCompilation=false') + $goals
    Write-Host ('mvn ' + ($all -join ' '))
    & $mvn @all
    if ($LASTEXITCODE -ne 0) { throw "Maven failed (exit code $LASTEXITCODE)" }
}

function Set-Stamp($ctx, [datetime]$time) {
    New-Item -ItemType File -Force $ctx.Stamp | Out-Null
    (Get-Item $ctx.Stamp).LastWriteTime = $time
}

# A quoted value for a java/javac @argfile, where backslash is an escape: Windows paths switch to
# forward slashes, elsewhere a literal backslash is escaped.
function ConvertTo-ArgFileValue([string]$s) {
    if ($script:OnWindows) { $s = $s -replace '\\', '/' } else { $s = $s -replace '\\', '\\' }
    '"' + ($s -replace '"', '\"') + '"'
}

# classpath.txt holds one entry per line; a single separator-joined line from Maven also works.
function Get-ClasspathEntries($ctx) {
    $splitter = '[' + [regex]::Escape($script:PathSep) + '\r\n]+'
    @([IO.File]::ReadAllText($ctx.ClasspathFile) -split $splitter | Where-Object { $_ })
}

# Joined with the platform classpath separator (';' on Windows, ':' elsewhere).
function Join-Classpath([string[]]$entries) { ($entries | Where-Object { $_ }) -join $script:PathSep }
