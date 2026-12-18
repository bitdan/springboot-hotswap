#!/usr/bin/env bash
# Run after editing code: compiles only the sources changed since the last compile into each
# module's target/classes; HotswapAgent swaps the changed classes into the running JVM. Changed
# resources (e.g. MyBatis mapper XML) are copied as they are.
#
# Falls back to Maven (slower) when: --maven is given; a pom.xml changed; there is no classpath yet;
# an annotation processor jar is missing from the local repository. Deleted sources are not removed
# from target/classes, not even by --maven; use --clean (mvn clean compile) after a branch switch or
# a source deletion, with the app stopped, then start it again.
#
# Usage (in the project root): bash <skill>/scripts/compile.sh [--maven | --clean] [--project <dir>]

. "$(dirname "$0")/common.sh"

maven=0
clean=0
project=''
while [ $# -gt 0 ]; do
    case "$1" in
        --maven) maven=1 ;;
        --clean) clean=1 ;;
        --project) shift; project="$1" ;;
        *) hs_die "unknown argument: $1" ;;
    esac
    shift
done
hs_load "$project"

started_at=$(date +%s)
# Files newer than last-compile changed since then. The marker is touched before compiling, so
# files saved during the compile are picked up next time.
marker="$HS_WORK/compile-started"
touch "$marker"

need_maven=$maven
reason=''
if [ ! -f "$HS_CLASSPATH_FILE" ] || [ ! -f "$HS_STAMP" ]; then need_maven=1; fi
changed_poms=''
if [ -f "$HS_STAMP" ]; then
    changed_poms="$(hs_module_poms | while IFS= read -r pom; do if [ "$pom" -nt "$HS_STAMP" ]; then printf '%s\n' "$pom"; fi; done)"
fi
if [ -n "$changed_poms" ]; then need_maven=1; reason="pom.xml changed (restart with run.sh --full if dependencies changed): $changed_poms"; fi
for jar in "${HS_PROCESSORS[@]}"; do
    if [ ! -f "$jar" ]; then need_maven=1; reason="annotation processor missing from the local repository: $jar"; fi
done

if [ "$clean" = 1 ]; then
    # Removes classes left by deleted sources or another branch, which a plain compile keeps.
    echo 'Cleaning target and compiling with Maven (stop the app first; start it again afterwards) ...'
    hs_maven clean compile
elif [ "$need_maven" = 1 ]; then
    echo "${reason:-Compiling with Maven ...}"
    hs_maven compile
else
    changes="$HS_WORK/changes.txt"
    # One find over every module's src/main: a find per module is slow where process start-up is
    # expensive (Git Bash on Windows).
    main_dirs=()
    while IFS= read -r pom; do
        [ -n "$pom" ] || continue
        main="$(dirname "$pom")/src/main"
        if [ -d "$main" ]; then main_dirs+=("$main"); fi
    done <<EOF
$(hs_module_poms)
EOF
    [ ${#main_dirs[@]} -gt 0 ] || hs_die "no src/main directories found under $HS_ROOT"
    find "${main_dirs[@]}" -type f -newer "$HS_STAMP" | while IFS= read -r file; do
        # module <TAB> file; the module directory is the parent of src/main.
        printf '%s\t%s\n' "${file%%/src/main/*}" "$file"
    done | sort >"$changes"

    if [ ! -s "$changes" ]; then
        echo 'Nothing changed since the last compile.'
        rm -f "$marker"
        exit 0
    fi

    # Processors also go on -cp: lombok is often 'provided' and absent from the runtime classpath,
    # but javac still needs its annotation types.
    cp_entries=("$(hs_native "$HS_SERVER_CLASSES")")
    while IFS= read -r entry; do cp_entries+=("$entry"); done <<EOF
$(hs_classpath_entries)
EOF
    proc_native=()
    for jar in "${HS_PROCESSORS[@]}"; do proc_native+=("$(hs_native "$jar")"); done
    classpath="$(hs_join_cp "${cp_entries[@]}" "${proc_native[@]}")"
    java_version="$(hs_conf JAVA_VERSION)"
    encoding="$(hs_conf ENCODING)"

    compile_module() { # module dir, then its changed files on stdin
        local module="$1" name classes generated argfile file java_files=() resources=()
        name="${module#"$HS_ROOT"/}"
        classes="$module/target/classes"
        generated="$module/target/generated-sources/annotations"
        mkdir -p "$classes" "$generated"
        while IFS= read -r file; do
            case "$file" in
                "$module/src/main/java/"*.java) java_files+=("$file") ;;
                "$module/src/main/resources/"*) resources+=("$file") ;;
            esac
        done
        if [ ${#java_files[@]} -gt 0 ]; then
            echo "javac $name: ${#java_files[@]} file(s)"
            argfile="$HS_WORK/javac-args.txt"
            {
                printf '%s\n' -g -encoding "${encoding:-UTF-8}" -source "${java_version:-1.8}" -target "${java_version:-1.8}" -nowarn -Xlint:-options
                for a in $(hs_conf JAVAC_ARGS); do printf '%s\n' "$a"; done
                printf '%s\n' -cp; hs_q "$classpath"
                if [ ${#proc_native[@]} -gt 0 ]; then printf '%s\n' -processorpath; hs_q "$(hs_join_cp "${proc_native[@]}")"; fi
                printf '%s\n' -s; hs_q "$(hs_native "$generated")"
                printf '%s\n' -d; hs_q "$(hs_native "$classes")"
                for file in "${java_files[@]}"; do hs_q "$(hs_native "$file")"; done
            } >"$argfile"
            # English diagnostics: a localized javac writes them in the system code page (GBK on
            # Chinese Windows), which the console shows garbled. -J options cannot go in an @argfile.
            "$HS_JDK/bin/javac$HS_EXE" -J-Duser.language=en "@$(hs_native "$argfile")" || hs_die "javac failed: $name"
        fi
        # Resources are copied as they are (no Maven filtering; use --maven for filtered files).
        for file in "${resources[@]}"; do
            local target="$classes/${file#"$module/src/main/resources/"}"
            mkdir -p "$(dirname "$target")"
            cp -f "$file" "$target"
            echo "copy ${file#"$HS_ROOT"/}"
        done
    }

    current=''
    group="$HS_WORK/group.txt"
    : >"$group"
    while IFS="$(printf '\t')" read -r module file; do
        if [ "$module" != "$current" ] && [ -n "$current" ]; then compile_module "$current" <"$group"; : >"$group"; fi
        current="$module"
        printf '%s\n' "$file" >>"$group"
    done <"$changes"
    [ -z "$current" ] || compile_module "$current" <"$group"
    # MyBatis-Plus entities and mappers: see the warning below.
    mp_files="$(cut -f2 "$changes" | grep '\.java$' | while IFS= read -r file; do
        if grep -q -E "$HS_MP_PATTERN" "$file"; then printf '  %s\n' "${file#"$HS_ROOT"/}"; fi
    done || true)"
    rm -f "$group" "$changes"
fi

mv -f "$marker" "$HS_STAMP"
echo "Compiled in $(($(date +%s) - started_at))s; HotswapAgent reloads the changed classes."
if [ -n "${mp_files:-}" ]; then
    echo "warning: MyBatis-Plus entity or mapper classes changed:" >&2
    printf '%s\n' "$mp_files" >&2
    echo "  Reloading them can drop MyBatis-Plus's injected statements; if calls such as insert then fail" >&2
    echo "  with 'Invalid bound statement (not found)', restart with run.sh. Mapper XML alone reloads fine." >&2
fi
