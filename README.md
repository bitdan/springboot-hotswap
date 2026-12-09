# springboot-hotswap

[中文](README.zh-CN.md)

An agent skill that starts Maven + Spring Boot projects with hot swap: edit Java code or MyBatis
mapper XML, run one compile command, and the change is live in a few seconds without restarting.
It does what IntelliJ IDEA's HotSwap helper does, outside any IDE, on Windows, macOS and Linux.

- Runs the app on a JDK with enhanced class redefinition (dcevm / JetBrains Runtime) plus
  [HotswapAgent](https://github.com/HotswapProjects/HotswapAgent): methods, fields and class
  structure can change, and Spring beans and MyBatis XML are refreshed.
- Every module loads from its own `target/classes`, so a recompiled class is picked up at once.
- After an edit only the changed files go through `javac` (seconds) instead of a Maven build.
- Nothing to add to your project: one generated config file, `.hotswap/hotswap.conf`.

## Install

```bash
npx skills add bitdan/springboot-hotswap
```

Then ask your agent to "set up hot swap for this project". Or use the scripts directly; they live
in [`skills/springboot-hotswap/scripts`](skills/springboot-hotswap/scripts).

## Requirements

| | Windows | macOS / Linux |
|---|---|---|
| Shell | built-in Windows PowerShell 5.1, or PowerShell 7 | bash 3.2+, or PowerShell 7 |
| Build | Maven on PATH | Maven on PATH |
| JDK | Java 8/11 projects: [dcevm 11](https://github.com/TravaOpenJDK/trava-jdk-11-dcevm/releases); Java 17+: [JetBrains Runtime](https://github.com/JetBrains/JetBrainsRuntime/releases) | same |

dcevm 11 bundles HotswapAgent. When your JDK does not, download
[`hotswap-agent.jar`](https://github.com/HotswapProjects/HotswapAgent/releases) and set
`AGENT_JAR` in the config.

### Getting a JDK

A regular JDK (Oracle, Temurin, ...) does not work: you need one with enhanced class
redefinition. Pick by the project's Java version:

| Project | OS | Download | Extra config |
|---|---|---|---|
| Java 8 / 11 | Windows x64 | `Openjdk11u-dcevm-windows-x64.zip` from [TravaOpenJDK dcevm 11](https://github.com/TravaOpenJDK/trava-jdk-11-dcevm/releases/latest) | none, bundles `lib/hotswap/hotswap-agent.jar` |
| Java 8 / 11 | macOS Intel | same release, `Openjdk11u-dcevm-mac-x64.tar.gz` | none |
| Java 8 / 11 | Linux x64 | same release, `Openjdk11u-dcevm-linux-x64.tar.gz` | none |
| Java 8 / 11 | macOS Apple silicon | no aarch64 dcevm; use the `osx-aarch64` build of [JBR](https://github.com/JetBrains/JetBrainsRuntime/releases) 17 | as for JBR below |
| Java 17 / 21 / 25 | any | [JBR](https://github.com/JetBrains/JetBrainsRuntime/releases) of the same major version: the archive for your OS in the **JBR (vanilla)** row. The newest release is 25; scroll down for `jbr-release-17…` / `jbr-release-21…` | download [`hotswap-agent.jar`](https://github.com/HotswapProjects/HotswapAgent/releases), set `AGENT_JAR=<path to jar>` and `HOTSWAP_JVM_ARGS=-XX:+AllowEnhancedClassRedefinition -XX:HotswapAgent=fatjar` |

If GitHub downloads are slow, the [HotSwapHelper release](https://github.com/gejun123456/HotSwapHelper/releases)
packages several of these JDKs (dcevm 11, JBR 17, JBR 21 for Windows and macOS; 2024 builds).

Extract anywhere (no spaces in the path) and pass that folder to `init` as `-Jdk` / `--jdk`.
On macOS the extracted `.jdk` / `jbr` folder works as is; `Contents/Home` is found automatically.

Check the JDK:

```bash
<jdk>/bin/java -XX:+AllowEnhancedClassRedefinition -version
```

It prints the version if the JDK is suitable; `Unrecognized VM option 'AllowEnhancedClassRedefinition'`
means a regular JDK.

Java 8 projects on 11 / 17 still compile with `-source 1.8 -target 1.8`, but the runtime differs
from a production JDK 8 and a few libraries may behave differently; on JDK 17 add `--add-opens`
options to `JVM_ARGS` if the app reports illegal reflective access.

## Usage

In the project root (`<skill>` is the folder with `SKILL.md`):

Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\init.ps1 -Jdk C:\jdks\dcevm-11.0.15+1
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1        # start
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\compile.ps1    # after editing code
```

PowerShell 7 (Windows, macOS or Linux):

```powershell
pwsh -NoProfile -File <skill>/scripts/init.ps1 -Jdk ~/jdks/jbr-17
pwsh -NoProfile -File <skill>/scripts/run.ps1
pwsh -NoProfile -File <skill>/scripts/compile.ps1
```

macOS / Linux (bash):

```bash
bash <skill>/scripts/init.sh --jdk ~/jdks/jbr-17
bash <skill>/scripts/run.sh          # start
bash <skill>/scripts/compile.sh      # after editing code
```

`init` detects the application module, main class, Java version, encoding, annotation processors
(Lombok, MapStruct, ...) and `-parameters`, and writes `.hotswap/hotswap.conf`. Add JVM options,
application arguments or Maven options there:

```properties
JDK=C:\jdks\dcevm-11.0.15+1
SERVER_MODULE=app-server
MAIN_CLASS=com.example.Application
JAVA_VERSION=1.8
ENCODING=UTF-8
ANNOTATION_PROCESSORS=org.projectlombok:lombok:1.18.26 org.mapstruct:mapstruct-processor:1.5.5.Final
JAVAC_ARGS=
JVM_ARGS=-Dfile.encoding=UTF-8 -Dspring.profiles.active=local
APP_ARGS=--server.port=8100
MAVEN_ARGS=-o
EXCLUDE_DIRS=web-ui
```

A successful start logs `HOTSWAP AGENT: ... Loading Hotswap agent`; a reload logs
`RELOAD ... Reloading classes [...]`.

| Option | PowerShell (.ps1) | bash (.sh) |
|---|---|---|
| Force a Maven build and re-resolve the classpath | `run.ps1 -Full` | `run.sh --full` |
| Compile with Maven | `compile.ps1 -Maven` | `compile.sh --maven` |
| Another project directory | `-Project <dir>` | `--project <dir>` |
| Regenerate the config | `init.ps1 -Force` | `init.sh --force` |
| Write [winc](https://github.com/DEEIX-AI/Winc) launch entries | `init.ps1 -Winc` | `init.sh --winc` |

Keep `.hotswap/` out of git: it holds machine-specific paths and build state.

## When to restart

No restart needed for method bodies, new or removed methods and fields, mapper XML and ordinary
beans. Restart with `--full` / `-Full` after dependency changes, changes to `@Configuration` or
auto-configuration, static initialisers, or if the app gets into an odd state after many reloads.

## Compared with other options

| | What can change | Restart |
|---|---|---|
| JVM HotSwap (debug mode) | method bodies only | no |
| spring-boot-devtools | anything | automatic restart |
| **springboot-hotswap** | class structure, Spring beans, MyBatis XML | mostly no |
| JRebel (commercial) | the most | no |

It suits large projects with slow start-up. For Spring Boot 3 / Java 21 try JBR first, and fall back
to devtools if reloads are unstable.

## Limitations

- Maven only (no Gradle yet).
- Tested on Windows (Windows PowerShell 5.1, PowerShell 7 and Git Bash) with a 60-module Spring
  Boot 2.7 project. bash and PowerShell 7 on macOS / Linux have not been tested on real machines
  yet; reports are welcome.
- Config values cannot contain spaces.

## License

[MIT](LICENSE)
