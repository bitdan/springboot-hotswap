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
