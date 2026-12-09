# springboot-hotswap

[English](README.md)

一个 Agent Skill，用热替换方式启动 Maven + Spring Boot 项目：改完 Java 代码或 MyBatis Mapper XML，执行一条编译命令，几秒后生效，不用重启。效果和 IntelliJ IDEA 的 HotSwap helper 一样，但不依赖 IDE，Windows、macOS、Linux 都能用。

- 用支持增强类重定义的 JDK（dcevm / JetBrains Runtime）加 [HotswapAgent](https://github.com/HotswapProjects/HotswapAgent) 启动：能增删方法、字段，改类结构，Spring Bean 和 MyBatis XML 也会刷新。
- 各模块从自己的 `target/classes` 加载，重新编译的类立即生效。
- 改完代码只用 `javac` 编译改过的文件（几秒），不跑 Maven。
- 项目里不用加任何依赖，只生成一份配置 `.hotswap/hotswap.conf`。

## 安装

```bash
npx skills add bitdan/springboot-hotswap
```

然后对 agent 说“给这个项目配热替换启动”。也可以直接用脚本，在 [`skills/springboot-hotswap/scripts`](skills/springboot-hotswap/scripts)。

## 前提

| | Windows | macOS / Linux |
|---|---|---|
| Shell | 系统自带的 Windows PowerShell 5.1，或 PowerShell 7 | bash 3.2+，或 PowerShell 7 |
| 构建 | Maven，在 PATH 里 | Maven，在 PATH 里 |
| JDK | Java 8/11 项目：[dcevm 11](https://github.com/TravaOpenJDK/trava-jdk-11-dcevm/releases)；Java 17+：[JetBrains Runtime](https://github.com/JetBrains/JetBrainsRuntime/releases) | 同左 |

dcevm 11 自带 HotswapAgent。JDK 不带时，下载 [`hotswap-agent.jar`](https://github.com/HotswapProjects/HotswapAgent/releases)，在配置里设置 `AGENT_JAR`。

### 下载 JDK

普通 JDK（Oracle、Temurin 等）不能用，必须是支持增强类重定义的 JDK。按项目的 Java 版本选：

| 项目 | 系统 | 下载 | 还要配置 |
|---|---|---|---|
| Java 8 / 11 | Windows x64 | [TravaOpenJDK dcevm 11](https://github.com/TravaOpenJDK/trava-jdk-11-dcevm/releases/latest) 的 `Openjdk11u-dcevm-windows-x64.zip` | 不用，自带 `lib/hotswap/hotswap-agent.jar` |
| Java 8 / 11 | macOS Intel | 同上，`Openjdk11u-dcevm-mac-x64.tar.gz` | 不用 |
| Java 8 / 11 | Linux x64 | 同上，`Openjdk11u-dcevm-linux-x64.tar.gz` | 不用 |
| Java 8 / 11 | macOS Apple 芯片 | dcevm 没有 aarch64 版；用 [JBR](https://github.com/JetBrains/JetBrainsRuntime/releases) 17 的 `osx-aarch64` 版 | 同下面 JBR 的配置 |
| Java 17 / 21 / 25 | 全部 | [JBR](https://github.com/JetBrains/JetBrainsRuntime/releases) 同大版本，表格里 **JBR (vanilla)** 那行对应系统的压缩包。发布页最新的是 25，要 17 / 21 往下翻找 `jbr-release-17…` / `jbr-release-21…` | 下载 [`hotswap-agent.jar`](https://github.com/HotswapProjects/HotswapAgent/releases)，配置里设 `AGENT_JAR=<jar 路径>` 和 `HOTSWAP_JVM_ARGS=-XX:+AllowEnhancedClassRedefinition -XX:HotswapAgent=fatjar` |

GitHub 下载慢时，[HotSwapHelper 的 release](https://github.com/gejun123456/HotSwapHelper/releases) 打包了几种常用的 JDK（Windows / macOS 的 dcevm 11、JBR 17、JBR 21），版本是 2024 年的。

解压到任意目录（路径里不要有空格），把这个目录传给 `init` 的 `-Jdk` / `--jdk`。macOS 上解压出的 `.jdk` / `jbr` 目录直接用，`Contents/Home` 会自动识别。

确认 JDK 能用：

```powershell
<jdk>\bin\java -XX:+AllowEnhancedClassRedefinition -version
```

能打印版本就行；报 `Unrecognized VM option 'AllowEnhancedClassRedefinition'` 说明是普通 JDK。

Java 8 项目跑在 11 / 17 上：编译仍是 `-source 1.8 -target 1.8`，但运行时和线上 JDK 8 有差异，个别依赖可能表现不同；JDK 17 报非法反射访问时在 `JVM_ARGS` 加 `--add-opens`。

## 使用

在项目根目录执行（`<skill>` 是 `SKILL.md` 所在目录）：

Windows：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\init.ps1 -Jdk C:\jdks\dcevm-11.0.15+1
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\run.ps1        # 启动
powershell -NoProfile -ExecutionPolicy Bypass -File <skill>\scripts\compile.ps1    # 改完代码后
```

PowerShell 7（Windows / macOS / Linux 都可以）：

```powershell
pwsh -NoProfile -File <skill>/scripts/init.ps1 -Jdk ~/jdks/jbr-17
pwsh -NoProfile -File <skill>/scripts/run.ps1
pwsh -NoProfile -File <skill>/scripts/compile.ps1
```

macOS / Linux（bash）：

```bash
bash <skill>/scripts/init.sh --jdk ~/jdks/jbr-17
bash <skill>/scripts/run.sh          # 启动
bash <skill>/scripts/compile.sh      # 改完代码后
```

`init` 会探测启动模块、主类、Java 版本、编码、注解处理器（Lombok、MapStruct 等）和是否需要 `-parameters`，写入 `.hotswap/hotswap.conf`。JVM 参数、应用参数、Maven 参数在这里补：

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

启动成功会打印 `HOTSWAP AGENT: ... Loading Hotswap agent`，热替换时打印 `RELOAD ... Reloading classes [...]`。

| 选项 | PowerShell（.ps1） | bash（.sh） |
|---|---|---|
| 强制 Maven 编译并重新解析 classpath | `run.ps1 -Full` | `run.sh --full` |
| 用 Maven 编译 | `compile.ps1 -Maven` | `compile.sh --maven` |
| 指定项目目录 | `-Project <dir>` | `--project <dir>` |
| 重新生成配置 | `init.ps1 -Force` | `init.sh --force` |
| 生成 [winc](https://github.com/DEEIX-AI/Winc) 启动项 | `init.ps1 -Winc` | `init.sh --winc` |

`.hotswap/` 里是本机路径和编译状态，不要提交进 git。

## 什么时候要重启

改方法体、增删方法和字段、改 Mapper XML、改普通 Bean 都不用重启。依赖变了、改了 `@Configuration` 或自动配置、改了静态初始化，或者反复替换后状态异常时，用 `--full` / `-Full` 重启。

## 和其他方式对比

| | 能改什么 | 重启 |
|---|---|---|
| JVM 自带 HotSwap（调试模式） | 只能改方法体 | 不用 |
| spring-boot-devtools | 什么都能改 | 自动重启 |
| **springboot-hotswap** | 类结构、Spring Bean、MyBatis XML | 大部分不用 |
| JRebel（收费） | 最全 | 不用 |

适合启动慢的大项目。Spring Boot 3 / Java 21 先试 JBR，热替换不稳定再改用 devtools。

## 限制

- 只支持 Maven，暂不支持 Gradle。
- 已在 Windows 上用一个 60 多个模块的 Spring Boot 2.7 项目实测（Windows PowerShell 5.1、PowerShell 7、Git Bash）。macOS / Linux 上的 bash 和 pwsh 7 还没在真机上测过，欢迎反馈。
- 配置值不能包含空格。

## 许可

[MIT](LICENSE)
