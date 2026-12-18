---
name: springboot-hotswap
description: Set up hot-swap startup for a Maven + Spring Boot project on Windows, macOS or Linux (dcevm/JBR + HotswapAgent; modules load from target/classes; after a code change only the changed sources are compiled with javac and reloaded without restarting). Use when the user wants hot swap / hot reload / hot deploy, to apply code changes without restarting, an IDEA-HotSwap-like launch outside the IDE, or to configure .hotswap / winc launch entries. 中文触发词：热替换、热部署、热加载、改代码不重启。
---

# Spring Boot hot-swap startup

The scripts in `scripts/` start a Maven + Spring Boot app on a JDK with enhanced class
redefinition plus HotswapAgent, and recompile only changed files afterwards. Each project keeps
one config file, `.hotswap/hotswap.conf`; the scripts treat the current directory as the project
root.

| Platform | Shell | Scripts |
|---|---|---|
| Windows | built-in Windows PowerShell 5.1 | `init.ps1`, `run.ps1`, `compile.ps1` |
| Windows / macOS / Linux | PowerShell 7+ (`pwsh`) | `init.ps1`, `run.ps1`, `compile.ps1` |
| macOS / Linux | bash 3.2+ (also Git Bash on Windows) | `init.sh`, `run.sh`, `compile.sh` |

Run the `.ps1` scripts as `powershell -NoProfile -ExecutionPolicy Bypass -File <script>` in
Windows PowerShell (the default execution policy blocks unsigned scripts) or
`pwsh -NoProfile -File <script>` in PowerShell 7; run the `.sh` scripts as `bash <script>`.
On macOS / Linux prefer bash unless the user already uses pwsh. Both sets read and write the same
`.hotswap/hotswap.conf`. Below,
`<skill>` is the directory that contains this SKILL.md.

## Requirements

