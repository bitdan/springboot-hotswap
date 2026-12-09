# 给不支持的框架写 HotswapAgent 插件

[English](custom-plugins.md)

HotswapAgent 只负责把改过的类重新定义进 JVM。框架在启动时缓存或生成的东西，它不会自动刷新：反射缓存、启动时扫描出来的注册表、为业务类生成的代理和封装类。官方插件覆盖了 Spring、MyBatis 等常见框架（见 README 的“HotswapAgent 版本和插件”一节）。自研框架和 Dubbo 这类没有插件的框架，需要自己写一个插件。

本文基于 HotswapAgent 2.0.4 的源码。示例插件已经用这个版本的 agent jar 编译通过，但还没有在运行中的应用里验证过。

## 1. 先确认要不要写

1. **先实测。** 改一个类，看日志里有没有 `RELOAD ... Reloading classes`，再看行为对不对。只改方法体时，JVM 是原地替换同一个类，大多数框架不需要任何处理就能生效。
2. **看注册方式。** 如果框架是通过 Spring 的 `BeanFactoryPostProcessor`、`BeanDefinitionRegistryPostProcessor` 或 `BeanPostProcessor` 接入的，官方 Spring 插件在重载 bean 时会重新执行这些处理器（`SpringBeanReload.doReload`）。这种情况往往已经能用了。
3. **考虑改代码。** 如果在启动时就固定下来的东西可以改成调用时再查找，比如按客户选择实现类，那就不需要插件。

还是不行，再写插件。

## 2. 找出失效原因

热替换后行为不对，几乎都属于下面三类：

| 原因 | 现象 | 插件要做的事 |
|---|---|---|
| 反射缓存（字段、方法、类型信息） | 新增的字段或方法不生效，拷贝或序列化结果还是旧的 | 类被重定义后清空缓存。参考官方 Jackson 插件，以及 HotSwapHelper 的 Hutool、Gson 插件 |
| 启动时生成的注册表（扫描注解、按规则选实现） | 新增或修改的实现类没被选中，走的还是旧逻辑 | 拿到注册表对象，类变化后让它重新扫描或注册 |
| 启动时生成的类（代理、方法封装类） | 新增方法调用报错或找不到，代理和实际的类对不上 | 清空生成类的缓存，让框架下次重新生成；或者直接重新生成 |

先在框架源码里找到那个缓存、注册表或生成器，再写插件。

## 3. 插件的组成

插件是一个带 `@Plugin` 注解的类，用到的 API 都在 `hotswap-agent-core` 里：

| API | 作用 |
|---|---|
| `@Plugin(name, testedVersions, ...)` | 必须有。agent 靠扫描这个注解发现插件，漏掉它插件就不会加载（HotSwapHelper 的 `DubboPlugin` 就是漏了这个） |
| `@Init` | 注入 `Scheduler`、`PluginConfiguration`、`Watcher`、`HotswapTransformer`、`PluginManager`、`ClassLoader` |
| `@OnClassLoadEvent(classNameRegexp, events)` | 类加载（`DEFINE`）或被重定义（`REDEFINE`）时调用。可以接收 javassist 的 `CtClass` 并修改它，用来改写框架的字节码 |
| `@OnClassFileEvent(classNameRegexp, events)` | 出现 `.class` 文件的新建、修改或删除时调用。新增的类还没有被加载，只能靠这个事件捕获 |
| `@OnResourceFileEvent(path, events)` | 资源文件变化时调用 |
| `PluginManagerInvoker.buildInitializePlugin` / `buildCallPluginMethod` | 生成一段 Java 源码，插进框架的代码里，在应用运行时创建插件实例，并把框架的对象传给插件 |
| `Scheduler.scheduleCommand(command, timeout)` | 延后执行刷新动作。同一个命令对象在等待期间再次提交，只会重新计时，不会多执行，所以一次改多个类也只刷新一次（前提是每次提交的是同一个命令对象） |

需要注意的规则（来自上游源码和注释）：

