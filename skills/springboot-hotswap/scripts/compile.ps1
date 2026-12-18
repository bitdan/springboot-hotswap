<#
  Run after editing code: compiles only the sources changed since the last compile into each
  module's target/classes; HotswapAgent swaps the changed classes into the running JVM. Changed
  resources (e.g. MyBatis mapper XML) are copied as they are.

  Falls back to Maven (slower) when: -Maven is given; a pom.xml changed; there is no classpath yet;
  an annotation processor jar is missing from the local repository. Deleted sources are not removed
  from target/classes, not even by -Maven; use -Clean (mvn clean compile) after a branch switch or
  a source deletion, with the app stopped, then start it again.

  Usage (in the project root):
    Windows:       powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\compile.ps1 [-Maven | -Clean] [-Project <dir>]
    PowerShell 7:  pwsh -NoProfile -File <skill>/scripts/compile.ps1 [-Maven | -Clean] [-Project <dir>]
#>
param([switch]$Maven, [switch]$Clean, [string]$Project)
. (Join-Path $PSScriptRoot 'common.ps1')
$ctx = Get-HotswapContext $Project
$cfg = $ctx.Config
$env:JAVA_HOME = $ctx.Jdk

Push-Location $ctx.Root
try {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $started = Get-Date
    $since = if (Test-Path $ctx.Stamp) { (Get-Item $ctx.Stamp).LastWriteTime } else { [datetime]::MinValue }

    $allPoms = @(Get-ModulePoms $ctx.Root $cfg)
    $poms = @($allPoms | Where-Object { $_.LastWriteTime -gt $since })
    $sources = @($allPoms | ForEach-Object {
        $main = Join-PathParts @($_.DirectoryName, 'src', 'main')
        if (Test-Path $main) { Get-ChildItem $main -Recurse -File | Where-Object { $_.LastWriteTime -gt $since } }
    })
    $missing = @($ctx.Processors | Where-Object { -not (Test-Path $_) })

    if ($Clean) {
        # Removes classes left by deleted sources or another branch, which a plain compile keeps.
        Write-Host 'Cleaning target and compiling with Maven (stop the app first; start it again afterwards) ...'
        Invoke-Maven $ctx @('clean', 'compile')
    }
    elseif ($Maven -or $poms.Count -or $missing.Count -or -not (Test-Path $ctx.ClasspathFile) -or -not (Test-Path $ctx.Stamp)) {
        if ($poms.Count) { Write-Host ('pom.xml changed, compiling with Maven (restart with run.ps1 -Full if dependencies changed): ' + ($poms.FullName -join ', ')) }
        elseif ($missing.Count) { Write-Host ('Annotation processors missing from the local repository, compiling with Maven: ' + ($missing -join ', ')) }
        else { Write-Host 'Compiling with Maven ...' }
        Invoke-Maven $ctx @('compile')
    }
    elseif (-not $sources.Count) {
        Write-Host 'Nothing changed since the last compile.'
        return
    }
    else {
        # Processors also go on -cp: lombok is often 'provided' and absent from the runtime classpath,
        # but javac still needs its annotation types.
        $classpath = Join-Classpath (@($ctx.ServerClasses) + (Get-ClasspathEntries $ctx) + $ctx.Processors)
        $javaVersion = if ($cfg['JAVA_VERSION']) { $cfg['JAVA_VERSION'] } else { '1.8' }
        $encoding = if ($cfg['ENCODING']) { $cfg['ENCODING'] } else { 'UTF-8' }

        # Group by module: the module directory is the parent of src/main.
        $mainMarker = "${Sep}src${Sep}main${Sep}"
        $javaPattern = "${SepRe}src${SepRe}main${SepRe}java${SepRe}.*\.java$"
        $byModule = $sources | Group-Object { $_.FullName.Substring(0, $_.FullName.IndexOf($mainMarker)) }
        foreach ($group in $byModule) {
            $module = $group.Name
            $classes = Join-PathParts @($module, 'target', 'classes')
            $generated = Join-PathParts @($module, 'target', 'generated-sources', 'annotations')
            New-Item -ItemType Directory -Force $classes, $generated | Out-Null
            $name = Get-RelativePath $ctx.Root $module

            $java = @($group.Group | Where-Object { $_.FullName -match $javaPattern })
            if ($java.Count) {
                Write-Host ('javac {0}: {1} file(s)' -f $name, $java.Count)
                $lines = @('-g', '-encoding', $encoding, '-source', $javaVersion, '-target', $javaVersion, '-nowarn', '-Xlint:-options') +
                    @(Get-ConfigList $cfg 'JAVAC_ARGS') +
                    @('-cp', (ConvertTo-ArgFileValue $classpath))
                if ($ctx.Processors) { $lines += @('-processorpath', (ConvertTo-ArgFileValue (Join-Classpath $ctx.Processors))) }
                $lines += @('-s', (ConvertTo-ArgFileValue $generated), '-d', (ConvertTo-ArgFileValue $classes))
                $lines += @($java | ForEach-Object { ConvertTo-ArgFileValue $_.FullName })
                $argFile = Join-PathParts @($ctx.Work, 'javac-args.txt')
                Write-Utf8Lines $argFile $lines
                # English diagnostics: a localized javac writes them in the system code page (GBK on
                # Chinese Windows), which the console shows garbled. -J options cannot go in an @argfile.
                & (Get-JdkTool $ctx.Jdk 'javac') '-J-Duser.language=en' "@$argFile"
                if ($LASTEXITCODE -ne 0) { throw "javac failed: $name" }
            }

            # Resources are copied as they are (no Maven filtering; use -Maven for filtered files).
            $resourceRoot = Join-PathParts @($module, 'src', 'main', 'resources')
            foreach ($file in $group.Group | Where-Object { $_.FullName.StartsWith($resourceRoot + $Sep) }) {
                $target = Join-PathParts @($classes, $file.FullName.Substring($resourceRoot.Length + 1))
                New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
                Copy-Item $file.FullName $target -Force
                Write-Host ('copy {0}' -f (Get-RelativePath $ctx.Root $file.FullName))
            }
        }
    }

    Set-Stamp $ctx $started
    Write-Host ('Compiled in {0:N1}s; HotswapAgent reloads the changed classes.' -f $watch.Elapsed.TotalSeconds)
    $mpFiles = @($sources | Where-Object { $_.Extension -eq '.java' } |
        Where-Object { Select-String -Path $_.FullName -Pattern $MpPattern -Quiet })
    if ($mpFiles.Count) {
        Write-Warning ("MyBatis-Plus entity or mapper classes changed: " +
            (($mpFiles | ForEach-Object { Get-RelativePath $ctx.Root $_.FullName }) -join ', ') +
            ". Reloading them can drop MyBatis-Plus's injected statements; if calls such as insert then fail with " +
            "'Invalid bound statement (not found)', restart with run.ps1. Mapper XML alone reloads fine.")
    }
}
finally {
    Pop-Location
}
