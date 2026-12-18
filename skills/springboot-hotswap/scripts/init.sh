#!/usr/bin/env bash
# Run in the root of a Maven + Spring Boot project. Detects the project layout and writes
# .hotswap/hotswap.conf. With --winc it also writes .winc/run.json launch entries for the winc
# terminal (or prints them when that file already exists).
#
# Usage:
#   bash <skill>/scripts/init.sh --jdk ~/jdks/jbr-17
#   Optional: --server-module app  --main-class com.example.App  --project <dir>  --force  --winc  --helper-agent
# --helper-agent downloads the hotswap-agent.jar of the HotSwapHelper project on GitHub into
# .hotswap/ and sets AGENT_JAR to it (needed for MyBatis-Plus with dcevm 11's bundled agent).
# Without --jdk the HOTSWAP_JDK environment variable is used. On macOS the .jdk / jbr bundle
# directory also works (Contents/Home is found automatically).
#
# The pom is read with plain text tools (no XML parser is guaranteed on macOS/Linux): properties,
# maven-compiler-plugin annotationProcessorPaths and the parent are parsed tag by tag.

. "$(dirname "$0")/common.sh"
scripts="$(cd "$(dirname "$0")" && pwd)"

jdk="${HOTSWAP_JDK:-}"
server_module=''
main_class=''
project=''
force=0
winc=0
helper_agent=0
while [ $# -gt 0 ]; do
    case "$1" in
        --jdk) shift; jdk="$1" ;;
        --server-module) shift; server_module="$1" ;;
        --main-class) shift; main_class="$1" ;;
        --project) shift; project="$1" ;;
        --force) force=1 ;;
        --winc) winc=1 ;;
        --helper-agent) helper_agent=1 ;;
        *) hs_die "unknown argument: $1" ;;
    esac
    shift
done

HS_ROOT="$(cd "${project:-.}" && pwd)"
conf="$HS_ROOT/.hotswap/hotswap.conf"
[ ! -f "$conf" ] || [ "$force" = 1 ] || hs_die "$conf already exists; add --force to regenerate it"
[ -f "$HS_ROOT/pom.xml" ] || hs_die "no pom.xml in $HS_ROOT; only Maven projects are supported"
jdk_home="$(hs_resolve_jdk "$jdk")" || hs_die 'need --jdk: a JDK with enhanced class redefinition (dcevm 11 / JBR 17+), or set HOTSWAP_JDK'

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
root_pom="$HS_ROOT/pom.xml"

# <properties> of the root pom as name=value lines. Splitting records on '<' makes every tag a record
# ("name>value" or "/name>"), whatever the line breaks.
awk 'BEGIN { RS = "<" }
    /^properties>/ { inside = 1; next }
    /^\/properties>/ { inside = 0; next }
    inside && /^[A-Za-z0-9_.-]+>/ {
        i = index($0, ">"); name = substr($0, 1, i - 1); value = substr($0, i + 1)
        gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", value)
        print name "=" value
    }' "$root_pom" >"$tmp/props"

prop() { grep -m1 "^$1=" "$tmp/props" 2>/dev/null | cut -d= -f2- || true; }

# Expands ${name} from the root pom properties (a few rounds for nested references).
expand() {
    local s="$1" i name value
    for i in 1 2 3 4 5; do
        case "$s" in *'${'*'}'*) ;; *) break ;; esac
        name="${s#*\$\{}"; name="${name%%\}*}"
        value="$(prop "$name")"
        [ -n "$value" ] || break
        s="${s//\$\{$name\}/$value}"
    done
    printf '%s\n' "$s"
}

# Server module: a module with a @SpringBootApplication class, preferring one with spring-boot-maven-plugin.
hs_module_poms | while IFS= read -r pom; do
    dir="$(dirname "$pom")"
    [ -d "$dir/src/main/java" ] || continue
    app="$(grep -rl --include='*.java' '^[[:space:]]*@SpringBootApplication' "$dir/src/main/java" 2>/dev/null | head -n 1 || true)"
    [ -n "$app" ] || continue
    pkg="$(sed -n 's/^[[:space:]]*package[[:space:]]\{1,\}\([A-Za-z0-9_.]*\)[[:space:]]*;.*/\1/p' "$app" | head -n 1)"
    cls="$(basename "$app" .java)"
    if [ "$dir" = "$HS_ROOT" ]; then module='.'; else module="${dir#"$HS_ROOT"/}"; fi
    if grep -q 'spring-boot-maven-plugin' "$pom"; then rank=0; else rank=1; fi
    printf '%s\t%s\t%s\n' "$rank" "$module" "${pkg:+$pkg.}$cls"
done | sort -s -t "$(printf '\t')" -k1,1 >"$tmp/candidates"

if [ -n "$server_module" ]; then
    awk -F '\t' -v m="$server_module" '$2 == m' "$tmp/candidates" >"$tmp/filtered"
    mv "$tmp/filtered" "$tmp/candidates"
fi
[ -s "$tmp/candidates" ] || hs_die 'no module with a @SpringBootApplication class; pass --server-module / --main-class'
if [ "$(wc -l <"$tmp/candidates" | tr -d ' ')" -gt 1 ]; then
    echo "warning: several application modules found, using the first (pass --server-module to choose):" >&2
    awk -F '\t' '{ print "  " $2 " -> " $3 }' "$tmp/candidates" >&2