- Maven on PATH (or `MAVEN=` in the config); the first run downloads dependencies.
- A JDK with enhanced class redefinition:
  - Java 8/11 projects: [dcevm 11](https://github.com/TravaOpenJDK/trava-jdk-11-dcevm/releases/latest), which bundles `lib/hotswap/hotswap-agent.jar`: `Openjdk11u-dcevm-windows-x64.zip`, `-mac-x64.tar.gz` or `-linux-x64.tar.gz`. There is no aarch64 build; on Apple silicon use JBR 17 `osx-aarch64`.
  - Java 17+ projects: [JetBrains Runtime (JBR)](https://github.com/JetBrains/JetBrainsRuntime/releases). If it has no `lib/hotswap/hotswap-agent.jar`, download one from [HotswapAgent releases](https://github.com/HotswapProjects/HotswapAgent/releases) and set `AGENT_JAR`; set `HOTSWAP_JVM_ARGS=-XX:+AllowEnhancedClassRedefinition -XX:HotswapAgent=fatjar`; add `--add-opens` options to `JVM_ARGS` if the app reports illegal reflective access.
  - On macOS the `.jdk` / `jbr` bundle directory works; `Contents/Home` is found automatically.
  - Optional, for Hutool or Gson projects: use the `hotswap-agent.jar` of the IDEA plugin
    [HotSwapHelper](https://github.com/gejun123456/HotSwapHelper). `init` with `-HelperAgent` /
    `--helper-agent` downloads it from GitHub (`src/main/resources/` on `master`) into
    `.hotswap/hotswap-agent.jar` and sets `AGENT_JAR`; IntelliJ is not needed. It is the
    plugin author's own HotswapAgent 2.0.4 build, not an official release, with no source attached.
    On top of the official plugins it clears Hutool and Gson reflection caches and Spring MVC
    argument-resolver caches after a reload. Ask the user before using it. The README's
    "HotswapAgent versions and plugins" section lists the details and the official version ranges.
- No change to the project's code or dependencies.

JBR archives are in the **JBR (vanilla)** row of a release's table; the newest release may be a later
major version, so look for `jbr-release-17…` / `jbr-release-21…` tags. A JDK is suitable when
`<jdk>/bin/java -XX:+AllowEnhancedClassRedefinition -version` prints a version; a regular JDK fails
with `Unrecognized VM option`.

Ask the user where the JDK is if you cannot find one; if they have none, point them to the
download above for their Java version and OS (the README's "Getting a JDK" table). Do not download
or install a JDK without the user's go-ahead.

## Setting up a project

1. In the project root, generate the config:
   - Windows: `powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\init.ps1 -Jdk C:\jdks\dcevm-11.0.15+1`
   - macOS / Linux: `bash <skill>/scripts/init.sh --jdk ~/jdks/jbr-17`

   It detects the application module and main class (`@SpringBootApplication`, preferring a module
   with `spring-boot-maven-plugin`), the Java version and source encoding, the annotation
   processors from the root pom's `maven-compiler-plugin` `annotationProcessorPaths`, and whether
   `-parameters` is needed. Options: `-ServerModule`/`--server-module`, `-MainClass`/`--main-class`,
   `-Force`/`--force` to regenerate, `-Winc`/`--winc` to write launch entries for the winc
   terminal in `.winc/run.json`, `-HelperAgent`/`--helper-agent` to download HotSwapHelper's agent
   jar (see Requirements; ask the user first).
2. Show the user `.hotswap/hotswap.conf` and fill in what the project needs: `JVM_ARGS`
   (e.g. `-Dspring.profiles.active=local`), `APP_ARGS` (e.g. `--server.port=8100`), `MAVEN_ARGS`
   (e.g. `-o` when every dependency is already downloaded, `-s settings.xml`), `EXCLUDE_DIRS`
   (e.g. a front-end folder).
3. Start once and check the log for `HOTSWAP AGENT: ... Loading Hotswap agent`:
   - Windows: `powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1`
   - macOS / Linux: `bash <skill>/scripts/run.sh`
4. `.hotswap/` holds machine-specific paths and build state. Suggest keeping it out of git; ask
   before editing `.gitignore` (`.git/info/exclude` keeps it local).

## Daily use

- Start: `run.ps1` / `run.sh`. Other arguments go to the application. `-Full` / `--full` forces a
  Maven compile and re-resolves the classpath.
- After editing code: `compile.ps1` / `compile.sh`. Changed `.java` files are compiled with javac
  into their module's `target/classes`, changed resources are copied, and HotswapAgent reloads
  them (log line `RELOAD ... Reloading classes [...]`). `-Maven` / `--maven` compiles with Maven.
- After a branch switch (or deleting sources): stop the app, run `compile.ps1 -Clean` /
  `compile.sh --clean` (`mvn clean compile`), then start again. Classes of sources that no longer
  exist stay in `target/classes` otherwise, and Spring still loads them (`NoSuchFieldError`,
  `NoSuchMethodError`, unexpected beans at startup).

## Config: .hotswap/hotswap.conf

`KEY=value` lines; `#` starts a comment; lists are separated by spaces, so values cannot contain
spaces.

| Key | Meaning |
|---|---|
| `JDK` | JDK home with enhanced class redefinition |
| `SERVER_MODULE` | module path with `/`, `.` for a single-module project |
| `MAIN_CLASS` | Spring Boot main class |
| `JAVA_VERSION`, `ENCODING` | javac `-source/-target` and `-encoding` |
| `ANNOTATION_PROCESSORS` | `groupId:artifactId:version` list; empty lets javac discover processors on the classpath |
| `JAVAC_ARGS` | extra javac options, e.g. `-parameters` (`-g` is always passed, as Maven does, so Spring can read parameter names) |
| `JVM_ARGS`, `APP_ARGS` | JVM options and application arguments |
| `MAVEN_ARGS`, `MAVEN`, `MAVEN_REPO` | Maven options, executable, local repository (default `~/.m2/repository`) |
| `EXCLUDE_DIRS`, `SCAN_DEPTH` | directory names skipped when scanning for modules; scan depth (default 4) |
| `AGENT_JAR`, `HOTSWAP_JVM_ARGS`, `AGENT_PROPERTIES` | HotswapAgent jar, JVM flags (default `-XX:HotswapAgent=external -XX:+AllowEnhancedClassRedefinition`), extra `key=value` agent properties |

## How it works

- `mvn -pl <module> -am compile dependency:build-classpath` resolves the project's own modules to
  their `target/classes`; the result is cached in `.hotswap/work/classpath.txt` and reused by both
  the launch and javac. It is resolved again on the first run, after a `pom.xml` change, or with
  `-Full` / `--full`.
- The JVM starts from a java `@argfile` (`.hotswap/work/java-args.txt`), avoiding command-line
  length limits.
- HotswapAgent's `autoHotswap` watches the class directories and redefines changed classes; its
  Spring and MyBatis plugins refresh beans and mapper XML.
- `.hotswap/work/last-compile` marks the last compile; files newer than it are recompiled.

## Limits

- Restart (`-Full` / `--full`) after dependency changes, new or changed `@Configuration` /
  auto-configuration, changes to static initialisation, or odd state after many reloads.
- A class that is not loaded yet is simply loaded fresh later; only loaded classes are redefined.
- Deleted sources stay in `target/classes`, even after `-Maven`; use `-Clean` / `--clean` with the
  app stopped. Resources that use Maven `${}` filtering are copied unfiltered; use `-Maven` /
  `--maven` for those.
- Dubbo: no HotswapAgent build reloads Dubbo. The HotSwapHelper jar contains a `DubboPlugin`
  class, but it has no `@Plugin` annotation, so the agent never loads it. Changed method bodies
  work; methods added to an exposed service and interface changes need a restart (provider and
  consumer).
- MyBatis-Plus: mapper XML reloads fine, but reloading an entity (`@TableName`) or a mapper
  interface (`extends ...BaseMapper`) makes the Spring plugin rebuild the `SqlSessionFactory`
  without re-registering existing mappers, so MyBatis-Plus's injected statements disappear and
  calls such as `insert` fail with `Invalid bound statement (not found)` until a restart. This
  happens with dcevm 11's agent and HotSwapHelper's. `compile` prints a warning when such files
  change. `disabledPlugins=MyBatis` does not help: the agent then fails at startup.
- HotSwapHelper's 2.0.4 / 2.0.5 jars fail at startup with `NoClassDefFoundError:
  javax/persistence/PersistenceException` when spring-orm is on the classpath without the JPA API
  (e.g. pulled in by Flowable). Add the API to the boot classpath in `JVM_ARGS`:
  `-Xbootclasspath/a:<~/.m2>/javax/persistence/javax.persistence-api/2.2/javax.persistence-api-2.2.jar`.
- A framework with no HotswapAgent plugin (in-house registries, generated proxies, reflection
  caches) keeps its startup state after a reload. The repository's `docs/custom-plugins.md` explains
  how to write a plugin and load it with `AGENT_PROPERTIES=pluginPackages=<package>`.
- Maven only; Gradle projects are not supported.
- dcevm 11 runs Java 8 projects on a Java 11 runtime (compiled with `-source 1.8`); a few libraries
  may behave differently than on Java 8.
