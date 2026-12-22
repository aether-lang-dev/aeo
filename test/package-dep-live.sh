#!/bin/sh
# package-dep-live.sh — aeo's own builds can take an Aether PACKAGE dependency.
#
#   sh test/package-dep-live.sh
#
# aeo compiles lib/ in two places that are not the repo root: the front door
# stages a build dir for every composition, and tools/build-agent.sh builds the
# agent from a scratch copy. `ae` finds a package manifest (aether.toml) by
# walking up from the directory it runs in, so both must carry aeo's manifest
# into that dir or a lib/ module importing a package does not resolve.
#
# aeo has NO package dependency yet (and no aether.toml). This proves the route
# is open before the first one arrives, with a fixture package made here: one
# module that calls a C file it ships with `@source` — the shape of the zsync
# port, the dependency this was built for.
#   - the front door, given a manifest in AEO_HOME, builds a composition that
#     imports the package, and the C file is compiled in;
#   - the same composition WITHOUT the manifest does not build (so it is the
#     manifest that resolves it, not something ambient);
#   - the build cache notices a changed manifest;
#   - a relative AEO_WORK still works;
#   - with no manifest at all, a plain composition builds as before;
#   - tools/build-agent.sh builds an agent that imports the package.
#
# Nothing is fetched: the dependency is [patch]ed to the fixture's local path.
# Needs `ae` and a C compiler. The agent part needs Linux and Aether's sandbox
# library, as tools/build-agent.sh does; elsewhere that part says SKIP.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/aeo-pkgdep-$$"
fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
has()  { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
want()   { if has "$1" "$2"; then pass "$3"; else fail "$3"; echo "  wanted: $2"; echo "  got:    $1" | head -12; fi; }
wantno() { if has "$1" "$2"; then fail "$3"; echo "  did not want: $2"; else pass "$3"; fi; }

command -v ae >/dev/null 2>&1 || { echo "SKIP: ae is not on this host — nothing was exercised"; exit 0; }

mkdir -p "$WORK" && cd "$WORK" || exit 1
trap 'cd /; rm -rf "$WORK"' EXIT

# --- the fixture package: one module, one C file it ships -------------------
DEP="example.invalid/aeo/fixturepkg"
mkdir -p "$WORK/fixturepkg/fx"
cat > "$WORK/fixturepkg/aether.toml" <<'EOF'
[package]
name = "fixturepkg"
modules = "."
EOF
cat > "$WORK/fixturepkg/fx/seven_shim.c" <<'EOF'
int aeo_fixture_seven(void) { return 7; }
EOF
cat > "$WORK/fixturepkg/fx/seven.ae" <<'EOF'
@source("seven_shim.c")

extern aeo_fixture_seven() -> int

exports ( seven )

seven() -> int {
    return aeo_fixture_seven()
}
EOF

# --- a scratch AEO_HOME: the repo's lib/, plus a manifest naming the fixture -
HOME2="$WORK/home"
mkdir -p "$HOME2"
cp -R "$ROOT/lib" "$HOME2/lib"
manifest() {
    cat > "$HOME2/aether.toml" <<EOF
[package]
name = "aeo"

[dependencies]
"$DEP" = "v0.0.0"

[patch]
"$DEP" = "$WORK/fixturepkg"
EOF
}
manifest

cat > "$WORK/uses.ae" <<'EOF'
import compose (system)
import fx.seven
exports ( aeo_orchestration )
aeo_orchestration() {
    n = seven.seven()
    println("fixture package says ${n}")
    system("pkgdep") { }
}
EOF
cat > "$WORK/plain.ae" <<'EOF'
import compose (system)
exports ( aeo_orchestration )
aeo_orchestration() {
    system("pkgdep_plain") { }
}
EOF

if ! ae build "$ROOT/bin/aeo.ae" -o "$WORK/aeo" --lib "$ROOT/lib" >"$WORK/build.log" 2>&1; then
    echo "FAIL: the front door did not build"; tail -20 "$WORK/build.log"; exit 1
fi
aeo2()  { AEO_HOME="$HOME2" AEO_WORK="$WORK/stage"  "$WORK/aeo" "$@" 2>&1; }
aeo0()  { AEO_HOME="$ROOT"  AEO_WORK="$WORK/stage0" "$WORK/aeo" "$@" 2>&1; }

echo "== 1. a composition importing the package builds through the front door"
out="$(aeo2 dry-run "$WORK/uses.ae")"
want "$out" "fixture package says 7" "the package module and its C file are in the composition binary"
[ -f "$WORK/stage/aether.toml" ] && pass "the manifest was staged beside run.ae" || fail "the manifest was staged beside run.ae"

echo "== 2. the build cache: unchanged inputs reuse, a changed manifest rebuilds"
out="$(aeo2 dry-run "$WORK/uses.ae")"
want "$out" "using cached build" "a second run with nothing changed reuses the build"
echo "# a comment" >> "$HOME2/aether.toml"
out="$(aeo2 dry-run "$WORK/uses.ae")"
wantno "$out" "using cached build" "a changed manifest is a changed input"
want "$out" "fixture package says 7" "and the rebuild still works"

echo "== 3. without the manifest the same composition does not build"
rm -f "$HOME2/aether.toml"
out="$(aeo2 dry-run "$WORK/uses.ae")"; rc=$?
want "$out" "fx.seven" "the failure names the import"
wantno "$out" "fixture package says 7" "nothing ambient resolved it"
[ "$rc" -ne 0 ] && pass "aeo exits non-zero" || fail "aeo exits non-zero (got $rc)"
manifest

echo "== 4. a relative AEO_WORK"
out="$(cd "$WORK" && AEO_HOME="$HOME2" AEO_WORK="rel-stage" "$WORK/aeo" dry-run "$WORK/uses.ae" 2>&1)"
want "$out" "fixture package says 7" "the build runs in a staging dir named by a relative path"

echo "== 5. no manifest anywhere: a plain composition builds as before"
out="$(aeo0 dry-run "$WORK/plain.ae")"; rc=$?
want "$out" "would bring up 0 resource(s)" "the repo's own lib/, no manifest"
[ "$rc" -eq 0 ] && pass "aeo exits 0" || fail "aeo exits 0 (got $rc)"
[ ! -f "$WORK/stage0/aether.toml" ] && pass "no manifest was invented" || fail "no manifest was invented"

echo "== 6. tools/build-agent.sh builds an agent that imports the package"
if [ "$(uname -s)" != "Linux" ]; then
    echo "SKIP: tools/build-agent.sh is Linux only — the agent route was not exercised"
else
    mkdir -p "$HOME2/tools" "$HOME2/bin"
    cp "$ROOT/tools/build-agent.sh" "$HOME2/tools/build-agent.sh"
    { echo "import fx.seven"; cat "$ROOT/bin/aeo-agent.ae"; } > "$HOME2/bin/aeo-agent.ae"
    if sh "$HOME2/tools/build-agent.sh" -o "$WORK/agent-with" >"$WORK/agent-with.log" 2>&1; then
        pass "with the manifest, the agent builds (and reports its embedded library)"
    elif grep -q "cannot find libaether_sandbox.so" "$WORK/agent-with.log"; then
        echo "SKIP: Aether's sandbox library is not on this host — the agent route was not exercised"
    else
        fail "with the manifest, the agent builds"; tail -12 "$WORK/agent-with.log"
    fi
    if [ -x "$WORK/agent-with" ]; then
        rm -f "$HOME2/aether.toml"
        if sh "$HOME2/tools/build-agent.sh" -o "$WORK/agent-without" >"$WORK/agent-without.log" 2>&1; then
            fail "without the manifest, the same agent does not build"
        else
            want "$(cat "$WORK/agent-without.log")" "fx.seven" "without the manifest, the failure names the import"
        fi
    fi
fi

echo
if [ "$fails" -eq 0 ]; then echo "package-dep-live: all passed"; else echo "package-dep-live: $fails FAILED"; fi
exit "$fails"