- **至少要有一个静态的 `@OnClassLoadEvent` 方法。** 非静态的回调要等插件实例创建后才会生效，而插件实例是在应用里执行到 `buildInitializePlugin` 生成的那段代码时才创建的。通常的做法是用一个静态方法改写框架类的构造方法，把这段代码插进去。
- **插件运行在 agent 的类加载器里。** 用 `pluginPackages` 加载的插件，它的类会被复制到 agent 的类加载器里（`PluginRegistry.scanPlugins`）。插件代码不能直接引用应用或框架的类，只能用类名字符串、反射（`ReflectionHelper`），或者插进框架代码里的 javassist 源码。
- **不要让插件拖住应用对象。** 插件保存的应用对象要用 `WeakHashMap` 之类的弱引用。
- **`classNameRegexp` 的写法。** 包名分隔符写成 `[./]`。类加载事件匹配的是内部名（`com/acme/Foo`）或被重定义类的点号名，文件事件匹配的是点号名，`[./]` 两种都能匹配。
- **刷新可能依赖 Spring 重建好的 bean。** 这时用 `scheduleCommandOnClassesRedefinedOrTimeout`，等这一批类都重定义完再执行。

## 4. 示例：在实现类变化后重新执行自研注册表

假设自研框架有一个 `com.acme.framework.CustomServiceRegistry`，启动时扫描 `..custom..` 包下的实现类、按客户选出最终实现，并提供 `refresh()` 方法重新扫描一次。类名、方法名和包名都是示例，换成你自己的。如果框架没有现成的刷新方法，可以像官方 Jackson 插件那样，用 `CtNewMethod.make` 给框架类加一个。

```java
package com.acme.hotswap;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Set;
import java.util.WeakHashMap;

import org.hotswap.agent.annotation.FileEvent;
import org.hotswap.agent.annotation.Init;
import org.hotswap.agent.annotation.LoadEvent;
import org.hotswap.agent.annotation.OnClassFileEvent;
import org.hotswap.agent.annotation.OnClassLoadEvent;
import org.hotswap.agent.annotation.Plugin;
import org.hotswap.agent.command.Command;
import org.hotswap.agent.command.Scheduler;
import org.hotswap.agent.javassist.CannotCompileException;
import org.hotswap.agent.javassist.CtClass;
import org.hotswap.agent.javassist.CtConstructor;
import org.hotswap.agent.logging.AgentLogger;
import org.hotswap.agent.util.PluginManagerInvoker;
import org.hotswap.agent.util.ReflectionHelper;

@Plugin(name = "AcmeCustomService",
        description = "Re-run CustomServiceRegistry after custom implementations change.",
        testedVersions = {"1.0"})
public class AcmeCustomServicePlugin {

    private static final AgentLogger LOGGER = AgentLogger.getLogger(AcmeCustomServicePlugin.class);

    @Init
    Scheduler scheduler;

    // 弱引用：插件不会让注册表对象无法回收
    private final Set<Object> registries =
            Collections.synchronizedSet(Collections.newSetFromMap(new WeakHashMap<Object, Boolean>()));

    private final Command refresh = new Command() {
        @Override
        public void executeCommand() {
            List<Object> copy;
            synchronized (registries) {
                copy = new ArrayList<Object>(registries);
            }
            for (Object registry : copy) {
                try {
                    ReflectionHelper.invoke(registry, "refresh");
                    LOGGER.reload("Refreshed {}", registry.getClass().getName());
                } catch (Exception e) {
                    LOGGER.error("Refreshing {} failed", e, registry.getClass().getName());
                }
            }
        }
    };

    // 第 1 步（静态）：框架类加载时改写它的构造方法，让每个注册表实例创建插件并把自己交给插件
    @OnClassLoadEvent(classNameRegexp = "com.acme.framework.CustomServiceRegistry", events = LoadEvent.DEFINE)
    public static void patchRegistry(CtClass ctClass) throws CannotCompileException {
        String src = "{"
                + PluginManagerInvoker.buildInitializePlugin(AcmeCustomServicePlugin.class)
                + PluginManagerInvoker.buildCallPluginMethod(AcmeCustomServicePlugin.class,
                        "registerRegistry", "this", "java.lang.Object")
                + "}";
        for (CtConstructor constructor : ctClass.getDeclaredConstructors()) {
            constructor.insertAfter(src);
        }
        LOGGER.debug("Patched {}", ctClass.getName());
    }

    // 由改写后的构造方法在应用里调用
    public void registerRegistry(Object registry) {
        registries.add(registry);
    }

    // 第 2 步：已加载的实现类被重定义
    @OnClassLoadEvent(classNameRegexp = "com[./]acme[./].*[./]custom[./].*", events = LoadEvent.REDEFINE)
    public void onRedefine() {
        scheduler.scheduleCommand(refresh, 500);
    }

    // 第 3 步：新增的实现类还没被加载，没有加载事件，只能监听 .class 文件
    @OnClassFileEvent(classNameRegexp = "com[./]acme[./].*[./]custom[./].*", events = FileEvent.CREATE)
    public void onCreate() {
        scheduler.scheduleCommand(refresh, 500);
    }
}
```

