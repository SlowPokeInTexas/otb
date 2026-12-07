# Sourced by tools/build-*.sh: builds a Windows DLL with whichever C
# compiler $CC names, MinGW gcc/clang or MSVC's cl (from a shell whose
# environment vcvars64.bat set up; build.cmd does that).
#
#   win_dll OUT.dll "EXPORTS" SOURCE.c... -- [-I dir] [-D NAME[=VALUE]]...
#
# EXPORTS: the symbols to export: names separated by spaces, or
# "prefix:ts_" for every external symbol starting with ts_ (for a library
# that marks nothing __declspec(dllexport)); empty: what the sources mark.
# gcc exports every symbol by itself when nothing is marked.

is_msvc() { case "$(basename "${CC%% *}")" in cl|cl.exe) return 0 ;; esac; return 1; }

win_dll() {
  local out=$1 exports=$2; shift 2
  local srcs=() opts=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do srcs+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  opts=("$@")
  if ! is_msvc; then
    $CC -O2 -shared -std=c11 "${opts[@]}" "${srcs[@]}" -o "$out"
    return
  fi
  # cl: Windows paths, and '-' options (MSYS rewrites arguments that start
  # with '/' as paths); static C run-time (-MT), so no VC++ redistributable
  local obj w s o def
  obj=$(mktemp -d)
  local wopts=()
  for o in "${opts[@]}"; do
    case "$o" in
      -I|-D) wopts+=("$o") ;;
      *) if [ -e "$o" ]; then wopts+=("$(cygpath -w "$o")"); else wopts+=("$o"); fi ;;
    esac
  done
  local wsrcs=()
  for s in "${srcs[@]}"; do wsrcs+=("$(cygpath -w "$s")"); done
  cl -nologo -c -O2 -MT -std:c11 -utf-8 -wd4244 -wd4267 -wd4018 \
     "${wopts[@]}" "${wsrcs[@]}" -Fo"$(cygpath -w "$obj")\\" >"$obj/cl.log" ||
    { cat "$obj/cl.log" >&2; rm -rf "$obj"; return 1; }
  local objs=()
  for o in "$obj"/*.obj; do objs+=("$(cygpath -w "$o")"); done
  def="$obj/exports.def"
  { echo EXPORTS
    case "$exports" in
      prefix:*)
        dumpbin -nologo -symbols "${objs[@]}" |
          grep -E 'SECT[0-9A-F]+ .*External' |
          sed -n "s/.*| \(${exports#prefix:}[A-Za-z0-9_]*\).*/\1/p" | sort -u ;;
      *) for s in $exports; do echo "$s"; done ;;
    esac
  } >"$def"
  # MSVC's link.exe beside cl, not coreutils' link(1) earlier on the PATH
  "$(dirname "$(command -v cl)")/link.exe" -nologo -dll -def:"$(cygpath -w "$def")" -out:"$(cygpath -w "$out")" \
       "${objs[@]}" >"$obj/link.log" ||
    { cat "$obj/link.log" >&2; rm -rf "$obj"; return 1; }
  rm -f "${out%.dll}.lib" "${out%.dll}.exp"
  rm -rf "$obj"
}
