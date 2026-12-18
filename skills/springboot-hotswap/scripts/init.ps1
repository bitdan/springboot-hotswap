<#
  Run in the root of a Maven + Spring Boot project. Detects the project layout and writes
  .hotswap/hotswap.conf. With -Winc it also writes .winc/run.json launch entries for the winc
  terminal (or prints them when that file already exists).

  Usage:
    powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\init.ps1 -Jdk C:\jdks\dcevm-11.0.15+1
    Optional: -ServerModule app  -MainClass com.example.App  -Project <dir>  -Force  -Winc  -HelperAgent
  Without -Jdk the HOTSWAP_JDK environment variable is used. PowerShell 7 on macOS / Linux:
    pwsh -NoProfile -File <skill>/scripts/init.ps1 -Jdk ~/jdks/jbr-17
  -HelperAgent downloads the hotswap-agent.jar of the HotSwapHelper project on GitHub into
  .hotswap/ and sets AGENT_JAR to it (needed for MyBatis-Plus with dcevm 11's bundled agent).
#>
param([string]$Jdk = $env:HOTSWAP_JDK, [string]$ServerModule, [string]$MainClass, [string]$Project, [switch]$Force, [switch]$Winc, [switch]$HelperAgent)
. (Join-Path $PSScriptRoot 'common.ps1')
$root = if ($Project) { (Resolve-Path $Project).Path } else { (Get-Location).Path }
$configFile = Join-PathParts @($root, '.hotswap', 'hotswap.conf')
if ((Test-Path $configFile) -and -not $Force) { throw "$configFile already exists; add -Force to regenerate it." }
if (-not (Test-Path (Join-Path $root 'pom.xml'))) { throw "No pom.xml in $root; only Maven projects are supported." }
$Jdk = Resolve-JdkHome $Jdk
if (-not $Jdk) { throw 'Need -Jdk: a JDK with enhanced class redefinition (dcevm 11 / JBR 17+), or set HOTSWAP_JDK.' }

function Read-Pom([string]$path) {
    $xml = [xml][IO.File]::ReadAllText($path)
    $ns = New-Object Xml.XmlNamespaceManager $xml.NameTable
    $ns.AddNamespace('m', $xml.DocumentElement.NamespaceURI)
    New-Object PSObject -Property @{ Xml = $xml; Ns = $ns }
}
$rootPom = Read-Pom (Join-Path $root 'pom.xml')
$props = @{}
$propsNode = $rootPom.Xml.SelectSingleNode('/m:project/m:properties', $rootPom.Ns)
if ($propsNode) {
    foreach ($node in $propsNode.ChildNodes) {
        if ($node.NodeType -eq 'Element') { $props[$node.LocalName] = $node.InnerText.Trim() }
    }
}
function Expand-Props([string]$s) {
    for ($i = 0; $i -lt 5 -and $s -match '\$\{([^}]+)\}'; $i++) {
        $s = [regex]::Replace($s, '\$\{([^}]+)\}', { param($m) if ($props.ContainsKey($m.Groups[1].Value)) { $props[$m.Groups[1].Value] } else { $m.Value } })
    }
    $s
}

# Server module: a module with a @SpringBootApplication class, preferring one with spring-boot-maven-plugin.
$candidates = @(foreach ($pom in (Get-ModulePoms $root @{})) {
    $java = Join-PathParts @($pom.DirectoryName, 'src', 'main', 'java')
    if (-not (Test-Path $java)) { continue }
    $app = Get-ChildItem $java -Recurse -File -Filter *.java | Select-String -Pattern '^\s*@SpringBootApplication' -List | Select-Object -First 1
    if (-not $app) { continue }
    $text = [IO.File]::ReadAllText($app.Path)
    $pkg = if ($text -match '(?m)^\s*package\s+([\w.]+)\s*;') { $Matches[1] + '.' } else { '' }
    New-Object PSObject -Property @{
        Module    = (Get-RelativePath $root $pom.DirectoryName) -replace '\\', '/'
        MainClass = $pkg + [IO.Path]::GetFileNameWithoutExtension($app.Path)
        HasPlugin = [bool](Select-String -Path $pom.FullName -Pattern 'spring-boot-maven-plugin' -List)
    }
})
$candidates = @($candidates | Sort-Object @{ Expression = { -[int]$_.HasPlugin } })
if ($ServerModule) { $candidates = @($candidates | Where-Object { $_.Module -eq ($ServerModule -replace '\\', '/') }) }
if (-not $candidates.Count) { throw 'No module with a @SpringBootApplication class; pass -ServerModule / -MainClass.' }
if ($candidates.Count -gt 1) {
    Write-Warning ('Several application modules found, using the first (pass -ServerModule to choose): ' +
        (($candidates | ForEach-Object { "$($_.Module) -> $($_.MainClass)" }) -join '; '))
}
$server = $candidates[0]
if (-not $MainClass) { $MainClass = $server.MainClass }

$javaVersion = @('maven.compiler.release', 'maven.compiler.source', 'java.version') |
    Where-Object { $props[$_] } | ForEach-Object { Expand-Props $props[$_] } | Select-Object -First 1
if (-not $javaVersion) { $javaVersion = '1.8' }
$encoding = if ($props['project.build.sourceEncoding']) { $props['project.build.sourceEncoding'] } else { 'UTF-8' }

# Annotation processors and -parameters, from maven-compiler-plugin in the root pom.
$compiler = @($rootPom.Xml.SelectNodes("//m:plugin[m:artifactId='maven-compiler-plugin']", $rootPom.Ns))
$processors = @(foreach ($plugin in $compiler) {
    foreach ($path in $plugin.SelectNodes('.//m:annotationProcessorPaths/m:path', $rootPom.Ns)) {
        '{0}:{1}:{2}' -f $path.groupId, $path.artifactId, (Expand-Props $path.version)
    }
}) | Select-Object -Unique
$javacArgs = @()
$parent = $rootPom.Xml.SelectSingleNode('/m:project/m:parent/m:artifactId', $rootPom.Ns)
if (($parent -and $parent.InnerText.Trim() -eq 'spring-boot-starter-parent') -or
    ($compiler | Where-Object { $_.OuterXml -match '<parameters>true|-parameters' })) { $javacArgs += '-parameters' }

$agentJar = ''
if ($HelperAgent) {
    $agentJar = Join-PathParts @($root, '.hotswap', 'hotswap-agent.jar')
    New-Item -ItemType Directory -Force (Split-Path $agentJar) | Out-Null
    Write-Host "Downloading $HelperAgentUrl"
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri $HelperAgentUrl -OutFile $agentJar
    Write-Host ('HotswapAgent {0}: {1}' -f (Get-AgentVersion $agentJar), $agentJar)
}

$lines = @(
    '# springboot-hotswap configuration. Lists are separated by spaces; values cannot contain spaces.'
    "JDK=$Jdk"
    "SERVER_MODULE=$($server.Module)"
    "MAIN_CLASS=$MainClass"
    "JAVA_VERSION=$javaVersion"
    "ENCODING=$encoding"
    "ANNOTATION_PROCESSORS=$($processors -join ' ')"
    "JAVAC_ARGS=$($javacArgs -join ' ')"
    '# JVM options, e.g. -Dspring.profiles.active=local -Xmx2g'
    'JVM_ARGS=-Dfile.encoding=UTF-8'
    '# Application arguments, e.g. --server.port=8100'
    'APP_ARGS='
    '# Maven options, e.g. -o (offline) or -s settings.xml'
    'MAVEN_ARGS='
    '# Directory names to skip when scanning for modules, e.g. web-ui'
    'EXCLUDE_DIRS='
    '# HotswapAgent jar; empty uses the one bundled in the JDK (lib/hotswap/hotswap-agent.jar)'
    "AGENT_JAR=$agentJar"
    '# Optional: HOTSWAP_JVM_ARGS, AGENT_PROPERTIES, MAVEN, MAVEN_REPO, SCAN_DEPTH'
)
New-Item -ItemType Directory -Force (Split-Path $configFile) | Out-Null
Write-Utf8Lines $configFile $lines
Write-Host "Wrote ${configFile}:"
$lines | ForEach-Object { Write-Host "  $_" }

if ($Winc) {
    $scripts = $PSScriptRoot -replace '\\', '/'
    $ps = if ($OnWindows -and $PSVersionTable.PSEdition -ne 'Core') { 'powershell -NoProfile -ExecutionPolicy Bypass -File' } else { 'pwsh -NoProfile -ExecutionPolicy Bypass -File' }
    $entries = @(
        [ordered]@{ name = "Backend: $($server.Module) (hotswap)"; command = "$ps `"$scripts/run.ps1`""; args = @(); cwd = '.'; env = @{} }
        [ordered]@{ name = 'Backend: hotswap compile'; command = "$ps `"$scripts/compile.ps1`""; args = @(); cwd = '.'; env = @{} }
        [ordered]@{ name = 'Backend: Maven compile'; command = "$ps `"$scripts/compile.ps1`" -Maven"; args = @(); cwd = '.'; env = @{} }
        [ordered]@{ name = 'Backend: Maven clean compile'; command = "$ps `"$scripts/compile.ps1`" -Clean"; args = @(); cwd = '.'; env = @{} }
    )
    $runJson = Join-PathParts @($root, '.winc', 'run.json')
    if (Test-Path $runJson) {
        Write-Host "`n$runJson exists and was left unchanged. Add these entries to its configurations:"
        Write-Host (ConvertTo-Json -InputObject $entries -Depth 5)
    }
    else {
        New-Item -ItemType Directory -Force (Split-Path $runJson) | Out-Null
        Write-Utf8Lines $runJson @(ConvertTo-Json -InputObject ([ordered]@{ configurations = $entries }) -Depth 5)
        Write-Host "Wrote $runJson"
    }
}