fi
IFS="$(printf '\t')" read -r _ module detected_main <"$tmp/candidates"
[ -n "$main_class" ] || main_class="$detected_main"

java_version=''
for key in maven.compiler.release maven.compiler.source java.version; do
    value="$(prop "$key")"
    if [ -n "$value" ]; then java_version="$(expand "$value")"; break; fi
done
encoding="$(prop project.build.sourceEncoding)"

# annotationProcessorPaths of maven-compiler-plugin, as groupId:artifactId:version.
processors="$(awk 'BEGIN { RS = "<" }
    function text() { v = substr($0, index($0, ">") + 1); gsub(/[ \t\r\n]/, "", v); return v }
    /^annotationProcessorPaths>/ { inside = 1; next }
    /^\/annotationProcessorPaths>/ { inside = 0; next }
    inside && /^groupId>/ { g = text() }
    inside && /^artifactId>/ { a = text() }
    inside && /^version>/ { v2 = text() }
    inside && /^\/path>/ { print g ":" a ":" v2; g = a = v2 = "" }' "$root_pom" | awk '!seen[$0]++')"
expanded=''
for gav in $processors; do expanded="$expanded${expanded:+ }$(expand "$gav")"; done

parent="$(awk 'BEGIN { RS = "<" }
    /^parent>/ { inside = 1; next }
    /^\/parent>/ { exit }
    inside && /^artifactId>/ { v = substr($0, index($0, ">") + 1); gsub(/[ \t\r\n]/, "", v); print v; exit }' "$root_pom")"
javac_args=''
if [ "$parent" = 'spring-boot-starter-parent' ] || grep -q -e '<parameters>true' -e '<arg>-parameters' "$root_pom"; then
    javac_args='-parameters'
fi

mkdir -p "$HS_ROOT/.hotswap"
agent_jar=''
if [ "$helper_agent" = 1 ]; then
    agent_jar="$HS_ROOT/.hotswap/hotswap-agent.jar"
    echo "Downloading $HS_HELPER_AGENT_URL"
    if command -v curl >/dev/null 2>&1; then curl -fsSL -o "$agent_jar" "$HS_HELPER_AGENT_URL"
    else wget -q -O "$agent_jar" "$HS_HELPER_AGENT_URL"; fi || hs_die "download failed: $HS_HELPER_AGENT_URL"
    echo "HotswapAgent $(hs_agent_version "$agent_jar"): $agent_jar"
    agent_jar="$(hs_native "$agent_jar")"
fi
cat >"$conf" <<EOF
# springboot-hotswap configuration. Lists are separated by spaces; values cannot contain spaces.
JDK=$(hs_native "$jdk_home")
SERVER_MODULE=$module
MAIN_CLASS=$main_class
JAVA_VERSION=${java_version:-1.8}
ENCODING=${encoding:-UTF-8}
ANNOTATION_PROCESSORS=$expanded
JAVAC_ARGS=$javac_args
# JVM options, e.g. -Dspring.profiles.active=local -Xmx2g
JVM_ARGS=-Dfile.encoding=UTF-8
# Application arguments, e.g. --server.port=8100
APP_ARGS=
# Maven options, e.g. -o (offline) or -s settings.xml
MAVEN_ARGS=
# Directory names to skip when scanning for modules, e.g. web-ui
EXCLUDE_DIRS=
# HotswapAgent jar; empty uses the one bundled in the JDK (lib/hotswap/hotswap-agent.jar)
AGENT_JAR=$agent_jar
# Optional: HOTSWAP_JVM_ARGS, AGENT_PROPERTIES, MAVEN, MAVEN_REPO, SCAN_DEPTH
EOF
echo "Wrote $conf:"
sed 's/^/  /' "$conf"

if [ "$winc" = 1 ]; then
    json_str() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
    run_cmd="$(json_str "bash \"$scripts/run.sh\"")"
    compile_cmd="$(json_str "bash \"$scripts/compile.sh\"")"
    entries="    { \"name\": \"Backend: $module (hotswap)\", \"command\": \"$run_cmd\", \"args\": [], \"cwd\": \".\", \"env\": {} },
    { \"name\": \"Backend: hotswap compile\", \"command\": \"$compile_cmd\", \"args\": [], \"cwd\": \".\", \"env\": {} },
    { \"name\": \"Backend: Maven compile\", \"command\": \"$compile_cmd --maven\", \"args\": [], \"cwd\": \".\", \"env\": {} },
    { \"name\": \"Backend: Maven clean compile\", \"command\": \"$compile_cmd --clean\", \"args\": [], \"cwd\": \".\", \"env\": {} }"
    run_json="$HS_ROOT/.winc/run.json"
    if [ -f "$run_json" ]; then
        echo
        echo "$run_json exists and was left unchanged. Add these entries to its configurations:"
        printf '%s\n' "$entries"
    else
        mkdir -p "$HS_ROOT/.winc"
        printf '{\n  "configurations": [\n%s\n  ]\n}\n' "$entries" >"$run_json"
        echo "Wrote $run_json"
    fi
fi
