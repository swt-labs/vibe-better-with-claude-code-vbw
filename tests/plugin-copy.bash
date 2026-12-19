# shellcheck shell=bash
# A linked copy of the plugin for a test (R372, R373; tests/plugin-copy.bats pins it). Load after helper:
#   load helper
#   load plugin-copy
# vbw_plugin_copy DEST [FILE...]: DEST holds every folder of the plugin ($PLUGIN_ROOT) as a real
# folder and every file as a link to the plugin's own file; each FILE (a path inside the plugin)
# is a real copy the test may change. Making the copy reads only the named files. A write
# through a link reaches the real plugin, so the copy is stamped and vbw_plugin_copy_check
# (which vbw_teardown runs) fails the test naming each plugin file changed since the copy.

vbw_plugin_copy() {
  local dest=${1:?usage: vbw_plugin_copy DEST [FILE...]} src=$PLUGIN_ROOT f n
  shift
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    echo "vbw_plugin_copy: $dest already exists" >&2
    return 1
  fi
  for f in "$@"; do
    case /$f/ in */../*|//*) echo "vbw_plugin_copy: $f is not a path inside the plugin" >&2; return 1 ;; esac
    if [ ! -f "$src/$f" ] || [ -L "$src/$f" ]; then
      echo "vbw_plugin_copy: $f is not a file of the plugin at $src" >&2
      return 1
    fi
  done
  # One process makes every folder and link: no file of the plugin is read, only its folders listed.
  perl -MFile::Find -e '
    my ($s, $d) = @ARGV;
    find({no_chdir => 1, wanted => sub {
      my $r = substr($File::Find::name, length $s);
      if (-d $File::Find::name && !-l $File::Find::name) { mkdir "$d$r" or die "vbw_plugin_copy: $d$r: $!\n" unless -d "$d$r"; }
      else { symlink $File::Find::name, "$d$r" or die "vbw_plugin_copy: $d$r: $!\n"; }
    }}, $s);' "$src" "$dest" || return 1
  for f in "$@"; do
    rm -f "$dest/$f" && cp "$src/$f" "$dest/$f" || return 1
  done
  [ -n "${TEST_ROOT:-}" ] || return 0
  mkdir -p "$TEST_ROOT/.vbw-plugin-copy" || return 1
  n=$(find "$TEST_ROOT/.vbw-plugin-copy" -type f | wc -l | tr -d ' ')
  printf '%s\n' "$src" > "$TEST_ROOT/.vbw-plugin-copy/$((n + 1))"
}

# vbw_plugin_copy_check: fail naming each file of a copied plugin changed since its copy was made.
# A write through a link reaches the real plugin; a named file (a real copy) or a removed link does not.
vbw_plugin_copy_check() {
  local s src changed rc=0
  [ -n "${TEST_ROOT:-}" ] && [ -d "$TEST_ROOT/.vbw-plugin-copy" ] || return 0
  for s in "$TEST_ROOT/.vbw-plugin-copy"/*; do
    [ -f "$s" ] || continue
    src=$(cat "$s")
    [ -d "$src" ] || continue
    changed=$(cd "$src" && find . -type f -newer "$s" | sed 's|^\./||' | LC_ALL=C sort)
    [ -n "$changed" ] || continue
    printf 'vbw_plugin_copy: the plugin at %s changed during the test, through a link of its copy: %s; name each file the test changes in vbw_plugin_copy DEST FILE...\n' \
      "$src" "$(printf '%s\n' "$changed" | tr '\n' ' ')" >&2
    rc=1
  done
  return "$rc"
}
