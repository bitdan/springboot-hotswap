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

`npx` 找不到或装不上时，clone 仓库，把 skill 目录复制到 agent 的 skills 目录（Claude Code 是 `~/.claude/skills`）：

```bash
git clone https://github.com/bitdan/springboot-hotswap.git
mkdir -p ~/.claude/skills
cp -r springboot-hotswap/skills/springboot-hotswap ~/.claude/skills/
```

```powershell
git clone https://github.com/bitdan/springboot-hotswap.git
New-Item -ItemType Directory -Force "$HOME\.claude\skills" | Out-Null
Copy-Item springboot-hotswap\skills\springboot-hotswap "$HOME\.claude\skills\" -Recurse -Force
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
| `mvn clean compile`，切分支或删了源文件后用（先停掉应用） | `compile.ps1 -Clean` | `compile.sh --clean` |
| 指定项目目录 | `-Project <dir>` | `--project <dir>` |
| 重新生成配置 | `init.ps1 -Force` | `init.sh --force` |
| 生成 [winc](https://github.com/DEEIX-AI/Winc) 启动项 | `init.ps1 -Winc` | `init.sh --winc` |

`.hotswap/` 里是本机路径和编译状态，不要提交进 git。

## 什么时候要重启

改方法体、增删方法和字段、改 Mapper XML、改普通 Bean 都不用重启。依赖变了、改了 `@Configuration` 或自动配置、改了静态初始化，或者反复替换后状态异常时，用 `--full` / `-Full` 重启。

## HotswapAgent 版本和插件

除了类本身的重定义，还能热生效什么，取决于 agent jar 里带了哪些 HotswapAgent 插件。启动日志会打印 agent 版本（`HOTSWAP AGENT: ... Loading Hotswap agent {x.y.z}`）；dcevm 11 自带的是较旧的版本，用 `AGENT_JAR` 可以换成别的 jar。

### 官方 HotswapAgent

运行环境按 [HotswapAgent README](https://github.com/HotswapProjects/HotswapAgent)：Java 8 用 jdk8-dcevm，Java 11 用 TravaJDK（dcevm 11），Java 17 / 21 / 25 用 JBR。主要插件在 `@Plugin(testedVersions = ...)` 里声明的版本如下（2.0.4 版本；不在范围内的版本多数也能用）：

| 插件 | 热生效什么 | 声明的测试版本 |
|---|---|---|
| Spring | Bean、`@Autowired` / `@Value`、AOP 代理（会重新执行 BeanFactoryPostProcessor 和 BeanPostProcessor） | 3.1.0 – 5.3.30；构建里另有 `spring6` profile，测试脚本跑的是 Spring 7.0.8 |
| SpringBoot | `application.properties` / `.yml` | 1.5.x – 2.7.x |
| MyBatis | Mapper XML | 3.5.16 |
| MyBatis-Plus | Mapper | 3.2.0 – 3.5.7 |
| Hibernate / HibernateJakarta | 实体 | 4.0.1 – 5.2.10 / 5.5 – 6.2.0 |
| Log4j2 / Logback | 日志配置 | 2.1、2.5、2.7 / 1.0.6 |
| Jackson | 序列化缓存 | 2.13.0 |

官方没有 Dubbo 插件。

MyBatis-Plus（在 3.5.3.1 上验证，dcevm 11 自带的 agent 和 HotSwapHelper 的都一样）：只改 Mapper XML 能正常热加载；但改了实体类（`@TableName`）或 Mapper 接口（`extends ...BaseMapper`）后，Spring 插件会重建 `SqlSessionFactory`，却没有重新注册已有的 Mapper，所有 Mapper 都丢掉 MyBatis-Plus 注入的语句，`insert` 等调用一直报 `Invalid bound statement (not found)`，只能重启。这类文件变更时 `compile` 会打印警告。

### HotSwapHelper 的 agent jar

IntelliJ 插件 [HotSwapHelper](https://github.com/gejun123456/HotSwapHelper) 带了一个 `src/main/resources/hotswap-agent.jar`（插件运行后会复制到 `~/.hotswap/hotswap-agent.jar`）。它是插件作者自己构建的 2.0.4，不是官方发布版，jar 里也没有源码。和官方 `RELEASE-2.0.4` 源码逐个类对比，新增的有：

| 新增 | 作用 | 声明的版本 |
|---|---|---|
| `HutoolPlugin` | 类被重新加载后，清空 Hutool `ReflectUtil` 和 `BeanDescCache` 的缓存，属性拷贝和反射工具能看到新增的字段和方法 | 测试过 5.3.8、5.8.38；预期 5.x |
| `GsonPlugin` | 类被重新加载后，清空 `Gson.typeTokenCache`，Gson 不再用旧的字段适配器 | 测试过 2.9.1、2.10.1、2.11.0；预期 2.x |
| `BeanMetaDataTransformer`（属于 Spring 插件） | 类被重新加载后，清空 Spring MVC 参数解析器的缓存（`@RequestParam` / `@PathVariable` 的元数据） | 跟随 Spring 插件 |
| `DubboPlugin` | 本意是重建 Dubbo 的方法封装类，但这个类没有 `@Plugin` 注解，也没有其他地方引用，agent 不会加载它 | — |

同名类没有逐字节对比；至少 `SpringPlugin` 改过，因为它注册了 `BeanMetaDataTransformer`。

用这个 jar 不需要装 IntelliJ：`init.ps1 -HelperAgent` / `init.sh --helper-agent` 会从仓库 `master` 分支下载它到 `.hotswap/hotswap-agent.jar`，并设置好 `AGENT_JAR`。下载到的是 2.0.4；IntelliJ 插件自己带的可能更新（插件 1.2.1 复制到 `~/.hotswap/` 的是 2.0.5），也可以把 `AGENT_JAR` 指向它。

这两个版本在项目有 spring-orm、却没有 JPA API 时（比如 Flowable 会带进 spring-orm），启动会报 `NoClassDefFoundError: javax/persistence/PersistenceException`：Spring 插件会探测 `LocalContainerEntityManagerFactoryBean`，却没有捕获这个错误。在 `JVM_ARGS` 里把 JPA API 加到启动类路径即可，例如 `-Xbootclasspath/a:<maven 仓库>/javax/persistence/javax.persistence-api/2.2/javax.persistence-api-2.2.jar`。

没有插件支持的框架（自研框架、Dubbo 等）怎么适配，见[给不支持的框架写 HotswapAgent 插件](docs/custom-plugins.zh-CN.md)。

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
