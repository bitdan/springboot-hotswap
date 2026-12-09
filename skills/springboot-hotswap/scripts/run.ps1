<#
  Starts the Spring Boot app on a JDK with enhanced class redefinition (dcevm / JBR) plus
  HotswapAgent, so code changes apply without a restart. Every module loads from its own
  target/classes; HotswapAgent's autoHotswap watches them and reloads changed classes.

  Usage (in the project root; other arguments go to the application, e.g. --server.port=8100).
  On macOS / Linux use pwsh -NoProfile -File <skill>/scripts/run.ps1 instead of powershell:
    powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1 -Full          # Maven compile + re-resolve classpath
    powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1 -Project D:\x  # another project directory
#>
# No param(): application arguments such as --server.port=8100 would confuse parameter binding.
$full = $false; $project = $null; $appArgs = @()
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -eq '-Full') { $full = $true }
    elseif ($args[$i] -eq '-Project') { $i++; $project = $args[$i] }
    else { $appArgs += $args[$i] }
}

. (Join-Path $PSScriptRoot 'common.ps1')
$ctx = Get-HotswapContext $project
$cfg = $ctx.Config
$env:JAVA_HOME = $ctx.Jdk

Push-Location $ctx.Root
try {
    # The classpath is resolved only the first time or after a pom.xml change; otherwise only
    # changed sources are compiled.
    $pomChanged = $false
    if (Test-Path $ctx.ClasspathFile) {
        $resolvedAt = (Get-Item $ctx.ClasspathFile).LastWriteTime
        $pomChanged = [bool](Get-ModulePoms $ctx.Root $cfg | Where-Object { $_.LastWriteTime -gt $resolvedAt } | Select-Object -First 1)
    }
    if ($full -or $pomChanged -or -not (Test-Path $ctx.ClasspathFile)) {
        Write-Host 'Compiling with Maven and resolving the classpath (first run or after a pom.xml change) ...'
        $started = Get-Date
        # With -am the project's own modules resolve to their target/classes; the server module writes last.
        Invoke-Maven $ctx @('compile', 'dependency:build-classpath', '-Dmdep.includeScope=runtime', "-Dmdep.outputFile=$($ctx.ClasspathFile)")
        Write-Utf8Lines $ctx.ClasspathFile (Get-ClasspathEntries $ctx)
        Set-Stamp $ctx $started
    }
    else {
        & (Join-Path $PSScriptRoot 'compile.ps1') -Project $ctx.Root
    }

    # HotswapAgent reads hotswap-agent.properties from the first classpath entry.
    $agentConfig = Join-PathParts @($ctx.Work, 'agent-config')
    New-Item -ItemType Directory -Force $agentConfig | Out-Null
    $props = @('autoHotswap=true', 'LOGGER=reload') + @(Get-ConfigList $cfg 'AGENT_PROPERTIES')
    Write-Utf8Lines (Join-PathParts @($agentConfig, 'hotswap-agent.properties')) $props

    $classpath = Join-Classpath (@($agentConfig, $ctx.ServerClasses) + (Get-ClasspathEntries $ctx))
    $hotswapArgs = @(Get-ConfigList $cfg 'HOTSWAP_JVM_ARGS')
    if (-not $hotswapArgs.Count) { $hotswapArgs = @('-XX:HotswapAgent=external', '-XX:+AllowEnhancedClassRedefinition') }
    $lines = $hotswapArgs + @(ConvertTo-ArgFileValue "-javaagent:$($ctx.AgentJar)=autoHotswap=true")
    $lines += @(@(Get-ConfigList $cfg 'JVM_ARGS') | ForEach-Object { ConvertTo-ArgFileValue $_ })
    $lines += @('-cp', (ConvertTo-ArgFileValue $classpath), $cfg['MAIN_CLASS'])
    $lines += @((@(Get-ConfigList $cfg 'APP_ARGS') + $appArgs) | ForEach-Object { ConvertTo-ArgFileValue $_ })
    # A java @argfile avoids command-line length limits (Windows allows about 32K characters).
    $argFile = Join-PathParts @($ctx.Work, 'java-args.txt')
    Write-Utf8Lines $argFile $lines

    Write-Host "Starting $($cfg['MAIN_CLASS']) with HotswapAgent ..."
    & (Get-JdkTool $ctx.Jdk 'java') "@$argFile"
    exit $LASTEXITCODE
}
finally {
    Pop-Location
}
