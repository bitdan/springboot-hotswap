# Shared by init.sh / run.sh / compile.sh (sourced, not run).
# Targets bash 3.2+ (macOS default) on macOS and Linux; also works in Git Bash on Windows.
# No associative arrays, mapfile or ${var,,}: bash 3.2 lacks them.

set -eo pipefail
# Config lists are split on spaces; never glob-expand them (e.g. a JVM option containing '*').
set -f

hs_die() { echo "error: $*" >&2; exit 1; }

case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) HS_WIN=1; HS_PATHSEP=';'; HS_EXE='.exe' ;;
    *) HS_WIN=0; HS_PATHSEP=':'; HS_EXE='' ;;
esac

# Paths handed to java/javac/Maven (native form) and paths used by this shell.
hs_native() { if [ "$HS_WIN" = 1 ]; then cygpath -w "$1"; else printf '%s\n' "$1"; fi; }
hs_unix() { if [ "$HS_WIN" = 1 ]; then cygpath -u "$1"; else printf '%s\n' "$1"; fi; }

hs_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# JAVA_HOME of a JDK with enhanced class redefinition. macOS JDKs may be given as the .jdk / jbr
# bundle; the home is then Contents/Home.
hs_resolve_jdk() {
    local jdk
    [ -n "$1" ] || return 1
    jdk="$(hs_unix "$1")"
    if [ -x "$jdk/bin/java$HS_EXE" ]; then printf '%s\n' "$jdk"; return 0; fi
    if [ -x "$jdk/Contents/Home/bin/java" ]; then printf '%s\n' "$jdk/Contents/Home"; return 0; fi
    return 1
}

# hotswap-agent.jar of the HotSwapHelper IntelliJ plugin (https://github.com/gejun123456/HotSwapHelper):
# the plugin author's HotswapAgent 2.0.x build, newer than the one bundled in dcevm 11.
HS_HELPER_AGENT_URL='https://raw.githubusercontent.com/gejun123456/HotSwapHelper/master/src/main/resources/hotswap-agent.jar'

# A MyBatis-Plus entity (@TableName) or a mapper interface extending a BaseMapper. Reloading one
# makes HotswapAgent's Spring plugin rebuild the SqlSessionFactory without re-registering existing
# mappers, so MyBatis-Plus's injected statements (insert, selectById, ...) disappear.
HS_MP_PATTERN='^[[:space:]]*@TableName([^A-Za-z0-9_]|$)|interface[[:space:]]+[A-Za-z0-9_]+.*extends.*BaseMapper'

# Version of a HotswapAgent jar (needs unzip; prints "unknown" without it).
hs_agent_version() {
    local v=''
    if command -v unzip >/dev/null 2>&1; then
        v="$(unzip -p "$1" META-INF/maven/org.hotswapagent/hotswap-agent-core/pom.properties 2>/dev/null |
            sed -n 's/^version=//p' | tr -d '\r' || true)"
    fi
    printf '%s\n' "${v:-unknown}"
}

# Value of KEY in a KEY=value file ('#' comments, CRLF tolerated). Prints nothing when unset.
hs_conf_get() {
    local line key
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in '' | '#'*) continue ;; esac
        key="$(hs_trim "${line%%=*}")"
        if [ "$key" = "$2" ]; then hs_trim "${line#*=}"; echo; return 0; fi
    done <"$1"
}

hs_conf() { hs_conf_get "$HS_CONF" "$1"; }

# A quoted value for a java/javac @argfile: backslash is an escape there.
hs_q() {
    if [ "$HS_WIN" = 1 ]; then
        printf '"%s"\n' "$(printf '%s' "$1" | sed -e 's#\\#/#g' -e 's/"/\\"/g')"
    else
        printf '"%s"\n' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
    fi
}

# Joins arguments with the platform classpath separator.
hs_join_cp() {
    local out='' p
    for p in "$@"; do
        [ -n "$p" ] || continue
        if [ -z "$out" ]; then out="$p"; else out="$out$HS_PATHSEP$p"; fi
    done
    printf '%s\n' "$out"
}

