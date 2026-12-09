#!/usr/bin/env bash
# Starts the Spring Boot app on a JDK with enhanced class redefinition (dcevm / JBR) plus
# HotswapAgent, so code changes apply without a restart. Every module loads from its own
# target/classes; HotswapAgent's autoHotswap watches them and reloads changed classes.
#
# Usage (in the project root; other arguments go to the application, e.g. --server.port=8100):
#   bash <skill>/scripts/run.sh
#   bash <skill>/scripts/run.sh --full             # Maven compile + re-resolve the classpath
#   bash <skill>/scripts/run.sh --project ~/code/x # another project directory

. "$(dirname "$0")/common.sh"
scripts="$(cd "$(dirname "$0")" && pwd)"

full=0
project=''
app_args=()
while [ $# -gt 0 ]; do
    case "$1" in
        --full) full=1 ;;
        --project) shift; project="$1" ;;
        *) app_args+=("$1") ;;
    esac
    shift
done
hs_load "$project"

# The classpath is resolved only the first time or after a pom.xml change; otherwise only changed
# sources are compiled.
pom_changed=0
if [ -f "$HS_CLASSPATH_FILE" ]; then
    while IFS= read -r pom; do
        if [ "$pom" -nt "$HS_CLASSPATH_FILE" ]; then pom_changed=1; fi
    done <<EOF
$(hs_module_poms)
EOF
fi
if [ "$full" = 1 ] || [ "$pom_changed" = 1 ] || [ ! -f "$HS_CLASSPATH_FILE" ]; then
    echo 'Compiling with Maven and resolving the classpath (first run or after a pom.xml change) ...'
    touch "$HS_WORK/compile-started"
    # With -am the project's own modules resolve to their target/classes; the server module writes last.
    hs_maven compile dependency:build-classpath -Dmdep.includeScope=runtime "-Dmdep.outputFile=$(hs_native "$HS_CLASSPATH_FILE")"
    entries="$(hs_classpath_entries)"
    printf '%s\n' "$entries" >"$HS_CLASSPATH_FILE"
    mv -f "$HS_WORK/compile-started" "$HS_STAMP"
else
    bash "$scripts/compile.sh" --project "$HS_ROOT"
fi

# HotswapAgent reads hotswap-agent.properties from the first classpath entry.
agent_config="$HS_WORK/agent-config"
mkdir -p "$agent_config"
{
    printf '%s\n' autoHotswap=true LOGGER=reload
    for p in $(hs_conf AGENT_PROPERTIES); do printf '%s\n' "$p"; done
} >"$agent_config/hotswap-agent.properties"

cp_entries=("$(hs_native "$agent_config")" "$(hs_native "$HS_SERVER_CLASSES")")
while IFS= read -r entry; do cp_entries+=("$entry"); done <<EOF
$(hs_classpath_entries)
EOF

main_class="$(hs_conf MAIN_CLASS)"
[ -n "$main_class" ] || hs_die 'MAIN_CLASS is not set in hotswap.conf'
hotswap_args="$(hs_conf HOTSWAP_JVM_ARGS)"
[ -n "$hotswap_args" ] || hotswap_args='-XX:HotswapAgent=external -XX:+AllowEnhancedClassRedefinition'

argfile="$HS_WORK/java-args.txt"
{
    for a in $hotswap_args; do printf '%s\n' "$a"; done
    hs_q "-javaagent:$(hs_native "$HS_AGENT")=autoHotswap=true"
    for a in $(hs_conf JVM_ARGS); do hs_q "$a"; done
    printf '%s\n' -cp
    hs_q "$(hs_join_cp "${cp_entries[@]}")"
    printf '%s\n' "$main_class"
    for a in $(hs_conf APP_ARGS); do hs_q "$a"; done
    for a in "${app_args[@]}"; do hs_q "$a"; done
} >"$argfile"

echo "Starting $main_class with HotswapAgent ..."
cd "$HS_ROOT"
exec "$HS_JDK/bin/java$HS_EXE" "@$(hs_native "$argfile")"