其他场景的思路一样，换掉要改写的类和刷新动作就行：

- **清反射缓存**：在缓存类的构造方法里登记实例，再给它加一个清空方法（`CtNewMethod.make`）；只要有类被重定义（`classNameRegexp = ".*"`、`REDEFINE`），就调用这个清空方法。官方 Jackson 插件就是这么写的。
- **启动时生成的代理或封装类**：找到生成器里的缓存表（比如 Dubbo 的 `Wrapper.WRAPPER_MAP`），在目标类被重定义后把对应的条目清掉，让框架下次调用时重新生成。不要在每次调用时都清，那样会拖慢所有请求。

## 5. 打包和接入

插件单独建一个 Maven 工程，或者作为项目里的一个模块。依赖 `org.hotswapagent:hotswap-agent-core`，版本和你使用的 agent jar 保持一致，scope 设为 `provided`：运行时由 agent 自己提供这些类，不能把它打进应用。

接入有两种方式：

**方式一：`pluginPackages`（不用改 agent jar）**

1. 在 `hotswap-agent.properties` 里加 `pluginPackages=com.acme.hotswap`，多个包用逗号分隔。用本 skill 时，在 `.hotswap/hotswap.conf` 里写：

   ```properties
   AGENT_PROPERTIES=pluginPackages=com.acme.hotswap
   ```

2. 把插件放到应用的 classpath 上，agent 会用应用的类加载器扫描这个包。推荐在启动模块的 pom 里加一个只在本地开发时启用的 profile，把插件作为依赖加进去，再在 `hotswap.conf` 里用 `MAVEN_ARGS=-Photswap-plugins` 启用。生产构建不启用这个 profile，插件就不会被打包进去。

**方式二：打进 agent jar**

fork HotswapAgent，把插件放进 `plugin/` 目录，并加入 fatjar 的构建，然后用 `AGENT_JAR` 指向打出来的 jar。HotSwapHelper 用的就是这种方式。优点是项目完全不用改；缺点是每次升级上游都要自己重新合并和打包。

## 6. 调试

- 启动日志里有 `Discovered plugins: [AcmeCustomService]`，说明插件被找到了。没有的话，检查 `@Plugin` 注解、`pluginPackages` 的写法，以及插件是不是真的在应用 classpath 上。
- 调高插件的日志级别：`AGENT_PROPERTIES=pluginPackages=com.acme.hotswap LOGGER.com.acme.hotswap=debug`。
- 静态改写方法里打的 `Patched ...` 日志能确认框架类被改写了；刷新时打的 `Refreshed ...` 能确认回调执行了。
- 怀疑是插件导致问题时，用 `disabledPlugins=AcmeCustomService` 关掉它对比一下。
- javassist 插进去的源码有错时，会在框架类加载时报 `CannotCompileException`。插入的代码里，类名要写全限定名，泛型要去掉。

## 7. 限制

- 插件只能刷新本 JVM 里的状态。注册中心、配置中心等外部系统里的元数据不会因此重新发布。比如 Dubbo 的接口变了，consumer 端仍然要重启。
- 插件依赖框架的内部实现（私有字段、内部类名），框架升级后可能失效。在 `testedVersions` 里写明测过的版本。
- 不同 HotswapAgent 版本的插件 API 有差别，dcevm 11 自带的 agent 版本较旧。建议统一用 2.0.x 的 agent jar，通过 `AGENT_JAR` 指定。