# Loads .hotswap/hotswap.conf of project $1 (default: current directory) into HS_* variables.
hs_load() {
    HS_ROOT="$(cd "${1:-.}" && pwd)"
    HS_CONF="$HS_ROOT/.hotswap/hotswap.conf"
    [ -f "$HS_CONF" ] || hs_die "missing $HS_CONF; run init.sh --jdk <dcevm/JBR home> in the project root first"

    HS_JDK="$(hs_resolve_jdk "$(hs_conf JDK)")" || hs_die "JDK in hotswap.conf is not a JDK home: $(hs_conf JDK)"
    HS_AGENT="$(hs_conf AGENT_JAR)"
    [ -n "$HS_AGENT" ] || HS_AGENT="$HS_JDK/lib/hotswap/hotswap-agent.jar"
    HS_AGENT="$(hs_unix "$HS_AGENT")"
    [ -f "$HS_AGENT" ] || hs_die "HotswapAgent not found: $HS_AGENT (set AGENT_JAR when the JDK does not bundle it)"

    local repo gav g a v rest
    repo="$(hs_conf MAVEN_REPO)"
    [ -n "$repo" ] || repo="$HOME/.m2/repository"
    repo="$(hs_unix "$repo")"
    HS_PROCESSORS=()
    for gav in $(hs_conf ANNOTATION_PROCESSORS); do
        IFS=: read -r g a v rest <<EOF
$gav
EOF
        HS_PROCESSORS+=("$repo/$(printf '%s' "$g" | tr . /)/$a/$v/$a-$v.jar")
    done

    HS_MODULE="$(hs_conf SERVER_MODULE)"
    [ -n "$HS_MODULE" ] || HS_MODULE='.'
    if [ "$HS_MODULE" = '.' ]; then
        HS_SERVER_CLASSES="$HS_ROOT/target/classes"
        HS_MAVEN_MODULE=()
    else
        HS_SERVER_CLASSES="$HS_ROOT/$HS_MODULE/target/classes"
        HS_MAVEN_MODULE=(-pl "$HS_MODULE" -am)
    fi
    HS_WORK="$HS_ROOT/.hotswap/work"
    HS_CLASSPATH_FILE="$HS_WORK/classpath.txt"
    HS_STAMP="$HS_WORK/last-compile"
    mkdir -p "$HS_WORK"
    export JAVA_HOME
    JAVA_HOME="$(hs_native "$HS_JDK")"
}

# pom.xml files of the project's modules, skipping build output and EXCLUDE_DIRS (directory names).
hs_module_poms() {
    local depth names=() d
    depth="$(hs_conf SCAN_DEPTH 2>/dev/null || true)"
    [ -n "$depth" ] || depth=4
    for d in target node_modules .git .hotswap .winc .idea $(hs_conf EXCLUDE_DIRS 2>/dev/null || true); do
        if [ ${#names[@]} -eq 0 ]; then names=(-name "$d"); else names+=(-o -name "$d"); fi
    done
    find "$HS_ROOT" -maxdepth "$((depth + 1))" \( -type d \( "${names[@]}" \) -prune \) -o \( -type f -name pom.xml -print \)
}

hs_maven() {
    local mvn args=()
    mvn="$(hs_conf MAVEN)"
    [ -n "$mvn" ] || mvn=mvn
    # shellcheck disable=SC2207
    args=($(hs_conf MAVEN_ARGS) -q)
    if [ ${#HS_MAVEN_MODULE[@]} -gt 0 ]; then args+=("${HS_MAVEN_MODULE[@]}"); fi
    args+=(-DskipTests -Dmaven.compiler.useIncrementalCompilation=false "$@")
    echo "mvn ${args[*]}"
    (cd "$HS_ROOT" && "$mvn" "${args[@]}") || hs_die "Maven failed"
}

# classpath.txt: one entry per line (a single separator-joined line from Maven also works).
hs_classpath_entries() {
    tr "$HS_PATHSEP" '\n' <"$HS_CLASSPATH_FILE" | tr -d '\r' | grep -v '^[[:space:]]*$' || true
}
