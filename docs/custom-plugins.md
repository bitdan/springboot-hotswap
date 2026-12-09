# Writing a HotswapAgent plugin for an unsupported framework

[中文](custom-plugins.zh-CN.md)

HotswapAgent only redefines changed classes in the JVM. It does not refresh what a framework cached
or generated at startup: reflection caches, registries built by scanning, proxies and wrappers
generated for application classes. The official plugins cover Spring, MyBatis and other common
frameworks (see "HotswapAgent versions and plugins" in the README). For an in-house framework, or
one with no plugin such as Dubbo, you write your own.

This guide is based on the HotswapAgent 2.0.4 sources. The sample plugin compiles against that
agent jar; it has not yet been run in a live application.

## 1. Check whether you need one

1. **Try it first.** Change a class, look for `RELOAD ... Reloading classes` in the log, and check the
   behaviour. For a method body change the JVM replaces the class in place, and most frameworks need
   nothing more.
2. **Check how the framework registers things.** If it hooks into Spring through a
   `BeanFactoryPostProcessor`, `BeanDefinitionRegistryPostProcessor` or `BeanPostProcessor`, the
   official Spring plugin runs those again when it reloads beans (`SpringBeanReload.doReload`), so it
   may already work.
3. **Consider changing the code.** If what is fixed at startup can be looked up at call time instead,
   such as choosing an implementation per customer, no plugin is needed.

Write a plugin only if it still does not work.

## 2. Find out what goes stale

A wrong result after a reload almost always falls into one of three cases:

| Cause | Symptom | What the plugin does |
|---|---|---|
| Reflection cache (fields, methods, type info) | New fields or methods are ignored; copying or serialisation still gives the old result | Clear the cache after a class is redefined. See the official Jackson plugin and HotSwapHelper's Hutool and Gson plugins |
| Registry built at startup (annotation scan, choosing an implementation) | A new or changed implementation is not picked; the old logic still runs | Get hold of the registry and make it scan or register again after a change |
| Classes generated at startup (proxies, method wrappers) | Calling a new method fails or is not found; the proxy no longer matches the class | Clear the generator's cache so the framework regenerates, or regenerate directly |

Find that cache, registry or generator in the framework's sources before writing the plugin.

## 3. Plugin building blocks

A plugin is a class annotated with `@Plugin`; the API is in `hotswap-agent-core`:

| API | Purpose |
|---|---|
| `@Plugin(name, testedVersions, ...)` | Required. The agent finds plugins by scanning for this annotation; without it the plugin is never loaded (HotSwapHelper's `DubboPlugin` misses it) |
| `@Init` | Injects `Scheduler`, `PluginConfiguration`, `Watcher`, `HotswapTransformer`, `PluginManager`, `ClassLoader` |
| `@OnClassLoadEvent(classNameRegexp, events)` | Called when a class is loaded (`DEFINE`) or redefined (`REDEFINE`). Can take the javassist `CtClass` and modify it, which is how you rewrite framework bytecode |
| `@OnClassFileEvent(classNameRegexp, events)` | Called when a `.class` file is created, modified or deleted. A new class is not loaded yet, so this is the only event that sees it |
| `@OnResourceFileEvent(path, events)` | Called when a resource file changes |
| `PluginManagerInvoker.buildInitializePlugin` / `buildCallPluginMethod` | Build Java source to insert into framework code, so that at run time the application creates the plugin and hands framework objects to it |
| `Scheduler.scheduleCommand(command, timeout)` | Runs the refresh later. Submitting the same command object again while it waits only restarts the timer, so changing several classes refreshes once (as long as you submit the same command object) |

Rules to follow (from the upstream sources and comments):

- **At least one static `@OnClassLoadEvent` method.** Non-static callbacks only work once a plugin
  instance exists, and the instance is created when the application runs the code built by
  `buildInitializePlugin`. The usual way is a static method that inserts that code into a framework
  constructor.
- **The plugin runs in the agent's class loader.** Plugins loaded through `pluginPackages` are copied
  into the agent class loader (`PluginRegistry.scanPlugins`). Plugin code cannot reference
  application or framework classes directly; use class names as strings, reflection
  (`ReflectionHelper`), or javassist source inserted into the framework.
- **Do not keep application objects alive.** Hold them weakly, for example in a `WeakHashMap`.
- **`classNameRegexp`.** Write package separators as `[./]`. Load events match the internal name
  (`com/acme/Foo`) or the dotted name of the class being redefined; file events match the dotted name.
- **When the refresh needs beans Spring has rebuilt**, use
  `scheduleCommandOnClassesRedefinedOrTimeout` so it runs after the batch of redefinitions.

## 4. Example: re-run an in-house registry when implementations change

Assume an in-house `com.acme.framework.CustomServiceRegistry` that scans implementations under
`..custom..` packages at startup, picks one per customer, and has a `refresh()` method that scans
again. The class, method and package names are placeholders. If the framework has no refresh
method, add one to the framework class with `CtNewMethod.make`, as the official Jackson plugin does.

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

    // Weak, so the plugin never keeps a registry alive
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

    // Step 1 (static): when the framework class loads, make every registry constructor
    // create the plugin and hand itself over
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

    // Called from the patched constructor, inside the application
    public void registerRegistry(Object registry) {
        registries.add(registry);
    }

    // Step 2: a loaded implementation was redefined
    @OnClassLoadEvent(classNameRegexp = "com[./]acme[./].*[./]custom[./].*", events = LoadEvent.REDEFINE)
    public void onRedefine() {
        scheduler.scheduleCommand(refresh, 500);
    }

    // Step 3: a new implementation is not loaded yet, so watch for its .class file
    @OnClassFileEvent(classNameRegexp = "com[./]acme[./].*[./]custom[./].*", events = FileEvent.CREATE)
    public void onCreate() {
        scheduler.scheduleCommand(refresh, 500);
    }
}
```

Other cases follow the same pattern with a different class to patch and a different refresh:

- **Reflection caches**: register cache instances in their constructors, add a clear method with
  `CtNewMethod.make`, and call it after any redefinition (`classNameRegexp = ".*"`, `REDEFINE`). The
  official Jackson plugin works this way.
- **Proxies or wrappers generated at startup**: find the generator's cache (Dubbo's
  `Wrapper.WRAPPER_MAP`, for example) and drop the entry after the target class is redefined, so the
  framework regenerates on the next call. Do not clear it on every call; that slows down every
  request.

## 5. Packaging and wiring it in

Put the plugin in its own Maven project or a module of your project. Depend on
`org.hotswapagent:hotswap-agent-core`, the same version as your agent jar, with scope `provided`: the
agent supplies those classes at run time, and they must not end up in the application.

Two ways to wire it in:

**Option 1: `pluginPackages` (agent jar unchanged)**

1. Add `pluginPackages=com.acme.hotswap` to `hotswap-agent.properties` (comma-separate several
   packages). With this skill, put it in `.hotswap/hotswap.conf`:

   ```properties
   AGENT_PROPERTIES=pluginPackages=com.acme.hotswap
   ```

2. Put the plugin on the application classpath; the agent scans the package with the application
   class loader. One way is a profile in the application module's pom, used only for local
   development, that adds the plugin as a dependency, enabled with `MAVEN_ARGS=-Photswap-plugins` in
   `hotswap.conf`. Production builds leave the profile off, so the plugin is never packaged.

**Option 2: build it into the agent jar**

Fork HotswapAgent, add the plugin under `plugin/` and to the fatjar build, and point `AGENT_JAR` at
the result. HotSwapHelper does this. The project needs no change at all, but every upstream upgrade
means merging and building again.

## 6. Debugging

- `Discovered plugins: [AcmeCustomService]` in the startup log means the plugin was found. If it is
  missing, check the `@Plugin` annotation, the `pluginPackages` value, and that the plugin really is
  on the application classpath.
- Raise the plugin's log level:
  `AGENT_PROPERTIES=pluginPackages=com.acme.hotswap LOGGER.com.acme.hotswap=debug`.
- A `Patched ...` line from the static method confirms the framework class was rewritten;
  `Refreshed ...` confirms the callback ran.
- If you suspect the plugin, turn it off with `disabledPlugins=AcmeCustomService` and compare.
- Errors in the javassist source you insert show up as `CannotCompileException` when the framework
  class loads. In inserted code, use fully qualified class names and no generics.

## 7. Limits

- A plugin only refreshes state in this JVM. Metadata in registries or config centres is not
  republished; if a Dubbo interface changes, consumers still need a restart.
- Plugins depend on framework internals (private fields, internal class names) and may break when
  the framework is upgraded. Record the versions you tested in `testedVersions`.
- The plugin API differs between HotswapAgent versions, and dcevm 11 bundles an older agent. Use a
  2.0.x agent jar through `AGENT_JAR`.
